import AppKit
@testable import FileExplorerChrome
import FileExplorerCore
@testable import FileExplorerViews
import SwiftUI
import Testing

extension ExplorerTitleGestureTests {
    @Test("Explorer opens the Tailscale login form without connecting or populating local actions")
    func remoteFileCommand() throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let peer = try #require(store.tailscale.peers.first { $0.online && $0.os == "Windows" })
        store.revealPeer(peer)
        let bar = CommandBarView(store: store)
        let previewItem = try #require(bar.buildMoreNSMenu().item(withTitle: "Remote files…"))
        #expect(!previewItem.isEnabled)
        store.browseFiles(of: peer)
        #expect(store.remotePeer == nil)
        // Keep the fixture browser. Only enable command dispatch, never Connect.
        store.snapshotMode = false
        let menu = bar.buildMoreNSMenu()
        let index = menu.indexOfItem(withTitle: "Remote files…")
        try #require(index >= 0 && menu.items[index].isEnabled)
        menu.performActionForItem(at: index)
        store.snapshotMode = true
        #expect(store.remotePeer == peer)
        #expect(store.selectedItems.isEmpty)
        #expect(store.activeTab.location == .tailscale)
        let login = NSHostingView(rootView: RemoteFilesSheet(peer: peer, browser: store.tailscale))
        #expect(login.fittingSize.width >= 600)
        store.goBack()
        #expect(store.remotePeer == nil)
    }
}
