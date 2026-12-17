import AppKit
import FileExplorerCore
@testable import FileExplorerInspector
@testable import FileExplorerViews
import SwiftUI
import Testing

extension ExplorerGestureTests {
    @Test("Missing Recent files do not receive sample previews or PDF metadata")
    func missingRecentPreview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExplorerStore(persistenceDirectory: root, pasteboard: .withUniqueName())
        let item = RecentFileEntry(url: root.appendingPathComponent("Missing.pdf"), kind: .pdf).homeItem
        let info = await InspectorMetadataLoader.load(for: item, store: store)
        #expect(info.pdfAuthor == nil)
        #expect(info.pdfTitle == nil)
        #expect(info.metadata.item.isHomeReference)
        let payload = await PreviewContentLoader.load(for: item, store: store)
        guard case .fallback = payload.content else {
            Issue.record("A missing file should show the unavailable preview")
            return
        }
    }

    @Test("One held drag grows across Quick access, Favorites and Recent, then shrinks and reverses")
    func dragAcrossSections() async throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.currentItems = []
        let first = try #require(store.pinnedFolders.first)
        let last = try #require(store.recentFiles.last)
        let favorite = try #require(store.favoriteFiles.first)
        let pin = HomeCell(section: .quickAccess, url: first.url)
        let card = HomeCell(section: .favorites, url: favorite.url)
        let row = HomeCell(section: .recent, url: favorite.url)
        let bottom = HomeCell(section: .recent, url: last.url)

        // Use actual rendered geometry so the drag works at any row density.
        var frames: [HomeCell: CGRect] = [:]
        let view = ContentAreaView(store: store)
            .onPreferenceChange(CanvasItemFrames<HomeCell>.self) { frames = $0 }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = TestPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: 900, height: 660),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func render() async throws {
            host.layoutSubtreeIfNeeded()
            window.display()
            try await Task.sleep(for: .milliseconds(35))
        }

        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, count: Int = 1) async throws {
            let point = host.convert(CGPoint(x: x, y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1
            ))
            window.sendEvent(event)
            try await render()
        }

        try await render()
        try await render()
        let top = try #require(frames[pin])
        let end = try #require(frames[bottom])
        let star = try #require(frames[card])
        let repeated = try #require(frames[row])
        #expect(star.maxY < repeated.minY)
        #expect(top.maxY < star.minY)
        #expect(end.maxY < host.bounds.height)

        try await send(.leftMouseDown, 10, top.minY - 3)
        try await send(.leftMouseDragged, top.midX, top.midY)
        #expect(store.activeTab.selectedURLs == [first.url])
        try await send(.leftMouseDragged, end.maxX, end.midY)
        #expect(store.activeTab.selectedURLs == Set(store.selectableURLs))
        try await send(.leftMouseDragged, top.midX, top.midY)
        #expect(store.activeTab.selectedURLs == [first.url])
        try await send(.leftMouseDragged, 15, end.maxY)
        #expect(store.activeTab.selectedURLs.isEmpty)
        try await send(.leftMouseDragged, end.maxX, end.midY)
        try await send(.leftMouseUp, end.maxX, end.midY)
        #expect(store.activeTab.selectedURLs == Set(store.selectableURLs))

        // The second drag starts beside a row and moves up to the cards.
        try await send(.leftMouseDown, 10, end.maxY + 3)
        try await send(.leftMouseDragged, end.midX, end.midY)
        #expect(store.activeTab.selectedURLs == [last.url])
        try await send(.leftMouseDragged, end.maxX, top.midY)
        #expect(store.activeTab.selectedURLs == Set(store.selectableURLs))
        try await send(.leftMouseUp, end.maxX, top.midY)

        // Either occurrence of a favorite must be selectable by itself.
        for rect in [star, repeated] {
            try await send(.leftMouseDown, 10, rect.minY + 1)
            try await send(.leftMouseDragged, rect.midX, rect.midY)
            try await send(.leftMouseUp, rect.midX, rect.midY)
            #expect(store.activeTab.selectedURLs == [favorite.url])
        }

        try await send(.leftMouseDown, top.midX, top.midY)
        try await send(.leftMouseUp, top.midX, top.midY)
        #expect(store.activeTab.selectedURLs == [first.url])
        try await send(.leftMouseDown, 10, top.midY)
        try await send(.leftMouseUp, 10, top.midY)
        #expect(store.activeTab.selectedURLs.isEmpty)

        store.setHomeFilter(.images)
        try await render()
        #expect(frames[pin] != nil)
        #expect(frames[card] == nil)
        #expect(frames[row] == nil)
        #expect(frames.keys.filter { $0.section == .recent }.count == 1)

        try await send(.leftMouseDown, top.midX, top.midY)
        try await send(.leftMouseUp, top.midX, top.midY)
        try await send(.leftMouseDown, top.midX, top.midY, count: 2)
        try await send(.leftMouseUp, top.midX, top.midY, count: 2)
        #expect(store.activeTab.location == .folder(first.url))
    }
}
