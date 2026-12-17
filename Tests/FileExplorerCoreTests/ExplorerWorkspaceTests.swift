import AppKit
import Foundation
import Testing
@testable import FileExplorerCore

@MainActor
@Suite("Explorer tab docking")
struct ExplorerWorkspaceTests {
    @Test("Every edge moves a tab into an independent group", arguments: [ExplorerDockEdge.left, .right, .top, .bottom])
    func dock(_ edge: ExplorerDockEdge) throws {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let workspace = ExplorerWorkspace(store: first)
        let original = first.activeTab
        first.newTab(at: .thisPC)
        first.navigate(to: .network)
        first.activeTab.scrollOffset = 54
        first.activeTab.searchQuery = "test"
        let selectedURL = try #require(first.currentItems.first?.url)
        first.selectItem(url: selectedURL)
        let moved = first.activeTab
        #expect(workspace.moveTab(moved.id, to: first, edge: edge))
        let second = workspace.focused
        guard case .split(_, let horizontal, let a, let b) = workspace.layout else {
            Issue.record("Expected a split")
            return
        }
        #expect(horizontal == (edge == .left || edge == .right))
        let before = edge == .left || edge == .top
        #expect(a == .group(before ? second.paneID : first.paneID))
        #expect(b == .group(before ? first.paneID : second.paneID))
        #expect(first.activeTab == original)
        #expect(second.tabs == [moved])
        #expect(second.activeSearchText == "test")
        #expect(workspace.store(for: second.paneID) === second)
        second.goBack()
        #expect(first.activeTab == original)
        #expect(second.activeTab.location == .thisPC)
        first.cutItems(urls: [selectedURL])
        #expect(second.clipboardPayload?.operation == .cut)
        second.toggleNavigationPane()
        #expect(first.settings.showNavigationPane == second.settings.showNavigationPane)
        #expect(workspace.moveTab(moved.id, to: first, edge: .center, index: 0))
        #expect(workspace.layout == .group(first.paneID))
        #expect(first.tabs.map(\.id) == [moved.id, original.id])
        #expect(first.activeTabID == moved.id)
        #expect(workspace.store(for: second.paneID) == nil)
    }

    @Test("Nested docking, whole-pane moves, merge and close keep every live pane nonempty")
    func nested() {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let workspace = ExplorerWorkspace(store: first)
        let a = first.activeTabID
        first.newTab(at: .gallery)
        let b = first.activeTabID
        first.newTab(at: .thisPC)
        let c = first.activeTabID
        workspace.moveTab(b, to: first, edge: .right)
        let second = workspace.focused
        workspace.moveTab(c, to: second, edge: .bottom)
        let third = workspace.focused
        #expect(workspace.session.tabs.map(\.id) == [a, b, c])
        #expect(workspace.moveTab(a, to: third, edge: .bottom))
        #expect(workspace.focused === first)
        #expect(workspace.session.tabs.map(\.id) == [b, c, a])
        #expect(workspace.closeTab(c))
        #expect(workspace.store(for: third.paneID) == nil)
        #expect(workspace.focused === first)
        workspace.focus(second)
        workspace.mergeAll()
        #expect(!workspace.isSplit)
        #expect(workspace.focused.tabs.map(\.id) == [b, a])
        #expect(workspace.focused.activeTabID == b)
        #expect(workspace.closeTab(b))
        #expect(workspace.focused.activeTabID == a)
        #expect(!workspace.closeTab(a))
    }

    @Test("Closing a focused pane selects a surviving neighbor")
    func closePane() {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let workspace = ExplorerWorkspace(store: first)
        first.newTab(at: .gallery)
        let id = first.activeTabID
        workspace.moveTab(id, to: first, edge: .left)
        #expect(workspace.closeTab(id))
        #expect(workspace.focused === first)
        #expect(workspace.layout == .group(first.paneID))
        #expect(!workspace.containsTab(id))
    }

