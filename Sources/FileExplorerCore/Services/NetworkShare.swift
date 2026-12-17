import Foundation
import NetFS

/// macOS presents the share picker and handles authentication. No credentials
/// are collected by Explorer. Never invoked during Tailscale discovery.
enum NetworkShare {
    static func mount(_ server: URL) async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) {
            var points: Unmanaged<CFArray>?
            let status = NetFSMountURLSync(server as CFURL, nil, nil, nil, nil, nil, &points)
            let paths = points?.takeRetainedValue() as? [String] ?? []
            if status == -128 || status == ECANCELED { throw CancellationError() }
            if status == EEXIST {
                let key = URLResourceKey.volumeURLForRemountingKey
                let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [key]) ?? []
                let matches = mounted.filter {
                    let url = try? $0.resourceValues(forKeys: [key]).volumeURLForRemounting
                    return url?.scheme == "smb" && url?.host == server.host
                }
                if !matches.isEmpty { return matches }
            }
            guard status == 0, !paths.isEmpty else { throw MountError(status: status) }
            return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }.value
    }

    private struct MountError: LocalizedError {
        let status: Int32
        var errorDescription: String? {
            switch status {
            case -5998, -6003: "No SMB shares are available for this account."
            case EACCES, EPERM: "The server denied access. Check the account’s sharing permissions."
            default: "Check that SMB file sharing is enabled and reachable over Tailscale (error \(status))."
            }
        }
    }
}
