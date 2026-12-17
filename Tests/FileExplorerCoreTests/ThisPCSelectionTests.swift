import Foundation
import Testing
@testable import FileExplorerCore

@MainActor
@Suite("This PC card selection")
struct ThisPCSelectionTests {
    private func makeStore() -> ExplorerStore {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.settings.singleClickToOpen = false
        store.navigate(to: .thisPC)
        return store
    }

    @Test("Every card selects on one click and opens on Return or double-click")
    func selectAndOpen() {
        let store = makeStore()
        let items = store.thisPCItems
        #expect(items.count == 10)
        #expect(items.last?.location == .network)
        for item in items {
            store.clickThisPCItem(item, clickCount: 1, extending: false, toggling: false)
            #expect(store.activeTab.location == .thisPC)
            #expect(store.activeTab.selectedURLs == [item.id])
            #expect(store.propertiesURL == (item.section == .folders ? item.id : nil))
            #expect(store.selectedThisPCItems.map(\.location) == [item.location])
            #expect(store.openSelectedThisPCItem())
            #expect(store.activeTab.location == item.location)
            #expect(store.activeTab.selectedURLs.isEmpty)
            store.goBack()
            #expect(store.selectedThisPCItems.isEmpty)
            store.clickThisPCItem(item, clickCount: 2, extending: false, toggling: false)
            #expect(store.activeTab.location == item.location)
            store.goBack()
        }
    }

    @Test("Range and toggle selection follow the card order and stay in the current tab")
    func multiSelection() throws {
        let store = makeStore()
        let items = store.thisPCItems
        let drive = try #require(items.first { $0.section == .drives })
        let network = try #require(items.last)
        let original = store.activeTabID
        store.settings.singleClickToOpen = true
        store.clickThisPCItem(drive, clickCount: 1, extending: false, toggling: true)
        store.clickThisPCItem(network, clickCount: 1, extending: true, toggling: false)
        #expect(store.selectedThisPCItems.map(\.id) == items.filter { $0.section != .folders }.map(\.id))
        store.clickThisPCItem(network, clickCount: 1, extending: false, toggling: true)
        #expect(!store.activeTab.selectedURLs.contains(network.id))
        store.newTab(at: .thisPC)
        #expect(store.selectedThisPCItems.isEmpty)
        store.selectTab(id: original)
        #expect(store.activeTab.selectedURLs.contains(drive.id))
        store.deselectAll()
        #expect(store.activeTab.anchorURL == nil)
        #expect(!store.openSelectedThisPCItem())
        store.clickThisPCItem(network, clickCount: 1, extending: false, toggling: false)
        #expect(store.activeTab.location == .network)
    }

    @Test("Selected roots do not become file-operation targets, even with a stale folder listing")
    func protectedRoots() throws {
        let store = makeStore()
        let drive = try #require(store.volumes.first)
        store.currentItems = [FileItem(url: drive.url, kind: .folder, isDirectory: true)]
        store.selectAll()
        #expect(store.selectedThisPCItems.count == store.thisPCItems.count)
        #expect(store.selectedItems.isEmpty)
        #expect(store.primarySelectedItem == nil)
        store.cutSelectedItems()
        store.deleteSelectedItems()
        #expect(store.clipboardPayload == nil)
        #expect(store.currentItems.map(\.url) == [drive.url])
        store.invertSelection()
        #expect(store.selectedThisPCItems.isEmpty)
    }
}
