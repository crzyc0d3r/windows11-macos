import AppKit
import FileExplorerCore
import FileExplorerViews
import SwiftUI
import Testing

extension ExplorerGestureTests {
    @Test("One click selects, blank space clears, and a double-click opens the card")
    func cardSelection() async throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.navigate(to: .thisPC)
        let folder = try #require(store.thisPCItems.first)
        let host = NSHostingView(rootView: ThisPCView(store: store))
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

        func click(at point: CGPoint, count: Int = 1) async throws {
            host.layoutSubtreeIfNeeded()
            window.display()
            let location = host.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count, pressure: 1
                ))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(30))
        }

        let firstCard = CGPoint(x: 110, y: 82)
        try await click(at: firstCard)
        #expect(store.activeTab.location == .thisPC)
        #expect(store.activeTab.selectedURLs == [folder.id])

        try await click(at: CGPoint(x: 10, y: firstCard.y)) // Empty left margin
        #expect(store.activeTab.selectedURLs.isEmpty)

        try await click(at: firstCard)
        try await click(at: firstCard, count: 2)
        #expect(store.activeTab.location == folder.location)
    }
}
