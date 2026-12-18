import Foundation

package struct RemoteRoot: Codable, Hashable, Sendable, Identifiable {
    package let id: String
    package let name: String
    package let kind: String

    package init(id: String, name: String, kind: String) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

package struct RemoteGuest: Codable, Hashable, Sendable, Identifiable {
    package let id: String
    package let name: String
    package let kind: String
    package let state: String

    package init(id: String, name: String, kind: String, state: String) {
        self.id = id
        self.name = name
        self.kind = kind
        self.state = state
    }
}

package struct RemoteEntry: Codable, Hashable, Sendable, Identifiable {
    package let name: String
    package let kind: String
    package let size: Int64?

    // Linux can store two canonically equivalent names in the same folder.
    package var id: String { Data(name.utf8).base64EncodedString() }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.kind == rhs.kind && lhs.size == rhs.size
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(kind)
        hasher.combine(size)
    }

    package init(name: String, kind: String, size: Int64? = nil) {
        self.name = name
        self.kind = kind
        self.size = size
    }
}

package struct RemoteRequest: Codable, Sendable {
    package let version: Int
    package let op: String
    package let root: String
    package let path, to: [String]
    package let size: Int64
    package let replace, recursive: Bool

    package init(op: String, root: String = "", path: [String] = [], to: [String] = [],
                 size: Int64 = 0, replace: Bool = false, recursive: Bool = false) {
        self.version = 1
        self.op = op
        self.root = root
        self.path = path
        self.to = to
        self.size = size
        self.replace = replace
        self.recursive = recursive
    }

    package static func validPart(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
            && !name.utf8.contains(0) && !name.utf8.contains(47)
    }
}

package struct RemoteResponse: Codable, Sendable {
    package let version: Int
    package let ok: Bool
    package let error: String?
    package let writable: Bool
    package let roots: [RemoteRoot]
    package let entries: [RemoteEntry]
    package let guests: [RemoteGuest]
    package let warnings: [String]

    package init(version: Int = 1, ok: Bool = true, error: String? = nil, writable: Bool = false,
                 roots: [RemoteRoot] = [], entries: [RemoteEntry] = [], guests: [RemoteGuest] = [],
                 warnings: [String] = []) {
        self.version = version
        self.ok = ok
        self.error = error
        self.writable = writable
        self.roots = roots
        self.entries = entries
        self.guests = guests
        self.warnings = warnings
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        ok = try container.decode(Bool.self, forKey: .ok)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        writable = try container.decodeIfPresent(Bool.self, forKey: .writable) ?? false
        roots = try container.decodeIfPresent([RemoteRoot].self, forKey: .roots) ?? []
        entries = try container.decodeIfPresent([RemoteEntry].self, forKey: .entries) ?? []
        guests = try container.decodeIfPresent([RemoteGuest].self, forKey: .guests) ?? []
        warnings = try container.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }
}

package enum RemoteFileError: String, LocalizedError, Sendable {
    case invalid, denied, tooLarge, unavailable, exists, notFound, conflict
    case connection, timedOut, localFile, protocolError

    package var errorDescription: String? {
        switch self {
        case .invalid: "Check the peer, SSH login, port and file name."
        case .denied: "The account or remote file service does not allow this operation."
        case .tooLarge: "This file or folder exceeds the size limit for this operation."
        case .unavailable: "The remote file system is unavailable."
        case .exists: "An item with that name already exists. Choose another name."
        case .notFound: "The remote item was not found. Refresh the folder and try again."
        case .conflict: "The item changed or cannot be modified. Refresh before trying again."
        case .connection: "SSH failed. Check the login, trusted host key and explorer-files subsystem."
        case .timedOut: "The remote operation timed out. Refresh to check the result."
        case .localFile: "Check the local file, permissions and available disk space."
        case .protocolError: "The remote file service sent an invalid or incompatible response."
        }
    }
}

extension RemoteRequest {
    static func validRoot(_ root: String) -> Bool {
        root == "host" || (root.hasPrefix("docker:") && root.utf8.count == 71
            && root.dropFirst(7).allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase })
    }

    func header(upload: URL?, download: URL?) throws -> Data {
        guard version == 1, path.count <= 256, to.count <= 256,
              path.allSatisfy(Self.validPart), to.allSatisfy(Self.validPart),
              size >= 0, size == 0 || upload != nil,
              op == "write" || (!replace && upload == nil),
              op == "copy" || op == "delete" || !recursive,
              (op == "move" || op == "copy") == !to.isEmpty,
              (op == "read") == (download != nil)
        else { throw RemoteFileError.invalid }
        if op == "roots" {
            guard root.isEmpty, path.isEmpty else { throw RemoteFileError.invalid }
        } else {
            guard Self.validRoot(root),
                  ["list", "read", "write", "mkdir", "copy", "move", "delete"].contains(op),
                  op == "list" || !path.isEmpty else { throw RemoteFileError.invalid }
        }
        var line = try JSONEncoder().encode(self)
        line.append(10)
        guard line.count <= 64 * 1024 else { throw RemoteFileError.tooLarge }
        return line
    }
}

extension RemoteResponse {
    static func parse(_ line: Data) throws -> Self {
        guard let response = try? JSONDecoder().decode(Self.self, from: line), response.version == 1
        else { throw RemoteFileError.protocolError }
        guard response.ok else {
            // A remote reply cannot report a local disk, login or timeout error.
            let error = RemoteFileError(rawValue: response.error ?? "") ?? .unavailable
            switch error {
            case .invalid, .denied, .tooLarge, .unavailable, .exists, .notFound, .conflict: throw error
            default: throw RemoteFileError.unavailable
            }
        }
        guard response.error == nil, response.entries.count <= 10_000,
              response.entries.allSatisfy({
                  RemoteRequest.validPart($0.name) && ($0.size ?? 0) >= 0
                      && ["file", "folder", "link", "other"].contains($0.kind)
              }),
              response.roots.allSatisfy({
                  RemoteRequest.validRoot($0.id) && $0.kind == ($0.id == "host" ? "host" : "docker")
              }),
              Set(response.entries.map(\.id)).count == response.entries.count,
              Set(response.roots.map(\.id)).count == response.roots.count,
              Set(response.guests.map(\.id)).count == response.guests.count
        else { throw RemoteFileError.protocolError }
        return response
    }
}
