import Foundation
import Observation

/// Transient status only. Neither the peer list nor the tailnet is stored in
/// tabs, history or preferences.
package struct TailscalePeer: Identifiable, Hashable, Sendable {
    package let id: String
    package let name: String
    package let os: String
    package let online: Bool
    package let addresses: [String]
    package let dnsName: String?

    package var ip: String {
        addresses.first { !$0.contains(":") } ?? addresses.first ?? ""
    }

    /// Only the literal Tailscale address can become a connection target.
    /// Hostnames and DNS names are for display and filtering.
    package var smbURL: URL? {
        guard online, TailscaleClient.validAddress(ip) else { return nil }
        let host = ip.contains(":") ? "[\(ip)]" : ip
        return URL(string: "smb://\(host)/")
    }
}

@MainActor
@Observable
package final class TailscaleBrowser {
    package private(set) var peers: [TailscalePeer] = []
    package private(set) var message: String?
    package private(set) var isLoading = false
    package private(set) var isConnected = false

    private let client: TailscaleClient?
    @ObservationIgnored private var discovery: Task<Void, Never>?

    init(client: TailscaleClient? = TailscaleClient()) {
        self.client = client
        if client == nil {
            isConnected = true
            peers = [
                TailscalePeer(id: "studio", name: "Design Studio", os: "macOS", online: true,
                              addresses: ["100.80.10.12", "fd7a:115c:a1e0::12"], dnsName: "studio.example.test"),
                TailscalePeer(id: "media", name: "Media Server", os: "Linux", online: true,
                              addresses: ["100.80.10.24"], dnsName: "media.example.test"),
                TailscalePeer(id: "desktop", name: "Office Desktop", os: "Windows", online: true,
                              addresses: ["100.80.10.36"], dnsName: "desktop.example.test"),
                TailscalePeer(id: "laptop", name: "Travel Laptop", os: "Windows", online: false,
                              addresses: ["100.80.10.48"], dnsName: "laptop.example.test")
            ]
        } else {
            message = "Checking Tailscale…"
        }
    }

    package func isCurrent(_ peer: TailscalePeer) -> Bool {
        isConnected && peer.online && TailscaleClient.validAddress(peer.ip)
            && peers.contains { $0.id == peer.id && $0.online && $0.ip == peer.ip }
    }

    package func filteredPeers(matching text: String) -> [TailscalePeer] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return peers }
        return peers.filter { peer in
            ([peer.name, peer.dnsName ?? "", peer.os] + peer.addresses).contains {
                $0.localizedStandardContains(query)
            }
        }
    }

    // A sidebar and the active tab may ask for the same status concurrently.
    package func discover() async {
        guard let client else { return }
        if let discovery { return await discovery.value }
        isLoading = true
        let task = Task {
            do {
                peers = try await client.peers()
                isConnected = true
                message = peers.isEmpty ? "No other Tailscale devices" : nil
            } catch {
                peers = []
                isConnected = false
                // Never show CLI diagnostics, authorization URLs or raw JSON.
                message = (error as? TailscaleError ?? .offline).localizedDescription
            }
            isLoading = false
        }
        discovery = task
        await task.value
        discovery = nil
    }

    package func monitor() async {
        guard client != nil else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            await discover()
        }
    }
}
