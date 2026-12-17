import AppKit
import FileExplorerCore
import FileExplorerInspector
import SwiftUI
import Testing

/// Send events directly to transparent offscreen panels. AppKit tracks mouse
/// gestures across the process, so a drag can interrupt another test's clicks.
@MainActor
@Suite("Explorer item and menu gestures", .serialized)
struct ExplorerGestureTests {
    final class TestPanel: NSPanel {
        override var isKeyWindow: Bool { true }
    }

    @Test("A second click keeps the flyout open and the selected action updates the folder")
    func chooseCommand() async throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let folder = ExplorerLocation.folder(URL(fileURLWithPath: "/tmp", isDirectory: true))
        store.navigate(to: folder)
        store.showContextMenu(for: .background(folder))
        let menu = Win11ContextMenuOverlay(store: store, anchorPoint: CGPoint(x: 100, y: 100))
        let host = NSHostingView(rootView: menu)
        host.sizingOptions = []
        let window = TestPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: 920, height: 580),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            host.layoutSubtreeIfNeeded()
            window.display()
            let point = host.convert(CGPoint(x: x, y: y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        func choose(parentY: CGFloat, childRow: Int, target: ContextMenuTarget? = nil) async throws {
            store.showContextMenu(for: target ?? .background(folder))
            try await Task.sleep(for: .milliseconds(40))
            try await click(150, parentY)
            try await click(150, parentY)
            // The first row aligns with the parent. Subsequent rows are 30 points apart.
            try await click(430, parentY + CGFloat(childRow) * 30)
            #expect(store.contextMenuTarget == nil)
        }

        try await choose(parentY: 120, childRow: 1) // View > Large icons
        #expect(store.activeTab.viewMode == .largeIcons)
        try await choose(parentY: 150, childRow: 3) // Sort by > Size
        #expect(store.activeTab.sortField == .size)
        try await choose(parentY: 180, childRow: 3) // Group by > Type
        #expect(store.activeTab.groupBy == .type)
        let itemCount = store.currentItems.count
        try await choose(parentY: 288, childRow: 0) // New > Folder (in memory)
        #expect(store.currentItems.count == itemCount + 1)
        #expect(store.inlineRenamingURL != nil)

        // A context menu can target a different set than the current keyboard selection.
        store.inlineRenamingURL = nil
        let items = Array(store.currentItems.prefix(2))
        try #require(items.count == 2)
        for (row, format) in ArchiveFormat.allCases.enumerated() {
            let before = Set(store.currentItems.map(\.url))
            try await choose(parentY: 280, childRow: row, target: .selection(items))
            let added = store.currentItems.filter { !before.contains($0.url) }
            #expect(added.map(\.fileExtension) == [format.rawValue.lowercased()])
        }
        try await choose(parentY: 282, childRow: 3, target: .selection(items))
        #expect(store.compressionRequest?.urls == items.map(\.url))
    }
}
