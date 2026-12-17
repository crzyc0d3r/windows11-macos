import Foundation

/// Access to local Docker Desktop. Do not use the active context:
/// it can point to a remote server. No mount, login or daemon startup needed.
struct DockerClient: Sendable {
    typealias Runner = @Sendable ([String], URL?) async throws -> Data
    private let runner: Runner

    init() { runner = DockerClient.runLocal }
    init(streaming: @escaping Runner) { runner = streaming }
    init(run: @escaping @Sendable ([String]) async throws -> Data) {
        runner = { args, _ in try await run(args) }
    }

    func run(_ args: [String], input: URL? = nil) async throws -> Data {
        try Task.checkCancellation()
        return try await runner(args, input)
    }

    func runningContainers() async throws -> [DockerContainer] {
        let data = try await run(["ps", "--filter", "status=running", "--no-trunc", "--format", "{{.ID}}\t{{.Names}}"])
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t")
            guard fields.count == 2 else { return nil }
            let drive = DockerContainer(id: String(fields[0]), name: String(fields[1]))
            return drive.isValid ? drive : nil
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // POSIX shell built-ins work in minimal images without GNU find/stat.
    // The directory is a positional argument, never interpolated into code.
    // NUL framing preserves spaces, line breaks and shell metacharacters.
    static let listingScript = #"""
    cd "$1" && [ -r . ] && [ -x . ] || exit 1
    for name in .[!.]* ..?* *; do
        if [ -L "$name" ] && [ -d "$name" ]; then kind=D
        elif [ -d "$name" ]; then kind=d
        elif [ -L "$name" ]; then kind=l
        elif [ -f "$name" ]; then kind=f
        elif [ -e "$name" ]; then kind=s
        else continue
        fi
        printf '%s%s\000' "$kind" "$name"
    done
    """#

    func list(_ location: DockerLocation, showHidden: Bool) async throws -> [DockerEntry] {
        guard location.isValid, let drive = location.container else { throw DockerError.unreadable }
        let data = try await run(["exec", drive.id, "/bin/sh", "-c", Self.listingScript, "explorer", location.path])
        guard data.isEmpty || data.last == 0 else { throw DockerError.unreadable }
        var seen = Set<String>()
        return data.split(separator: 0).compactMap { record -> DockerEntry? in
            guard let byte = record.first, let kind = DockerEntry.Kind(rawValue: Character(UnicodeScalar(byte))),
                  let name = String(data: record.dropFirst(), encoding: .utf8),
                  DockerLocation.validName(name), showHidden || !name.hasPrefix("."),
                  seen.insert(name).inserted else { return nil }
            return DockerEntry(kind: kind, name: name)
        }.sorted { lhs, rhs in
            let leftFolder = lhs.kind == .folder || lhs.kind == .folderLink
            let rightFolder = rhs.kind == .folder || rhs.kind == .folderLink
            if leftFolder != rightFolder { return leftFolder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func exportItem(_ location: DockerLocation, to folder: URL) async throws {
        guard case .directory(let drive, let components) = location,
              location.isValid, let name = components.last, folder.isFileURL else { throw DockerError.copy }
        // Stage in a private directory. Never let docker cp overwrite a file
        // or follow an existing symlink in the user's chosen destination.
        let fm = FileManager.default
        let temp = folder.appendingPathComponent(".explorer-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let stagingFile = temp.appendingPathComponent("download")
        _ = try await run(["cp", "\(drive.id):\(location.path)", stagingFile.path])
        let attributes = try fm.attributesOfItem(atPath: stagingFile.path)
        let type = attributes[.type] as? FileAttributeType
        guard type == .typeRegular || type == .typeDirectory else { throw DockerError.copy }
        try fm.moveItem(at: stagingFile, to: folder.appendingPathComponent(name))
    }

    private static func runLocal(_ args: [String], input: URL?) async throws -> Data {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default
        let candidates = ["/Applications/Docker.app/Contents/Resources/bin/docker", "\(home)/.docker/bin/docker",
                          "/usr/local/bin/docker", "/opt/homebrew/bin/docker"]
        guard let executable = candidates.first(where: fm.isExecutableFile(atPath:)) else { throw DockerError.missing }
        guard let socket = ["\(home)/.docker/run/docker.sock", "/var/run/docker.sock"]
            .first(where: fm.fileExists(atPath:)) else { throw DockerError.offline }

        return try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["--host", "unix://" + socket] + args
            process.environment = ["HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            let inputFile = try input.map { try FileHandle(forReadingFrom: $0) }
            defer { try? inputFile?.close() }
            process.standardInput = inputFile ?? FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let deadline = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            let listing = args.contains(Self.listingScript)
            let timeout = args.first == "ps" || listing ? 10 : 300
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: deadline)
            defer { deadline.cancel() }
            var data = Data()
            while let chunk = try output.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= 16 * 1024 * 1024 else {
                    if process.isRunning { process.terminate() }
                    throw DockerError.tooLarge
                }
                data.append(chunk)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                switch args.first {
                case "ps": throw DockerError.offline
                case "cp": throw DockerError.copy
                default:
                    if listing { throw DockerError.unreadable }
                    throw DockerError.status(process.terminationStatus)
                }
            }
            return data
        }.value
    }
}

enum DockerError: LocalizedError, Equatable {
    case missing, offline, unreadable, tooLarge, copy, busy, invalidPath, exists, protectedPath, changed, notText, write

    static func status(_ code: Int32) -> DockerError {
        switch code {
        case 71: .exists
        case 72: .invalidPath
        case 73: .protectedPath
        case 74: .changed
        case 75: .unreadable
        default: .write
        }
    }

    var errorDescription: String? {
        switch self {
        case .missing: "Docker CLI is unavailable."
        case .offline: "Cannot connect to local Docker. Check that Docker Desktop is running, then refresh."
        case .unreadable: "Cannot open this folder. Check permissions or use Docker Desktop’s Files tab for images without /bin/sh."
        case .tooLarge: "This folder is too large to display."
        case .copy: "Docker could not copy this item. Check the item type, permissions and container status."
        case .busy: "Wait for the current Docker operation to finish."
        case .invalidPath: "Choose a valid item and destination on the same Docker drive."
        case .exists: "An item already exists at the destination. Choose another name or folder."
        case .protectedPath: "This operation would affect a mount point or system path. Choose another item."
        case .changed: "This file has changed since you opened it. Reopen the file before saving."
        case .notText: "The editor supports UTF-8 text files up to 4 MiB."
        case .write: "Docker could not complete the operation. Check container permissions, available tools and read-only mounts."
        }
    }
}
