import Foundation
import Testing
@testable import FileExplorerCore

@MainActor
@Suite("Home selection and file type filtering")
struct HomeSelectionTests {
    @Test("Filter applies to Favorites and Recent, preserving pinned folders and source lists")
    func fileTypeFilter() {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let samples: [(HomeFileTypeFilter, String, FileKind)] = [
            (.word, "Report.DOCX", .document), (.excel, "Report.xlsm", .other),
            (.powerPoint, "Slides.ppt", .presentation), (.images, "Sunset.HEIC", .other),
            (.pdf, "Recipe.pdf", .pdf), (.videos, "Finish.mov", .video)
        ]
        let files = (samples + [(.all, "Memo.rtf", .document), (.all, "Readme.txt", .text)]).map {
            FileItem(url: URL(fileURLWithPath: "/tmp/\($0.1)"), kind: $0.2, isDirectory: false)
        }
        store.favoriteFiles = files
        store.recentFiles = files.map { RecentFileEntry(url: $0.url, kind: $0.kind) }
        let pins = store.pinnedFolders.map(\.url)
        store.selectAll()
        #expect(store.selectedItems.count == pins.count + files.count)
        for (filter, name, _) in samples {
            store.setHomeFilter(filter)
            #expect(store.homeFavorites.map(\.name) == [name])
            #expect(store.homeRecents.map(\.name) == [name])
            #expect(store.selectableURLs == pins + store.homeFavorites.map(\.url))
            #expect(store.activeTab.selectedURLs.isSubset(of: Set(store.selectableURLs)))
            store.selectAll()
            #expect(store.selectedItems.count == pins.count + 1)
        }
        store.setHomeFilter(.all)
        #expect(store.homeFavorites == files)
        #expect(store.homeRecents.map(\.url) == files.map(\.url))
        #expect(store.activeTab.searchFilters == .default)
    }

    @Test("Home filters are independent per tab and reset on leaving Home")
    func filterScope() {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let initial = store.activeTabID
        store.setHomeFilter(.pdf)
        store.newTab()
        #expect(store.homeFilter == .all)
        store.selectTab(id: initial)
        #expect(store.homeFilter == .pdf)
        store.navigate(to: .folder(URL(fileURLWithPath: "/tmp", isDirectory: true)))
        store.setHomeFilter(.videos)
        store.goBack()
        #expect(store.homeFilter == .all)
    }

    @Test("A mixed selection resolves each file once and cannot move or delete Quick access shortcuts")
    func mixedSelection() throws {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let pin = try #require(store.pinnedFolders.last?.url)
        let favorite = try #require(store.favoriteFiles.first)
        let recent = try #require(store.recentFiles.last)
        store.currentItems = [] // Live Home clears the previous directory listing.
        store.selectItem(url: pin)
        store.selectRange(to: recent.url)
        #expect(store.selectedItems.map(\.url) == [pin] + store.homeItems.dropFirst(store.pinnedFolders.count).map(\.url))
        store.setSelection([pin, favorite.url, recent.url])
        #expect(store.selectedItems.map(\.url) == [pin, favorite.url, recent.url])
        #expect(store.primarySelectedItem?.url == pin)
        #expect(!store.canModifySelection)
        #expect(store.primarySelectedItem?.isHomeReference == true)
        #expect(!favorite.isHomeReference)
        let before = store.trashItemCount
        // A stale folder listing must not allow a shortcut to be modified.
        let stale = [try #require(store.primarySelectedItem)]
        store.currentItems = stale
        store.cutSelectedItems()
        store.beginInlineRename(for: pin)
        store.renameItem(at: pin, to: "Renamed")
        store.duplicateSelectedItems()
        store.deleteSelectedItems()
        store.permanentDeleteSelectedItems()
        #expect(store.currentItems == stale)
        #expect(store.trashItemCount == before)
        #expect(store.inlineRenamingURL == nil)
        #expect(store.clipboardPayload == nil)
        #expect(store.activeTab.selectedURLs == [pin, favorite.url, recent.url])
        store.invertSelection()
        #expect(!store.activeTab.selectedURLs.contains(pin))
        store.selectItem(url: recent.url)
        #expect(store.canModifySelection)
        #expect(store.primarySelectedItem?.url == recent.url)
    }
}
