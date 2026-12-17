import AppKit
import FileExplorerCore
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import FileExplorerChrome

// Both fixtures use the same AppKit window registry, ExplorerTabDrag.shared
// and shell presentation policy. Keep them in one serialized process.
extension ExplorerTitleGestureTests {
    private final class TestPanel: NSPanel {
        override var isKeyWindow: Bool { true }
        var requestedFocus = false
        override func makeKeyAndOrderFront(_ sender: Any?) { requestedFocus = true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private struct Browser: View {
        let workspace: ExplorerWorkspace
        var body: some View {
            VStack(spacing: 0) {
                TabBarView(store: workspace.focused)
                ExplorerPaneArea(onDetach: nil) { _ in
                    ScrollView {
                        Color.gray.frame(height: 1200)
                            .onDrop(of: [UTType.fileURL], isTargeted: nil) { _ in false }
                    }
                }
            }
            .environment(workspace)
            .environment(ExplorerTabDrag.shared)
        }
    }

    @MainActor
    private final class Fixture {
        let workspace = ExplorerWorkspace(store: ExplorerStore.makeSnapshotPreviewStore())
        let window: TestPanel
        let host: NSHostingView<Browser>

        init(origin: CGPoint? = nil) {
            _ = NSApplication.shared
            host = NSHostingView(rootView: Browser(workspace: workspace))
            host.sizingOptions = []
            window = TestPanel(
                contentRect: NSRect(origin: origin ?? CGPoint(x: -20000, y: -20000),
                                    size: CGSize(width: 1240, height: 860)),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            if origin == nil { window.alphaValue = 0 }
            else { window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 2) }
            window.contentView = host
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
        }

        func layout() async throws {
            host.layoutSubtreeIfNeeded()
            window.display()
            try await Task.sleep(for: .milliseconds(30))
        }

        func send(_ type: NSEvent.EventType, at point: CGPoint) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            window.sendEvent(event)
        }

        func click(_ point: CGPoint) async throws {
            try send(.leftMouseDown, at: point)
            try send(.leftMouseUp, at: point)
            try await layout()
        }

        func drag(from start: CGPoint, to point: CGPoint) async throws {
            try send(.leftMouseDown, at: start)
            try send(.leftMouseDragged, at: CGPoint(x: start.x + 10, y: start.y + 5))
            try send(.leftMouseDragged, at: point)
            try await layout()
        }

        func release(at point: CGPoint) async throws {
            try send(.leftMouseUp, at: point)
            try await layout()
            #expect(ExplorerTabDrag.shared.preview == nil)
            #expect(ExplorerTabDrag.shared.tabID == nil)
        }

        func sample(at point: CGPoint) throws -> NSColor {
            let rect = CGRect(x: point.x, y: point.y, width: 4, height: 4)
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: image)
            return try #require(image.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
        }
    }

