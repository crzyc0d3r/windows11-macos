import Foundation

/// Paths never become URLs in Explorer's local selection, history or trash.
package struct RemoteDirectory: Sendable {
    package let root: RemoteRoot
    package let path: [String]
    package let entries: [RemoteEntry]
    package var address: String { "/" + path.joined(separator: "/") }

    package static func load(_ root: RemoteRoot, path: [String], using session: RemoteSession) async throws -> Self {
        let response = try await session.call(RemoteRequest(op: "list", root: root.id, path: path))
        let entries = response.entries.sorted { a, b in
            if (a.kind == "folder") != (b.kind == "folder") { return a.kind == "folder" }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return Self(root: root, path: path, entries: entries)
    }

    package func create(name: String, folder: Bool) throws -> RemoteRequest {
        guard RemoteRequest.validPart(name) else { throw RemoteFileError.invalid }
        return RemoteRequest(op: folder ? "mkdir" : "write", root: root.id, path: path + [name])
    }

    package func delete(_ item: RemoteEntry) throws -> RemoteRequest {
        try validate(item)
        return RemoteRequest(op: "delete", root: root.id, path: path + [item.name], recursive: item.kind == "folder")
    }

    package func transfer(_ item: RemoteEntry, move: Bool) throws -> RemoteClipboardItem {
        try validate(item)
        return RemoteClipboardItem(rootID: root.id, path: path + [item.name], item: item, move: move)
    }

    private func validate(_ item: RemoteEntry) throws {
        guard ["folder", "file"].contains(item.kind), entries.contains(where: { $0.id == item.id && $0.kind == item.kind })
        else { throw RemoteFileError.invalid }
    }
}

/// Private to one connection. Pasting between machines, roots, or into a
/// folder's own descendants is never converted to a remote file operation.
package struct RemoteClipboardItem: Sendable {
    let rootID: String
    let path: [String]
    package let item: RemoteEntry
    package let move: Bool

    package func request(in folder: RemoteDirectory, name: String? = nil) throws -> RemoteRequest {
        let name = name ?? item.name
        guard folder.root.id == rootID, RemoteRequest.validPart(name) else { throw RemoteFileError.invalid }
        let destination = folder.path + [name]
        guard !destination.starts(with: path, by: { $0.utf8.elementsEqual($1.utf8) }) else {
            throw RemoteFileError.conflict
        }
        return RemoteRequest(op: move ? "move" : "copy", root: rootID, path: path, to: destination,
                             recursive: !move && item.kind == "folder")
    }
}
