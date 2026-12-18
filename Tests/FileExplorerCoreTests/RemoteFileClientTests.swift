import Foundation
import Testing
@testable import FileExplorerCore

@Suite("Remote files over the Explorer SSH subsystem")
struct RemoteFileClientTests {
    private static let helper = ProcessInfo.processInfo.environment["FILE_EXPLORER_TEST_REMOTE_HELPER"]
        .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    // Opt in with the absolute path to a locally built remote/explorer-files.
    // Only a new temporary folder is served. No SSH, Docker or guest inventory.
    @Test("Swift and Go agree on every host file operation", .enabled(if: helper != nil))
    func localHelper() async throws {
        let helperURL = try #require(Self.helper)
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let args = ["-root", root.path]
        let client = RemoteFileClient(executable: helperURL, arguments: args + ["-write"])
        let roots = try await client.perform(.init(op: "roots"))
        #expect(roots.writable)
        #expect(roots.roots.map(\.id) == ["host"])
        let folder = ["folder"]
        let filename = "Line\n$(not-a-command) ' 🧭.txt"
        let path = folder + [filename]
        let data = Data((0..<4097).flatMap { _ in UInt8.min...UInt8.max })
        let source = directory.appendingPathComponent("source")
        let target = directory.appendingPathComponent("target")
        try data.write(to: source)
        _ = try await client.perform(.init(op: "mkdir", root: "host", path: folder))
        let upload = RemoteRequest(op: "write", root: "host", path: path, size: Int64(data.count))
        _ = try await client.perform(upload, upload: source)
        await #expect(throws: RemoteFileError.exists) {
            _ = try await client.perform(upload, upload: source)
        }
        let list = try await client.perform(.init(op: "list", root: "host", path: folder))
        #expect(list.entries == [.init(name: filename, kind: "file", size: Int64(data.count))])
        _ = try await client.perform(.init(op: "read", root: "host", path: path), download: target)
        #expect(try Data(contentsOf: target) == data)
        _ = try await client.perform(.init(op: "copy", root: "host", path: folder, to: ["copy"], recursive: true))
        _ = try await client.perform(.init(op: "move", root: "host", path: path, to: ["moved"]))
        _ = try await client.perform(.init(op: "write", root: "host", path: ["moved"], replace: true))
        #expect(try Data(contentsOf: root.appendingPathComponent("moved")).isEmpty)
        #expect(try Data(contentsOf: root.appendingPathComponent("copy").appendingPathComponent(filename)) == data)
        _ = try await client.perform(.init(op: "delete", root: "host", path: ["copy"], recursive: true))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("copy").path))
        let readOnly = RemoteFileClient(executable: helperURL, arguments: args)
        await #expect(throws: RemoteFileError.denied) {
            _ = try await readOnly.perform(upload, upload: source)
        }
    }

    @Test("Explorer transfers a folder and edits plain text without overwriting concurrent edits",
          .enabled(if: helper != nil))
    func sessionRoundTrip() async throws {
        let fm = FileManager.default
        let directory = try temporaryDirectory()
        defer { try? fm.removeItem(at: directory) }
        let root = directory.appendingPathComponent("root", isDirectory: true)
        let source = directory.appendingPathComponent("folder", isDirectory: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        let output = directory.appendingPathComponent("output", isDirectory: true)
        for folder in [root, nested, output] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let bytes = Data([0, 1, 2, 254, 255])
        try bytes.write(to: nested.appendingPathComponent("data.bin"))
        let original = "Hello 🌎\n"
        let edit = "Edited\n"
        let textPath = ["folder", "message.txt"]
        try Data(original.utf8).write(to: source.appendingPathComponent("message.txt"))

        let client = RemoteFileClient(executable: try #require(Self.helper), arguments: ["-root", root.path, "-write"])
        let session = RemoteSession(client: client, current: { true })
        try await session.upload(source, root: "host", into: [])
        #expect(try await session.text(root: "host", path: textPath) == original)
        await #expect(throws: RemoteTextError.unsupported) {
            _ = try await session.text(root: "host", path: ["folder", "nested", "data.bin"])
        }
        try await session.save(edit, original: original, root: "host", path: textPath)
        await #expect(throws: RemoteFileError.conflict) {
            try await session.save("stale", original: original, root: "host", path: textPath)
        }
        let folder = RemoteEntry(name: "folder", kind: "folder")
        try await session.download(folder, root: "host", from: [], into: output)
        let received = output.appendingPathComponent("folder")
        #expect(try Data(contentsOf: received.appendingPathComponent("nested/data.bin")) == bytes)
        #expect(try Data(contentsOf: received.appendingPathComponent("message.txt")) == Data(edit.utf8))
        await #expect(throws: RemoteFileError.exists) {
            try await session.download(folder, root: "host", from: [], into: output)
        }
        #expect(try fm.contentsOfDirectory(atPath: output.path) == ["folder"])
    }

    @Test("Explorer rejects links and discards incomplete or cancelled folder downloads",
          .enabled(if: helper != nil))
    func interruptedSession() async throws {
        let fm = FileManager.default
        let directory = try temporaryDirectory()
        defer { try? fm.removeItem(at: directory) }
        let root = directory.appendingPathComponent("root", isDirectory: true)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        let output = directory.appendingPathComponent("output", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        let bytes = Data([1, 2, 3])
        let file = folder.appendingPathComponent("data")
        try bytes.write(to: file)
        let link = folder.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        let client = RemoteFileClient(executable: try #require(Self.helper), arguments: ["-root", root.path, "-write"])
        let session = RemoteSession(client: client, current: { true })
        await #expect(throws: RemoteFileError.localFile) {
            try await session.upload(link, root: "host", into: [])
        }
        await #expect(throws: RemoteFileError.denied) {
            _ = try await session.text(root: "host", path: ["folder", "link"])
        }
        let item = RemoteEntry(name: "folder", kind: "folder")
        await #expect(throws: RemoteFileError.denied) {
            try await session.download(item, root: "host", from: [], into: output)
        }
        #expect(try fm.contentsOfDirectory(atPath: output.path).isEmpty)
        try fm.removeItem(at: link)
        // Cancel after the session has received a real listing and file, before publication.
        let cancelOnFile = RemoteSession(client: client, current: {
            if let paths = FileManager.default.subpaths(atPath: output.path),
               paths.contains(where: { $0.hasSuffix("/data") }) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return true
        })
        let job = Task { try await cancelOnFile.download(item, root: "host", from: [], into: output) }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(try fm.contentsOfDirectory(atPath: output.path).isEmpty)
        #expect(try Data(contentsOf: file) == bytes)
    }
}

