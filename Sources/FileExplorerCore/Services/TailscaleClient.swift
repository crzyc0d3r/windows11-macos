import Foundation
import Network

/// Read the local client's peer map. No DNS lookups, probes, network
/// connections or changes to the current Tailscale session are needed.
struct TailscaleClient: Sendable {
    typealias Run = @Sendable ([String]) async throws -> Data
    private let run: Run

    init(run: @escaping Run = TailscaleClient.runLocal) {
        self.run = run
    }

    func statusData() async throws -> Data {
        try await run(["status", "--json"])
    }

    func peers() async throws -> [TailscalePeer] {
        let data = try await statusData()
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else {
            throw TailscaleError.unreadable
        }
        switch status.backendState {
        case "Running": break
        case "NeedsLogin": throw TailscaleError.signIn
        case "NeedsMachineAuth": throw TailscaleError.needsApproval
        default: throw TailscaleError.disconnected
        }
        guard status.local?.Online != false else { throw TailscaleError.disconnected }
        let localIPs = Set((status.addresses ?? []) + (status.local?.TailscaleIPs ?? []))
        var seen = Set<String>()
        let devices = (status.peers ?? [:]).values.compactMap { peer -> TailscalePeer? in
            // Sharee nodes and stale engine records are excluded by the CLI's
            // normal device listing. Never use public endpoints or routes.
            guard peer.ShareeNode != true, peer.InNetworkMap != false,
                  let ips = peer.TailscaleIPs, localIPs.isDisjoint(with: ips) else { return nil }
            let addresses = ips.filter(Self.validAddress)
            guard let first = addresses.first else { return nil }
            let id = Self.label(peer.ID) ?? first
            guard id != status.local?.ID, seen.insert(id).inserted else { return nil }
            let dns = Self.label(peer.DNSName)?.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let name = Self.label(peer.HostName) ?? dns?.split(separator: ".").first.map(String.init) ?? first
            return TailscalePeer(id: id, name: name, os: Self.platform(peer.OS),
                                 online: peer.Online == true && peer.Expired != true,
                                 addresses: addresses, dnsName: dns?.isEmpty == false ? dns : nil)
        }
        return devices.sorted {
            if $0.online != $1.online { return $0.online }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    // Only device addresses in Tailscale's CGNAT or private IPv6 ranges.
    // Reject scope identifiers, hostnames, ports and URL syntax explicitly.
    static func validAddress(_ text: String) -> Bool {
        guard text.utf8.count <= 45, text.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return false }
        if let v4 = IPv4Address(text)?.rawValue {
            return v4[0] == 100 && (64...127).contains(v4[1])
        }
        return IPv6Address(text)?.rawValue.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) == true
    }

    private static func label(_ input: String?) -> String? {
        guard let value = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 255,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func platform(_ input: String?) -> String {
        let value = label(input) ?? "Unknown"
        switch value.lowercased() {
        case "darwin", "macos": return "macOS"
        case "ios": return "iOS"
        case "windows", "linux", "android": return value.capitalized
        default: return value
        }
    }

    // Decode only display and membership fields, ignoring accounts, auth URLs,
    // physical endpoints and keys. Discard the map's node-key identifiers.
    private struct Status: Decodable {
        let backendState: String
        let addresses: [String]?
        let local: Node?
        let peers: [String: Node]?

        enum CodingKeys: String, CodingKey {
            case backendState = "BackendState", addresses = "TailscaleIPs", local = "Self", peers = "Peer"
        }
    }

    private struct Node: Decodable {
        let ID, HostName, DNSName, OS: String?
        let Online, InNetworkMap, ShareeNode, Expired: Bool?
        let TailscaleIPs: [String]?
    }

    private static func runLocal(_ arguments: [String]) async throws -> Data {
        let candidates = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale",
                          "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw TailscaleError.missing
        }
        return try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            // The app bundle contains both the GUI and CLI. Force CLI mode
            // even when Explorer was launched outside of Terminal.
            process.environment = ["TAILSCALE_BE_CLI": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                                   "HOME": FileManager.default.homeDirectoryForCurrentUser.path]
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let timeout = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
            defer {
                timeout.cancel()
                if process.isRunning { process.terminate() }
            }
            var data = Data()
            while let chunk = try output.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= 16 * 1024 * 1024 else { throw TailscaleError.unreadable }
                data.append(chunk)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw TailscaleError.offline }
            return data
        }.value
    }
}

enum TailscaleError: LocalizedError {
    case missing, offline, disconnected, signIn, needsApproval, unreadable

    var errorDescription: String? {
        switch self {
        case .missing: "The Tailscale app or CLI is unavailable."
        case .offline: "Cannot read local Tailscale status. Open Tailscale and refresh."
        case .disconnected: "Tailscale is disconnected. Connect in Tailscale and refresh."
        case .signIn: "Sign in to Tailscale and refresh."
        case .needsApproval: "This Mac needs approval in Tailscale."
        case .unreadable: "Cannot read the Tailscale device list."
        }
    }
}