    @Test("Reorder uses pre-drop indices and invalid drops never remove a tab")
    func reorder() {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let workspace = ExplorerWorkspace(store: first)
        let a = first.activeTabID
        #expect(!workspace.moveTab(a, to: first, edge: .left))
        first.newTab(at: .gallery)
        let b = first.activeTabID
        first.newTab()
        let c = first.activeTabID
        #expect(workspace.moveTab(a, to: first, edge: .center, index: 2))
        #expect(first.tabs.map(\.id) == [b, a, c])
        let before = workspace.session
        #expect(!workspace.moveTab(a, to: first, edge: .center, index: 4))
        #expect(!workspace.moveTab(UUID(), to: first, edge: .bottom))
        #expect(!workspace.moveTab(a, to: .makeSnapshotPreviewStore(), edge: .right))
        #expect(workspace.session == before)
    }

    @Test("A pane with a file transfer or conflict cannot disappear")
    func pendingTransfer() {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let workspace = ExplorerWorkspace(store: first)
        first.newTab()
        let id = first.activeTabID
        workspace.moveTab(id, to: first, edge: .right)
        let second = workspace.focused
        second.activeOperations = [FileOperationProgress(title: "Copy", currentItem: "Test")]
        #expect(workspace.hasPendingOperations)
        #expect(!workspace.canMergeAll)
        #expect(!workspace.moveTab(id, to: first, edge: .center))
        #expect(workspace.closeTab(id))
        #expect(workspace.isSplit)
        second.activeOperations = []
        second.pendingConflict = ConflictRequest(
            sourceURL: URL(fileURLWithPath: "/source"),
            destinationURL: URL(fileURLWithPath: "/target"), isDirectory: false
        )
        workspace.mergeAll()
        #expect(workspace.store(for: second.paneID) === second)
        second.pendingConflict = nil
        #expect(workspace.canMergeAll)
    }

