import Foundation

extension DockerClient {
    // All paths are absolute argv elements. No shell expansion of user input,
    // no elevated --user, and no writes via the Docker daemon's root-owned cp.
    private static let helpers = #"""
    set -eu
    check_parent() {
        parent=${1%/*}
        cd -P "${parent:-/}" || exit 72
        resolved="${PWD%/}/${1##*/}"
        case "$resolved" in /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*) exit 73;; esac
    }
    check_source() {
        check_parent "$1"
        [ -L "$1" ] || [ -f "$1" ] || [ -d "$1" ] || exit 72
        if [ -d /proc/self ] && [ ! -r /proc/self/mountinfo ]; then exit 73; fi
        if [ -r /proc/self/mountinfo ]; then
            while read -r id parent device root mount rest; do
                mount=$(printf '%b.' "$mount")
                case "${mount%.}" in "$resolved"|"$resolved"/*) exit 73;; esac
            done < /proc/self/mountinfo
        fi
    }
    check_free() {
        check_parent "$1"
        if [ -L "$1" ] || [ -e "$1" ]; then exit 71; fi
    }
    stage() {
        (umask 077 && mkdir "$1")
        work=$1
        trap 'rm -r "$work"' EXIT
    }
    publish() {
        check_free "$2"
        mv -n "$1" "$2"
        if [ -L "$1" ] || [ -e "$1" ]; then exit 71; fi
    }
    """#

    private func execute(
        _ script: String, at item: DockerLocation, arguments: [String] = [], input: URL? = nil
    ) async throws -> Data {
        guard case .directory(let drive, let parts) = item, item.isValid, !parts.isEmpty else {
            throw DockerError.invalidPath
        }
        let prefix = input == nil ? ["exec"] : ["exec", "-i"]
        return try await run(prefix + [drive.id, "/bin/sh", "-c", Self.helpers + "\n" + script,
                                       "explorer", item.path] + arguments, input: input)
    }

    private func stagingPath(for item: DockerLocation) throws -> String {
        guard item.isValid, case .docker(let parent) = item.parent, parent != .root else {
            throw DockerError.invalidPath
        }
        return parent.appending(".explorer-\(UUID().uuidString)").path
    }

    func create(_ item: DockerLocation, folder: Bool) async throws {
        // Noclobber protects an existing file even if it appeared after check_free.
        let command = folder ? #"mkdir "$1""# : #"set -C; : > "$1""#
        _ = try await execute(#"check_free "$1""# + "\n" + command, at: item)
    }

    func transfer(_ source: DockerLocation, to target: DockerLocation, move: Bool) async throws {
        guard source.isValid, target.isValid,
              case .directory(let drive, let parts) = source,
              case .directory(let other, let destination) = target,
              drive.id == other.id, !destination.isEmpty, !destination.starts(with: parts) else {
            throw DockerError.invalidPath
        }
        let script = #"""
        check_source "$1"
        check_free "$2"
        if [ -d "$1" ] && [ ! -L "$1" ]; then
            src=$(cd -P "$1" && printf '%s.' "$PWD")
            case "$PWD" in "${src%.}"|"${src%.}"/*) exit 72;; esac
        fi
        if [ "$4" = move ]; then
            publish "$1" "$2"
        else
            stage "$3"
            cp -RPp "$1" "$3/item"
            publish "$3/item" "$2"
        fi
        """#
        _ = try await execute(script, at: source, arguments: [
            target.path, try stagingPath(for: target), move ? "move" : "copy"
        ])
    }

    func delete(_ item: DockerLocation, expectedKind: DockerEntry.Kind? = nil) async throws {
        _ = try await execute(#"""
        check_source "$1"
        if [ -d "$1" ] && [ ! -L "$1" ]; then
            [ "$2" = d ] || [ -z "$2" ] || exit 74
            rm -r "$1"
        else
            [ "$2" != d ] || exit 74
            rm "$1"
        fi
        """#, at: item, arguments: [expectedKind.map { String($0.rawValue) } ?? ""])
    }

    private static let textLimit = 4 * 1024 * 1024

    func readText(_ item: DockerLocation) async throws -> String {
        let bytes = try await execute(#"""
        [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || exit 75
        head -c "$2" "$1" || exit 75
        """#, at: item, arguments: [String(Self.textLimit + 1)])
        guard bytes.count <= Self.textLimit, !bytes.contains(0),
              let text = String(data: bytes, encoding: .utf8) else { throw DockerError.notText }
        return text
    }

    func saveText(_ text: String, at item: DockerLocation, original: String) async throws {
        let remoteTemp = try stagingPath(for: item)
        guard !text.utf8.contains(0), text.utf8.count <= Self.textLimit,
              original.utf8.count <= Self.textLimit else { throw DockerError.notText }
        let payload = try temporaryPayload()
        defer { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
        // Compare bytes immediately before publishing, including trailing
        // newlines. The document never appears in command arguments or logs.
        try (Data(original.utf8) + Data(text.utf8)).write(to: payload)
        _ = try await execute(#"""
        check_source "$1"
        [ -f "$1" ] && [ ! -L "$1" ] && [ -w "$1" ] || exit 74
        stage "$2"
        cat > "$2/payload"
        [ "$(wc -c < "$2/payload")" -eq "$(($3 + $4))" ] || exit 74
        if [ "$3" -eq 0 ]; then : > "$2/original"
        else head -c "$3" "$2/payload" > "$2/original"; fi
        cp -p "$1" "$2/output"
        if [ "$4" -eq 0 ]; then : > "$2/output"
        else tail -c "$4" "$2/payload" > "$2/output"; fi
        [ ! -L "$1" ] && [ -f "$1" ] && cmp -s "$1" "$2/original" || exit 74
        mv -f "$2/output" "$1"
        """#, at: item, arguments: [
            remoteTemp, String(original.utf8.count), String(text.utf8.count)
        ], input: payload)
    }

    func importItem(_ source: URL, to folder: DockerLocation) async throws {
        guard source.isFileURL, folder.isValid, DockerLocation.validName(source.lastPathComponent) else {
            throw DockerError.invalidPath
        }
        let target = folder.appending(source.lastPathComponent)
        let stage = try stagingPath(for: target)
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        switch attributes[.type] as? FileAttributeType {
        case .typeRegular:
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            _ = try await execute(#"""
            check_free "$1"
            stage "$2"
            cat > "$2/item"
            [ "$(wc -c < "$2/item")" -eq "$4" ] || exit 74
            chmod "$3" "$2/item"
            publish "$2/item" "$1"
            """#, at: target, arguments: [stage, String(mode & 0o777, radix: 8), String(size)], input: source)
        case .typeDirectory:
            let payload = try temporaryPayload()
            defer { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
            // Use the installed macOS tar and let the container's configured
            // user extract the tree. A failed import leaves no partial target.
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.environment = ["COPYFILE_DISABLE": "1"]
            tar.arguments = ["-cf", payload.path, "-C", source.path, "."]
            tar.standardError = FileHandle.nullDevice
            try tar.run()
            tar.waitUntilExit()
            guard tar.terminationStatus == 0 else { throw DockerError.copy }
            _ = try await execute(#"""
            check_free "$1"
            stage "$2"
            mkdir "$2/item"
            tar -xopf - -C "$2/item"
            publish "$2/item" "$1"
            """#, at: target, arguments: [stage], input: payload)
        default: throw DockerError.copy
        }
    }

    private func temporaryPayload() throws -> URL {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("explorer-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return directory.appendingPathComponent("payload")
    }
}
