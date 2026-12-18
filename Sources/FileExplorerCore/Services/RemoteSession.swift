import Darwin
import Foundation

/// A session is pinned to one selected Tailscale identity, address and SSH
/// login. Each operation rechecks the live peer list, including during a tree copy.
package struct RemoteSession: Sendable {
    let client: RemoteFileClient
    let current: @MainActor @Sendable () -> Bool

    @MainActor
    package init(peer: TailscalePeer, browser: TailscaleBrowser, user: String, port: Int) throws {
        guard browser.isCurrent(peer) else { throw RemoteFileError.unavailable }
        self.client = try RemoteFileClient(peer: peer, user: user, port: port)
        self.current = { browser.isCurrent(peer) }
    }

    init(client: RemoteFileClient, current: @escaping @MainActor @Sendable () -> Bool) {
        self.client = client
        self.current = current
    }

    @discardableResult
    package func call(_ request: RemoteRequest, upload: URL? = nil, download: URL? = nil,
                      limit: Int64? = nil) async throws -> RemoteResponse {
        try Task.checkCancellation()
        guard await current() else { throw RemoteFileError.unavailable }
        let response = try await client.perform(request, upload: upload, download: download, downloadLimit: limit)
        try Task.checkCancellation()
        guard await current() else { throw RemoteFileError.unavailable }
        return response
    }

    package func upload(_ source: URL, root: String, into folder: [String]) async throws {
        // Reject unsupported children before creating anything remotely.
        // Recheck each item at transfer time instead of following a changed link.
        try validateTree(source, depth: folder.count)
        try await send(source, root: root, into: folder)
    }

    private func validateTree(_ source: URL, depth: Int) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard source.isFileURL, RemoteRequest.validPart(source.lastPathComponent),
              depth < 256 else { throw RemoteFileError.invalid }
        let attributes = try fm.attributesOfItem(atPath: source.path)
        switch attributes[.type] as? FileAttributeType {
        case .typeRegular:
            guard fm.isReadableFile(atPath: source.path) else { throw RemoteFileError.localFile }
        case .typeDirectory:
            let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            guard children.count <= 10_000 else { throw RemoteFileError.tooLarge }
            for child in children { try validateTree(child, depth: depth + 1) }
        default:
            throw RemoteFileError.localFile
        }
    }

    private func send(_ source: URL, root: String, into folder: [String]) async throws {
        try Task.checkCancellation()
        guard source.isFileURL, RemoteRequest.validPart(source.lastPathComponent),
              folder.count < 256 else { throw RemoteFileError.invalid }
        let path = folder + [source.lastPathComponent]
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: source.path)
        switch attributes[.type] as? FileAttributeType {
        case .typeRegular:
            guard let size = (attributes[.size] as? NSNumber)?.int64Value else { throw RemoteFileError.localFile }
            try await call(RemoteRequest(op: "write", root: root, path: path, size: size), upload: source)
        case .typeDirectory:
            let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            try await call(RemoteRequest(op: "mkdir", root: root, path: path))
            for child in children {
                try await send(child, root: root, into: path)
            }
        default:
            throw RemoteFileError.localFile
        }
    }

    /// Publish the completed tree in one step. A failed download cannot leave
    /// a partial folder or replace an existing item, including a dangling link.
    package func download(_ item: RemoteEntry, root: String, from path: [String], into folder: URL) async throws {
        guard folder.isFileURL, RemoteRequest.validPart(item.name) else { throw RemoteFileError.invalid }
        let destination = folder.appendingPathComponent(item.name)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw RemoteFileError.exists }
        let stage = try stagingDirectory(in: folder)
        defer { try? FileManager.default.removeItem(at: stage) }
        let local = stage.appendingPathComponent("item")
        try await receive(item, root: root, parent: path, at: local)
        try Task.checkCancellation()
        guard renamex_np(local.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? RemoteFileError.exists : .localFile
        }
    }

    private func receive(_ item: RemoteEntry, root: String, parent: [String], at local: URL) async throws {
        guard RemoteRequest.validPart(item.name), parent.count < 256 else { throw RemoteFileError.invalid }
        let path = parent + [item.name]
        switch item.kind {
        case "file":
            try await call(RemoteRequest(op: "read", root: root, path: path), download: local)
        case "folder":
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let list = try await call(RemoteRequest(op: "list", root: root, path: path))
            for child in list.entries {
                guard RemoteRequest.validPart(child.name) else { throw RemoteFileError.protocolError }
                try await receive(child, root: root, parent: path, at: local.appendingPathComponent(child.name))
            }
        default:
            throw RemoteFileError.denied
        }
    }

    private func stagingDirectory(in folder: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let stage = folder.appendingPathComponent(".explorer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return stage
    }

    package static let textLimit: Int64 = 4 * 1_024 * 1_024

    package func text(root: String, path: [String]) async throws -> String {
        let stage = try stagingDirectory()
        defer { try? FileManager.default.removeItem(at: stage) }
        let file = stage.appendingPathComponent("text")
        try await call(RemoteRequest(op: "read", root: root, path: path), download: file, limit: Self.textLimit)
        let data = try Data(contentsOf: file)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw RemoteTextError.unsupported
        }
        return text
    }

    package func save(_ edited: String, original: String, root: String, path: [String]) async throws {
        guard edited.utf8.count <= Self.textLimit else { throw RemoteFileError.tooLarge }
        guard !edited.utf8.contains(0) else { throw RemoteTextError.unsupported }
        // Avoid knowingly overwriting someone else's changes. This is a
        // preflight check, not an exclusive lock across SSH requests.
        let latest = try await text(root: root, path: path)
        guard latest.utf8.elementsEqual(original.utf8) else { throw RemoteFileError.conflict }
        let stage = try stagingDirectory()
        defer { try? FileManager.default.removeItem(at: stage) }
        let file = stage.appendingPathComponent("text")
        try Data(edited.utf8).write(to: file, options: .withoutOverwriting)
        try await call(RemoteRequest(op: "write", root: root, path: path, size: Int64(edited.utf8.count),
                                     replace: true), upload: file)
    }
}

enum RemoteTextError: LocalizedError {
    case unsupported
    var errorDescription: String? { "This file isn’t plain UTF-8 text. Download it to open it on your Mac." }
}