extension RemoteFileClientTests {
    private func fixture(_ script: String, timeout: TimeInterval = 5, arguments: [String] = []) -> RemoteFileClient {
        RemoteFileClient(executable: URL(fileURLWithPath: "/bin/sh"),
                         arguments: ["-c", "IFS= read -r header\n" + script, "fixture"] + arguments, timeout: timeout)
    }
    private var success: String { #"printf '%s\n' '{"version":1,"ok":true}'"# }
    private var read: RemoteRequest { .init(op: "read", root: "host", path: ["file"]) }

    @Test("Only an online Tailscale IP and validated SSH credentials are used")
    func sshArguments() throws {
        func client(ip: String = "100.70.80.1", online: Bool = true, user: String = "user-2", port: Int = 2222) throws -> RemoteFileClient {
            let peer = TailscalePeer(id: "a", name: "untrusted", os: "Linux", online: online,
                                     addresses: [ip], dnsName: "untrusted.example")
            return try RemoteFileClient(peer: peer, user: user, port: port)
        }
        for address in ["100.70.80.1", "fd7a:115c:a1e0::1234"] {
            let client = try client(ip: address)
            #expect(client.executable.path == "/usr/bin/ssh")
            #expect(client.arguments.suffix(7) == ["-p", "2222", "-l", "user-2", "-s", address, "explorer-files"])
            #expect(client.arguments.prefix(3) == ["-T", "-F", "/dev/null"])
            for setting in ["BatchMode=yes", "PreferredAuthentications=publickey", "StrictHostKeyChecking=yes",
                            "ClearAllForwardings=yes", "ForwardAgent=no"] {
                #expect(client.arguments.contains(setting))
            }
        }
        #expect(throws: RemoteFileError.invalid) { try client(online: false) }
        for ip in ["localhost", "10.0.0.1", "100.70.80.1/payload", "100.70.80.1\0", "-V"] {
            #expect(throws: RemoteFileError.invalid) { try client(ip: ip) }
        }
        for user in ["", "-F", "root@host", "name\n", "name with spaces", "ab/c", String(repeating: "a", count: 65)] {
            #expect(throws: RemoteFileError.invalid) { try client(user: user) }
        }
        for port in [-1, 0, 65536] {
            #expect(throws: RemoteFileError.invalid) { try client(port: port) }
        }
    }

    @Test("Reject traversal, malformed operations, and oversized headers before starting SSH")
    func validation() throws {
        for name in ["", ".", "..", "../foo", "/x", "x\0", String(repeating: "é", count: 128)] {
            #expect(!RemoteRequest.validPart(name))
        }
        for request in [RemoteRequest(op: "list", root: "docker:bad"), .init(op: "roots", root: "host"),
                        .init(op: "delete", root: "host"), .init(op: "list", root: "host", path: [".."]),
                        .init(op: "copy", root: "host", path: ["file"], to: ["../other"]),
                        .init(op: "list", root: "host", path: Array(repeating: "x", count: 257)),
                        .init(op: "write", root: "host", path: ["file"], size: 1),
                        .init(op: "move", root: "host", path: ["file"]), read] {
            #expect(throws: RemoteFileError.invalid) { try request.header(upload: nil, download: nil) }
        }
        let oversized = RemoteRequest(op: "list", root: "host", path: Array(repeating: String(repeating: "x", count: 255), count: 256))
        #expect(throws: RemoteFileError.tooLarge) { try oversized.header(upload: nil, download: nil) }
        let folder = "folder\nwith\tquotes' and \" $(test)"
        let request = RemoteRequest(op: "list", root: "docker:" + String(repeating: "0", count: 64), path: [folder])
        let header = try request.header(upload: nil, download: nil)
        #expect(header.filter { $0 == 10 }.count == 1)
        #expect(try JSONDecoder().decode(RemoteRequest.self, from: header).path == [folder])
    }

    @Test("Treat Linux names as distinct UTF-8 sequences and tolerate absent or null lists")
    func protocolValidation() throws {
        let names = ["a", "A", "é", "e\u{301}"]
        let entries = names.map { RemoteEntry(name: $0, kind: "file") }
        let decoded = try RemoteResponse.parse(JSONEncoder().encode(RemoteResponse(entries: entries)))
        #expect(Set(decoded.entries.map(\.id)).count == 4)
        #expect(Set(decoded.entries).count == 4)
        let empty = try RemoteResponse.parse(Data(#"{"ok":true,"version":1,"roots":null,"writable":null}"#.utf8))
        #expect(!empty.writable && empty.roots.isEmpty && empty.entries.isEmpty && empty.guests.isEmpty && empty.warnings.isEmpty)
        for invalid in [RemoteResponse(version: 2), .init(entries: [.init(name: "../etc", kind: "file")]),
                        .init(entries: entries + entries), .init(roots: [.init(id: "host", name: "/", kind: "docker")])] {
            #expect(throws: RemoteFileError.protocolError) { try RemoteResponse.parse(JSONEncoder().encode(invalid)) }
        }
    }

    @Test("Only publish a complete, bounded download on a clean exit")
    func stagedReads() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("file")
        let script = success + #"; printf 'xyz\000abc\n'"#
        await #expect(throws: RemoteFileError.connection) {
            _ = try await fixture(script + "; exit 1").perform(read, download: destination)
        }
        await #expect(throws: RemoteFileError.tooLarge) {
            _ = try await fixture(script).perform(read, download: destination, downloadLimit: 7)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        _ = try await fixture(script).perform(read, download: destination, downloadLimit: 8)
        #expect(try Data(contentsOf: destination) == Data("xyz\0abc\n".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        await #expect(throws: RemoteFileError.exists) {
            _ = try await fixture(success).perform(read, download: destination)
        }
        #expect(try Data(contentsOf: destination) == Data("xyz\0abc\n".utf8))
    }

