import Foundation
import Testing
@testable import FileExplorerCore

@MainActor
@Suite("Network and container navigation")
struct RemoteNavigationTests {
    @Test("Tailscale filters in place and never uses local items for device actions")
    func devices() throws {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.commitPathEdit(" TAILSCALE ")
        #expect(store.activeTab.location == .tailscale)
        #expect(store.activeTab.location.pathString == "Tailscale")
        #expect(store.upDestination == .home)
        #expect(store.activeTab.location.urlIfFolder == nil)
        let peer = try #require(store.tailscale.peers.first)
        store.revealPeer(peer)
        #expect(store.selectedPeer == peer)
        store.selectAll()
        #expect(store.selectedItems.isEmpty)
        #expect(store.selectableURLs.isEmpty)
        #expect(!store.canModifySelection)
        store.performSearch(query: peer.ip)
        #expect(store.activeTab.location == .tailscale)
        #expect(store.visiblePeers == [peer])
        store.performSearch(query: "unmatched")
        #expect(store.visiblePeers.isEmpty)
        #expect(store.selectedPeer == nil)
        store.revealPeer(peer)
        #expect(store.selectedPeer == peer)
        #expect(store.activeSearchText.isEmpty)
        store.goBack()
        #expect(store.activeTab.location == .home)
        #expect(store.selectedPeer == nil)
        store.goForward()
        #expect(store.activeTab.location == .tailscale)
        #expect(store.selectedPeer == nil)
    }

    @Test("An explicit share connection opens the selected volumes, with Back returning to Tailscale")
    func shares() async throws {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let peer = try #require(store.tailscale.peers.first { $0.online })
        store.revealPeer(peer)
        let folders = ["Photos", "Music"].map { URL(fileURLWithPath: "/Volumes/" + $0, isDirectory: true) }
        await store.connectToPeer(peer) { url in
            #expect(url == peer.smbURL)
            return folders
        }
        #expect(store.connectingPeerID == nil)
        #expect(store.tabs.map(\.location) == folders.map(ExplorerLocation.folder))
        #expect(store.activeTab.location == .folder(folders[0]))
        store.goBack()
        #expect(store.activeTab.location == .tailscale)
    }

    @Test("Offline, stale and cancelled connections leave the current folder alone")
    func unavailable() async throws {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let offline = try #require(store.tailscale.peers.first { !$0.online })
        let online = try #require(store.tailscale.peers.first { $0.online })
        let stale = TailscalePeer(id: online.id, name: online.name, os: online.os, online: true,
                                  addresses: ["100.87.1.99"], dnsName: nil)
        for peer in [offline, stale] {
            await store.connectToPeer(peer) { _ in
                Issue.record("An unavailable machine must never reach the share picker")
                return []
            }
        }
        await store.connectToPeer(online) { _ in throw CancellationError() }
        #expect(store.lastErrorMessage == nil)
        #expect(store.connectingPeerID == nil)
        #expect(store.activeTab.location == .home)
        await store.connectToPeer(online) { _ in throw CocoaError(.fileReadNoPermission) }
        #expect(store.lastErrorMessage?.contains(online.name) == true)
        #expect(!store.hasPendingOperations)
        #expect(store.activeTab.location == .home)
    }

    @Test("A local paste requests a Docker import without deleting or moving a cut source")
    func dockerPaste() throws {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.showDockerPreview()
        let url = URL(fileURLWithPath: "/tmp/Example.txt")
        store.cutItems(urls: [url])
        store.pasteIntoCurrentFolder()
        #expect(store.pendingDockerPaste == [url])
        #expect(store.clipboardPayload?.operation == .cut)
        #expect(store.selectedItems.isEmpty)
        #expect(!store.canModifySelection)
        #expect(store.selectedDockerEntry != nil)
        store.newTab(at: .tailscale)
        #expect(store.pendingDockerPaste.isEmpty)
        #expect(store.selectedDockerEntry == nil)
        #expect(store.docker.selectedEntry == nil)
        #expect(!store.canRequestDocker(.delete))
    }
}