    @Test("Dragging a rendered tab over a file drop target paints the chosen half and splits on release",
          arguments: [ExplorerDockEdge.left, .right, .top, .bottom])
    func tabGesture(_ edge: ExplorerDockEdge) async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let workspace = fixture.workspace
        workspace.focused.newTab(at: .thisPC)
        try await fixture.layout()
        let point: CGPoint
        switch edge {
        case .left: point = CGPoint(x: 30, y: 450)
        case .right: point = CGPoint(x: 1210, y: 450)
        case .top: point = CGPoint(x: 620, y: 58)
        case .bottom: point = CGPoint(x: 620, y: 842)
        case .center: return
        }
        let before = try fixture.sample(at: point)
        let id = workspace.focused.activeTabID
        try await fixture.drag(from: CGPoint(x: 320, y: 24), to: point)
        #expect(ExplorerTabDrag.shared.tabID == id)
        #expect(ExplorerTabDrag.shared.preview?.kind == .split(edge))
        #expect(!workspace.isSplit)
        let during = try fixture.sample(at: point)
        #expect(during.blueComponent > before.blueComponent)
        try await fixture.release(at: point)
        try #require(workspace.isSplit)
        let index = edge == .left || edge == .top ? 0 : 1
        #expect(workspace.stores[index].activeTabID == id)
    }

    @Test("Click, reorder, close and add remain independent of splitting")
    func stripControls() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let store = fixture.workspace.focused
        let home = store.activeTabID
        store.newTab(at: .thisPC)
        let other = store.activeTabID
        try await fixture.layout()
        try await fixture.click(CGPoint(x: 100, y: 24))
        #expect(store.activeTabID == home)
        let end = CGPoint(x: 420, y: 24)
        try await fixture.drag(from: CGPoint(x: 100, y: 24), to: end)
        #expect(ExplorerTabDrag.shared.preview?.kind == .insert(anchor: other, after: true))
        try await fixture.release(at: end)
        #expect(store.tabs.map(\.id) == [other, home])
        try await fixture.click(CGPoint(x: 467, y: 24))
        #expect(store.tabs.map(\.id) == [other])
        try await fixture.click(CGPoint(x: 270, y: 24))
        #expect(store.tabs.count == 2)
        #expect(!fixture.workspace.isSplit)
    }

    @Test("The sole tab gives a hint on its own pane and splits normally once a second tab exists")
    func soleTabHint() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let workspace = fixture.workspace
        let store = workspace.focused
        let original = store.activeTab
        let tab = CGPoint(x: 100, y: 24)
        let edge = CGPoint(x: 620, y: 842)
        try await fixture.layout()
        try await fixture.drag(from: tab, to: edge)
        #expect(ExplorerTabDrag.shared.preview?.kind == .needsAnotherTab)
        try await fixture.release(at: edge)
        #expect(!workspace.isSplit)
        #expect(store.tabs == [original])

        try await fixture.click(CGPoint(x: 270, y: 24))
        try #require(store.tabs.count == 2)
        try await fixture.drag(from: tab, to: edge)
        #expect(ExplorerTabDrag.shared.preview?.kind == .split(.bottom))
        try await fixture.release(at: edge)
        #expect(workspace.isSplit)
        #expect(workspace.focused.activeTabID == original.id)
    }

    @Test("Repeated drags split a child vertically and horizontally, then join an existing group")
    func nestedGestures() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let workspace = fixture.workspace
        let left = workspace.focused
        left.newTab(at: .thisPC)
        try await fixture.layout()
        let right = CGPoint(x: 1210, y: 450)
        try await fixture.drag(from: CGPoint(x: 320, y: 24), to: right)
        try await fixture.release(at: right)
        try #require(workspace.stores.count == 2)
        let lower = workspace.focused
        let add = CGPoint(x: 893, y: 64)
        let second = CGPoint(x: 945, y: 64)
        try await fixture.click(add)
        try #require(lower.tabs.count == 2)
        let top = CGPoint(x: 945, y: 92)
        try await fixture.drag(from: second, to: top)
        #expect(ExplorerTabDrag.shared.preview?.kind == .split(.top))
        #expect(ExplorerTabDrag.shared.preview?.store === lower)
        try await fixture.release(at: top)
        try #require(workspace.stores.count == 3)
        let upper = workspace.focused
        try await fixture.click(add)
        try #require(upper.tabs.count == 2)
        let innerLeft = CGPoint(x: 637, y: 260)
        try await fixture.drag(from: second, to: innerLeft)
        #expect(ExplorerTabDrag.shared.preview?.kind == .split(.left))
        #expect(ExplorerTabDrag.shared.preview?.store === upper)
        try await fixture.release(at: innerLeft)
        try #require(workspace.stores.count == 4)
        let newID = workspace.focused.activeTabID
        #expect(workspace.stores.map(\.paneID) == [left.paneID, workspace.focused.paneID, upper.paneID, lower.paneID])
        let center = CGPoint(x: 308, y: 470)
        try await fixture.drag(from: CGPoint(x: 689, y: 64), to: center)
        #expect(ExplorerTabDrag.shared.preview?.kind == .join)
        try await fixture.release(at: center)
        #expect(workspace.stores.map(\.paneID) == [left.paneID, upper.paneID, lower.paneID])
        #expect(workspace.focused === left)
        #expect(left.activeTabID == newID)
    }

    @Test("A tab can cross windows and retire the empty source after release")
    func crossWindow() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first?.frame)
        let source = Fixture(origin: CGPoint(x: screen.midX - 1410, y: screen.midY - 430))
        let target = Fixture(origin: CGPoint(x: screen.midX - 1180, y: screen.midY - 430))
        defer { source.close(); target.close() }
        target.window.order(.below, relativeTo: source.window.windowNumber)
        try await target.layout()
        try await source.layout()
        let point = CGPoint(x: 1440, y: 450)
        let id = source.workspace.focused.activeTabID
        try await source.drag(from: CGPoint(x: 100, y: 24), to: point)
        #expect(ExplorerTabDrag.shared.preview?.kind == .split(.right))
        #expect(ExplorerTabDrag.shared.preview?.store === target.workspace.focused)
        try await source.release(at: point)
        #expect(source.workspace.isEmpty && !source.window.isVisible)
        #expect(target.workspace.isSplit && target.window.requestedFocus)
        #expect(target.workspace.focused.activeTabID == id)
    }

    @Test("Dragging the rendered title bar previews and docks a complete split window")
    func titleGesture() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first?.frame)
        let pointer = CGPoint(x: screen.midX, y: screen.midY)
        let source = Fixture(origin: CGPoint(x: screen.midX - 620, y: screen.midY - 430))
        let target = Fixture(origin: CGPoint(x: screen.midX - 620, y: screen.midY - 792))
        defer { source.close(); target.close() }
        target.window.order(.below, relativeTo: source.window.windowNumber)
        let first = source.workspace.focused
        first.newTab(at: .thisPC)
        try #require(source.workspace.moveTab(first.activeTabID, to: first, edge: .right))
        let incoming = source.workspace.layout
        let existing = target.workspace.layout
        try await source.layout()
        try await target.layout()
        func findTitle(_ view: NSView) -> WindowDragNSView? {
            if let title = view as? WindowDragNSView { return title }
            for child in view.subviews {
                if let title = findTitle(child) { return title }
            }
            return nil
        }
        let title = try #require(findTitle(source.host))
        // Use the screen-space sample that live window dragging needs without
        // moving the user's pointer or sending events outside the test process.
        title.pointerLocation = { pointer }
        try source.send(.leftMouseDown, at: CGPoint(x: 620, y: 20))
        try source.send(.leftMouseDragged, at: CGPoint(x: 620, y: 430))
        try await source.layout()
        #expect(title.dockPreview?.isVisible == true)
        #expect(!target.workspace.isSplit)
        try source.send(.leftMouseUp, at: CGPoint(x: 620, y: 20))
        try await target.layout()
        #expect(title.dockPreview == nil)
        #expect(source.workspace.isEmpty && !source.window.isVisible)
        guard case .split(_, false, incoming, existing) = target.workspace.layout else {
            Issue.record("The entire split window should be docked above the original pane.")
            return
        }
    }
}
