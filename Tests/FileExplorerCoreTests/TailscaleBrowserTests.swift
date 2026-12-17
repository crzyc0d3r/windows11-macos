import Foundation
import Testing
@testable import FileExplorerCore

@Suite("Local Tailscale devices")
struct TailscaleBrowserTests {
    private static let connected = Data(#"""
    {
      "BackendState":"Running",
      "Self":{"ID":"this-mac","Online":true,"TailscaleIPs":["100.68.2.1"]},
      "Peer":{
        "k1":{"ID":"p1","HostName":"Studio 10","DNSName":"desk.example.test.","OS":"darwin",
              "Online":true,"TailscaleIPs":["fd7a:115c:a1e0::10","100.68.2.10"]},
        "k2":{"ID":"p2","HostName":"Studio 2","OS":"windows","Online":true,
              "TailscaleIPs":["100.68.2.2"],"Addrs":["198.51.100.1:443"]},
        "k3":{"ID":"p3","DNSName":"archive.example.test.","OS":"linux","Online":false,
              "TailscaleIPs":["100.68.2.3"]},
        "k4":{"ID":"p4","HostName":"V6 Only","Online":true,"TailscaleIPs":["fd7a:115c:a1e0::4"]},
        "k5":{"ID":"p5","ShareeNode":true,"TailscaleIPs":["100.68.2.5"]},
        "k6":{"ID":"p6","InNetworkMap":false,"TailscaleIPs":["100.68.2.6"]},
        "k7":{"ID":"this-mac","TailscaleIPs":["100.68.2.7"]},
        "k8":{"ID":"p8","TailscaleIPs":["100.68.2.1"]},
        "k9":{"ID":"p9","TailscaleIPs":null,"AllowedIPs":["100.68.2.9/32"]},
        "k10":{"ID":"p10","TailscaleIPs":["100.68.2.10@other.example.test","127.0.0.1"]}
      }
    }
    """#.utf8)

    @MainActor
    @Test("Only status is requested. Results exclude this Mac, hidden peers, stale routes and public endpoints")
    func status() async throws {
        let browser = TailscaleBrowser(client: TailscaleClient { args in
            #expect(args == ["status", "--json"])
            return Self.connected
        })
        await browser.discover()
        #expect(browser.isConnected)
        #expect(browser.message == nil)
        #expect(browser.peers.map(\.name) == ["Studio 2", "Studio 10", "V6 Only", "archive"])
        #expect(browser.filteredPeers(matching: "  STUDIO ").map(\.id) == ["p2", "p1"])
        #expect(browser.filteredPeers(matching: "Linux").map(\.id) == ["p3"])
        #expect(browser.filteredPeers(matching: "100.68.2.2").map(\.id) == ["p2"])
        #expect(browser.filteredPeers(matching: "FD7A").map(\.id) == ["p1", "p4"])
        #expect(browser.filteredPeers(matching: "198.51.100.1").isEmpty)
        #expect(browser.filteredPeers(matching: " ") == browser.peers)
        let studio = try #require(browser.filteredPeers(matching: "desk.example").first)
        #expect(studio.dnsName == "desk.example.test")
        #expect(studio.os == "macOS")
        #expect(studio.ip == "100.68.2.10")
        #expect(studio.smbURL?.absoluteString == "smb://100.68.2.10/")
        let v6 = try #require(browser.peers.first { $0.id == "p4" })
        #expect(v6.smbURL?.absoluteString == "smb://[fd7a:115c:a1e0::4]/")
        #expect(browser.peers.last?.smbURL == nil)
    }

    @Test("SMB targets require an online peer and a literal Tailscale address")
    func addressValidation() {
        for value in ["", "smb://example.test", "100.68.2.1/path", "100.68.2.1:445",
                      "100.68.2.1\0other", "8.8.8.8", "::1", "fd7a:115c:a1e0::1%en0"] {
            let peer = TailscalePeer(id: "peer", name: "Device", os: "Linux", online: true,
                                     addresses: [value], dnsName: "host.example.test")
            #expect(peer.smbURL == nil)
        }
    }

    @MainActor
    @Test("Disconnect removes stale peers. Empty and unavailable states are distinct and do not leak CLI output")
    func unavailable() async {
        actor Responses {
            var data = [TailscaleBrowserTests.connected,
                        Data(#"{"BackendState":"Stopped","Peer":{"p":{"TailscaleIPs":["100.68.2.2"]}}}"#.utf8),
                        Data(#"{"BackendState":"NeedsLogin","AuthURL":"sensitive"}"#.utf8),
                        Data(#"{"BackendState":"Running","Peer":null}"#.utf8),
                        Data("sensitive".utf8)]
            func next() -> Data { data.removeFirst() }
        }
        let responses = Responses()
        let browser = TailscaleBrowser(client: TailscaleClient { _ in await responses.next() })
        await browser.discover()
        #expect(!browser.peers.isEmpty)
        await browser.discover()
        #expect(browser.peers.isEmpty)
        #expect(!browser.isConnected)
        #expect(browser.message == TailscaleError.disconnected.localizedDescription)
        await browser.discover()
        #expect(browser.message == TailscaleError.signIn.localizedDescription)
        await browser.discover()
        #expect(browser.isConnected)
        #expect(browser.peers.isEmpty)
        #expect(browser.message != nil)
        await browser.discover()
        #expect(browser.message == TailscaleError.unreadable.localizedDescription)
        #expect(!browser.isLoading)
        for failure in [TailscaleError.missing, .offline] {
            let unavailable = TailscaleBrowser(client: TailscaleClient { _ in throw failure })
            await unavailable.discover()
            #expect(!unavailable.isConnected)
            #expect(unavailable.peers.isEmpty)
            #expect(unavailable.message == failure.localizedDescription)
        }
    }

    @MainActor
    @Test("Optional live local Tailscale discovery",
          .enabled(if: ProcessInfo.processInfo.environment["FILE_EXPLORER_TEST_TAILSCALE"] == "1"))
    func liveDiscovery() async throws {
        // Compare with the very same CLI response. Tailscale can reconnect
        // while the suite is running, including between two CLI invocations.
        let data = try await TailscaleClient().statusData()
        let status = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let state = status?["BackendState"] as? String
        let browser = TailscaleBrowser(client: TailscaleClient { _ in data })
        await browser.discover()
        if state == "Stopped" {
            print("Tailscale reported Stopped.")
            #expect(!browser.isConnected)
            #expect(browser.peers.isEmpty)
            #expect(browser.message == TailscaleError.disconnected.localizedDescription)
            return
        }
        try #require(state == "Running")
        try #require(browser.isConnected)
        let peers = browser.peers
        // Never include actual device names or addresses in test diagnostics.
        let count = peers.count
        let onlineCount = peers.filter(\.online).count
        print("Tailscale returned \(count) other devices, \(onlineCount) online.")
        let devices = status?["Peer"] as? [String: [String: Any]] ?? [:]
        let expected = devices.values.filter {
            $0["ShareeNode"] as? Bool != true && $0["InNetworkMap"] as? Bool != false &&
                ($0["TailscaleIPs"] as? [String] ?? []).contains(where: TailscaleClient.validAddress)
        }.count
        #expect(count == expected)
        let valid = peers.allSatisfy { TailscaleClient.validAddress($0.ip) && ($0.smbURL != nil) == $0.online }
        #expect(valid)
    }
}