    @Test("Each pane saves the whole window with the correct focused tab")
    func persistedSession() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pasteboard = NSPasteboard.withUniqueName()
        let first = ExplorerStore(persistenceDirectory: dir, pasteboard: pasteboard)
        first.updateSettings { $0.launchTarget = .lastSession }
        let workspace = ExplorerWorkspace(store: first)
        first.newTab(at: .thisPC)
        workspace.moveTab(first.activeTabID, to: first, edge: .left)
        let second = workspace.focused
        second.newTab(at: .network)
        first.navigate(to: .gallery)
        let saved = try #require(PersistenceService(baseDirectory: dir).loadSession())
        #expect(saved.tabs.map(\.location) == [.thisPC, .network, .gallery])
        #expect(saved.activeTabID == second.activeTabID)
        workspace.focus(first)
        let reopened = ExplorerStore(persistenceDirectory: dir, pasteboard: pasteboard)
        #expect(reopened.tabs == saved.tabs)
        #expect(reopened.activeTabID == first.activeTabID)
    }

    @Test("Docked folders use independent listings and the same file clipboard")
    func liveFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a", isDirectory: true)
        let b = root.appendingPathComponent("b", isDirectory: true)
        for folder in [a, b] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent(folder.lastPathComponent + ".txt"))
        }
        let first = ExplorerStore(persistenceDirectory: root, pasteboard: .withUniqueName())
        let workspace = ExplorerWorkspace(store: first)
        first.navigate(to: .folder(a))
        first.newTab(at: .folder(b))
        let fileB = b.appendingPathComponent("b.txt")
        first.selectItem(url: fileB)
        #expect(workspace.moveTab(first.activeTabID, to: first, edge: .right))
        let second = workspace.focused
        await first.refreshAsync()
        await second.refreshAsync()
        #expect(first.currentItems.map(\.name) == ["a.txt"])
        #expect(second.selectedItems.map(\.name) == ["b.txt"])
        second.copySelectedItems()
        workspace.focus(first)
        await first.performPaste(into: a)
        #expect(first.currentItems.map(\.name).sorted() == ["a.txt", "b.txt"])
        #expect(second.currentItems.map(\.name) == ["b.txt"])
        #expect(second.canUndo)
        workspace.mergeAll()
        #expect(first.canUndo)
    }

    @Test("A whole window keeps its split tree when docked into a nested pane",
          arguments: [ExplorerDockEdge.left, .right, .top, .bottom])
    func dockWindow(_ edge: ExplorerDockEdge) throws {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let destination = ExplorerWorkspace(store: first)
        first.newTab(at: .network)
        try #require(destination.moveTab(first.activeTabID, to: first, edge: .right))
        let target = destination.focused
        guard case .split(let originalID, _, _, _) = destination.layout else {
            Issue.record("Missing initial split")
            return
        }

        let incoming = ExplorerStore.makeSnapshotPreviewStore()
        let source = ExplorerWorkspace(store: incoming)
        incoming.newTab(at: .gallery)
        try #require(source.moveTab(incoming.activeTabID, to: incoming, edge: .bottom))
        let selected = source.focused
        selected.newTab(at: .thisPC)
        selected.activeTab.scrollOffset = 72
        let before = source.layout
        let tabs = source.session.tabs

        try #require(destination.dockWindow(source, to: target, edge: edge))
        guard case .split(let rootID, true, .group(let kept), .split(_, let horizontal, let a, let b)) = destination.layout else {
            Issue.record("Unexpected destination layout")
            return
        }
        let insertFirst = edge == .left || edge == .top
        #expect(rootID == originalID)
        #expect(kept == first.paneID)
        #expect(horizontal == (edge == .left || edge == .right))
        #expect(a == (insertFirst ? before : .group(target.paneID)))
        #expect(b == (insertFirst ? .group(target.paneID) : before))
        #expect(source.isEmpty)
        #expect(source.stores.isEmpty)
        #expect(destination.focused === selected)
        #expect(destination.stores.count == 4)
        #expect(incoming.tabs + selected.tabs == tabs)
        #expect(destination.stores.allSatisfy { $0.workspace === destination })
        #expect(!destination.dockWindow(source, to: target, edge: edge))
        #expect(!destination.receiveTab(selected.activeTabID, from: source, to: target, edge: .center))
        selected.toggleNavigationPane()
        #expect(first.settings.showNavigationPane == selected.settings.showNavigationPane)
        first.cutItems(urls: [URL(fileURLWithPath: "/sample.txt")])
        #expect(incoming.clipboardPayload?.operation == .cut)
    }

    @Test("Transferring one tab leaves a valid source until its final tab moves")
    func transferAcrossWindows() throws {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let source = ExplorerWorkspace(store: first)
        first.newTab(at: .thisPC)
        try #require(source.moveTab(first.activeTabID, to: first, edge: .bottom))
        let second = source.focused
        second.newTab(at: .network)
        second.navigate(to: .gallery)
        second.activeTab.searchQuery = "sample"
        let moved = second.activeTab
        let target = ExplorerStore.makeSnapshotPreviewStore()
        let destination = ExplorerWorkspace(store: target)
        try #require(destination.receiveTab(moved.id, from: source, to: target, edge: .top))
        #expect(!source.containsTab(moved.id))
        #expect(source.focused === second)
        #expect(second.activeTab.location == .thisPC)
        #expect(destination.focused.tabs == [moved])
        #expect(destination.focused.activeSearchText == "sample")
        #expect(destination.focused.workspace === destination)
        let remaining = second.activeTabID
        try #require(destination.receiveTab(remaining, from: source, to: target, edge: .center, index: 0))
        #expect(target.tabs.first?.id == remaining)
        #expect(target.activeTabID == remaining)
        #expect(source.focused === first)
        #expect(!source.isSplit)
        #expect(!source.isEmpty)
        try #require(destination.receiveTab(first.activeTabID, from: source, to: target, edge: .right))
        #expect(source.isEmpty)
        #expect(destination.focused === first)
        #expect(destination.stores.count == 3)
        #expect(Set(destination.session.tabs.map(\.id)).count == 4)
    }

    @Test("Invalid, stale, busy and duplicate transfers leave both windows intact")
    func rejectWindowDrop() {
        let incoming = ExplorerStore.makeSnapshotPreviewStore()
        let source = ExplorerWorkspace(store: incoming)
        let target = ExplorerStore.makeSnapshotPreviewStore()
        let destination = ExplorerWorkspace(store: target)
        let original = source.session
        let before = destination.session
        let id = incoming.activeTabID
        #expect(!destination.dockWindow(destination, to: target, edge: .left))
        #expect(!destination.dockWindow(source, to: target, edge: .center))
        #expect(!destination.dockWindow(source, to: incoming, edge: .bottom))
        #expect(!destination.receiveTab(id, from: source, to: target, edge: .center, index: 3))
        #expect(!destination.receiveTab(UUID(), from: source, to: target, edge: .left))
        #expect(destination.canDockWindow(source, to: target, edge: .bottom))
        incoming.activeOperations = [FileOperationProgress(title: "Copy", currentItem: "File")]
        #expect(!destination.dockWindow(source, to: target, edge: .bottom))
        #expect(!destination.receiveTab(id, from: source, to: target, edge: .left))
        incoming.activeOperations = []
        target.pendingConflict = ConflictRequest(sourceURL: URL(fileURLWithPath: "/a"),
                                                destinationURL: URL(fileURLWithPath: "/b"), isDirectory: false)
        #expect(!destination.dockWindow(source, to: target, edge: .bottom))
        #expect(!destination.receiveTab(id, from: source, to: target, edge: .top))
        target.pendingConflict = nil
        let duplicate = ExplorerWorkspace(store: ExplorerStore(snapshotMode: true, newWindowTab: target.activeTab))
        #expect(!destination.dockWindow(duplicate, to: target, edge: .left))
        #expect(!destination.receiveTab(target.activeTabID, from: duplicate, to: target, edge: .center))
        #expect(source.session == original)
        #expect(destination.session == before)
    }

    @Test("Repeated drops on the latest pane can continue deep in the same branch")
    func repeatedSplits() throws {
        let first = ExplorerStore.makeSnapshotPreviewStore()
        let destination = ExplorerWorkspace(store: first)
        let edges: [ExplorerDockEdge] = [.left, .top, .right, .bottom]
        var ids = [first.activeTabID]
        for i in 0..<96 {
            let target = destination.focused
            let edge = edges[i % edges.count]
            if i.isMultiple(of: 3) {
                target.newTab(at: .gallery)
                try #require(destination.moveTab(target.activeTabID, to: target, edge: edge))
            } else {
                let incoming = ExplorerStore.makeSnapshotPreviewStore()
                let source = ExplorerWorkspace(store: incoming)
                if i.isMultiple(of: 2) {
                    try #require(destination.dockWindow(source, to: target, edge: edge))
                } else {
                    try #require(destination.receiveTab(incoming.activeTabID, from: source, to: target, edge: edge))
                }
                #expect(source.isEmpty)
            }
            ids.append(destination.focused.activeTabID)
            #expect(destination.stores.count == ids.count)
        }
        #expect(Set(destination.session.tabs.map(\.id)) == Set(ids))
        #expect(destination.stores.allSatisfy { $0.tabs.count == 1 })
        destination.mergeAll()
        #expect(destination.stores.count == 1)
        #expect(destination.focused.activeTabID == ids.last)
        #expect(Set(destination.focused.tabs.map(\.id)) == Set(ids))
    }

    @Test("Transferred panes use the destination session and clipboard")
    func liveTransfer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("destination")
        let sourceDir = root.appendingPathComponent("source")
        let target = ExplorerStore(persistenceDirectory: dir, pasteboard: .withUniqueName())
        let incoming = ExplorerStore(persistenceDirectory: sourceDir, pasteboard: .withUniqueName())
        let destination = ExplorerWorkspace(store: target)
        let source = ExplorerWorkspace(store: incoming)
        try #require(destination.dockWindow(source, to: target, edge: .bottom))
        incoming.newTab(at: .network)
        let session = try #require(PersistenceService(baseDirectory: dir).loadSession())
        #expect(session == destination.session)
        #expect(session.tabs.count == 3)
        #expect(PersistenceService(baseDirectory: sourceDir).loadSession() == nil)
        let file = dir.appendingPathComponent("sample.txt")
        try Data().write(to: file)
        incoming.cutItems(urls: [file])
        target.syncClipboardFromSystem()
        #expect(target.clipboardPayload?.operation == .cut)
        #expect(target.clipboardPayload?.urls == [file.standardizedFileURL])
    }
}