    @Test("A conflicting local file created during a transfer always wins")
    func conflict() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("file")
        let client = fixture(#"printf 'other' > "$1"; "# + success, arguments: [url.path])
        await #expect(throws: RemoteFileError.exists) {
            _ = try await client.perform(read, download: url)
        }
        #expect(try Data(contentsOf: url) == Data("other".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["file"])
    }

    @Test("Only upload regular files of the expected length and reject symlinks")
    func uploadSource() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source")
        let link = directory.appendingPathComponent("link")
        try Data([1, 2]).write(to: source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let request = RemoteRequest(op: "write", root: "host", path: ["file"], size: 2)
        let client = fixture(#"[ "$(/usr/bin/wc -c)" -eq 2 ] || exit 1; "# + success)
        _ = try await client.perform(request, upload: source)
        try Data([1]).write(to: source)
        for badSource in [source, link, directory, URL(fileURLWithPath: "/dev/null")] {
            await #expect(throws: RemoteFileError.localFile) { _ = try await client.perform(request, upload: badSource) }
        }
    }

    @Test("Reject malformed responses and suppress untrusted CLI text")
    func wireErrors() async throws {
        let roots = RemoteRequest(op: "roots")
        for script in [#"echo 'banner'"#, success + "; echo extra", #"printf '{"ok":true,"version":1}'"#] {
            await #expect(throws: RemoteFileError.protocolError) { _ = try await fixture(script).perform(roots) }
        }
        let failure = #"echo '{"version":1,"ok":false,"error":"secret"}'; echo 'secret' >&2; exit 1"#
        await #expect(throws: RemoteFileError.unavailable) { _ = try await fixture(failure).perform(roots) }
        await #expect(throws: RemoteFileError.connection) { _ = try await fixture("echo secret >&2; exit 255").perform(roots) }
        await #expect(throws: RemoteFileError.tooLarge) {
            _ = try await fixture("exec /bin/dd if=/dev/zero bs=65536 count=257").perform(roots)
        }
    }

    @Test("A stalled process is stopped by cancellation and the transfer deadline")
    func interruption() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("file")
        let script = success + "; printf partial; exec /bin/sleep 5"
        await #expect(throws: RemoteFileError.timedOut) {
            _ = try await fixture(script, timeout: 0.1).perform(read, download: destination)
        }
        let client = fixture(script)
        let request = read
        let task = Task { try await client.perform(request, download: destination) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}
