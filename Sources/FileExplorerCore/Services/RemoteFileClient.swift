import Darwin
import Foundation
import Synchronization

/// One bounded request per SSH subsystem session. Only the selected peer's
/// literal Tailscale IP, validated login and port can affect SSH arguments.
package struct RemoteFileClient: Sendable {
    let executable: URL
    let arguments: [String]
    let timeout: TimeInterval

    package init(peer: TailscalePeer, user: String, port: Int) throws {
        guard peer.online, TailscaleClient.validAddress(peer.ip), Self.validUser(user), (1...65535).contains(port)
        else { throw RemoteFileError.invalid }
        executable = URL(fileURLWithPath: "/usr/bin/ssh")
        arguments = [
            "-T", "-F", "/dev/null", "-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
            "-p", String(port), "-l", user, "-s", peer.ip, "explorer-files"
        ]
        timeout = 3600
    }

    package static func validUser(_ user: String) -> Bool {
        guard let first = user.first, first.isLetter || first.isNumber || first == "_",
              user.utf8.count <= 64 else { return false }
        return user.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
    }

    // Test a local helper or fixture using the same wire protocol and file I/O.
    init(executable: URL, arguments: [String], timeout: TimeInterval = 30) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
    }

    package func perform(_ request: RemoteRequest, upload: URL? = nil, download: URL? = nil,
                         downloadLimit: Int64? = nil) async throws -> RemoteResponse {
        try Task.checkCancellation()
        let line = try request.header(upload: upload, download: download)
        let job = RemoteTransfer()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try job.run(self, header: line, upload: upload, size: request.size,
                                    download: download, limit: downloadLimit ?? .max)
                    })
                }
            }
        } onCancel: {
            job.stop(CancellationError())
        }
    }
}

/// Drain stdout while writing stdin so a service can reject an upload before
/// consuming its body. Both file streams use bounded buffers.
private final class RemoteTransfer: Sendable {
    private let process = Process()
    private let stopped = Mutex<Error?>(nil)
    private static let chunk = 64 * 1024

    func stop(_ error: Error) {
        stopped.withLock { if $0 == nil { $0 = error } }
        if process.isRunning { process.terminate() }
    }

    private func checkStopped() throws {
        if let error = stopped.withLock({ $0 }) { throw error }
    }

    func run(_ client: RemoteFileClient, header: Data, upload: URL?, size: Int64,
             download: URL?, limit: Int64) throws -> RemoteResponse {
        try checkStopped()
        let source = try upload.map { try Self.source($0, expected: size) }
        defer { try? source?.close() }
        let stage = try download.map { try StagedDownload(destination: $0) }
        defer { stage?.discard() }

        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw RemoteFileError.connection }
        process.executableURL = client.executable
        process.arguments = client.arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ["PATH": "/usr/bin:/bin", "SSH_ASKPASS_REQUIRE": "never"]
        environment["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
        process.environment = environment

        try checkStopped()
        let deadline = DispatchWorkItem { [weak self] in self?.stop(RemoteFileError.timedOut) }
        DispatchQueue.global().asyncAfter(deadline: .now() + client.timeout, execute: deadline)
        defer { deadline.cancel() }
        do { try process.run() } catch { throw RemoteFileError.connection }

        let sent = Mutex(false)
        let send = DispatchWorkItem {
            defer { try? writer.close() }
            do {
                try self.checkStopped()
                try writer.write(contentsOf: header)
                if let source {
                    var left = size
                    while left > 0 {
                        guard let block = try source.read(upToCount: Int(min(Int64(Self.chunk), left))),
                              !block.isEmpty else { return }
                        try writer.write(contentsOf: block)
                        left -= Int64(block.count)
                    }
                }
                sent.withLock { $0 = true }
            } catch {
                // Prefer the helper's error if it deliberately closed stdin.
            }
        }
        DispatchQueue.global(qos: .utility).async(execute: send)
        let result = Result {
            try checkStopped()
            return try receive(output.fileHandleForReading, sink: stage?.file, limit: limit)
        }
        if case .failure = result, process.isRunning { process.terminate() }
        process.waitUntilExit()
        send.wait()
        try checkStopped()
        do {
            let response = try result.get()
            guard process.terminationStatus == 0 else { throw RemoteFileError.connection }
            guard sent.withLock({ $0 }) else { throw RemoteFileError.localFile }
            try stage?.publish()
            return response
        } catch {
            throw error as? RemoteFileError ?? .localFile
        }
    }

    private static func source(_ url: URL, expected: Int64) throws -> FileHandle {
        guard url.isFileURL else { throw RemoteFileError.invalid }
        var initial = stat()
        guard lstat(url.path, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG else { throw RemoteFileError.localFile }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw RemoteFileError.localFile }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_dev == initial.st_dev, info.st_ino == initial.st_ino,
              info.st_size == expected else {
            close(fd)
            throw RemoteFileError.localFile
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func receive(_ input: FileHandle, sink: FileHandle?, limit: Int64) throws -> RemoteResponse {
        var line = Data()
        var response: RemoteResponse?
        var remaining = limit
        while var block = try input.read(upToCount: Self.chunk), !block.isEmpty {
            try checkStopped()
            if response == nil {
                let end = block.firstIndex(of: 10)
                line.append(block[..<(end ?? block.endIndex)])
                guard line.count < 16 * 1024 * 1024 else { throw RemoteFileError.tooLarge }
                guard let end else { continue }
                response = try RemoteResponse.parse(line)
                block = block[(end + 1)...]
            }
            if !block.isEmpty {
                guard let sink else { throw RemoteFileError.protocolError }
                guard block.count <= remaining else { throw RemoteFileError.tooLarge }
                try sink.write(contentsOf: block)
                remaining -= Int64(block.count)
            }
        }
        guard let response else { throw line.isEmpty ? RemoteFileError.connection : .protocolError }
        return response
    }
}

/// Keep incomplete data private on the destination volume. RENAME_EXCL
/// atomically refuses to replace even a dangling symlink or a late arrival.
private struct StagedDownload {
    let destination: URL
    let temporary: URL
    let file: FileHandle

    init(destination: URL) throws {
        guard destination.isFileURL, !destination.hasDirectoryPath,
              RemoteRequest.validPart(destination.lastPathComponent) else { throw RemoteFileError.invalid }
        self.destination = destination
        temporary = destination.deletingLastPathComponent().appendingPathComponent(".explorer-\(UUID().uuidString)")
        var info = stat()
        guard lstat(destination.path, &info) != 0 else { throw RemoteFileError.exists }
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw RemoteFileError.localFile }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func publish() throws {
        try file.close()
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? RemoteFileError.exists : .localFile
        }
    }

    func discard() {
        try? file.close()
        unlink(temporary.path)
    }
}
