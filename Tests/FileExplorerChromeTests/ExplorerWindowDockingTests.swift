import AppKit
import FileExplorerCore
import Testing
@testable import FileExplorerChrome

@MainActor
@Suite("Explorer window drop targets", .serialized)
struct ExplorerWindowDockingTests {
    /// WindowServer cannot hit-test a point outside all displays. Keep the
    /// test windows behind the desktop and prevent them from taking focus.
    private final class TestWindow: NSWindow {
        var requestedFocus = false
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func makeKeyAndOrderFront(_ sender: Any?) { requestedFocus = true }

        static func make(at frame: CGRect) -> TestWindow {
            let window = TestWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.hasShadow = false
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            return window
        }
    }

    @MainActor
    private struct Fixture {
        let source = ExplorerWorkspace(store: ExplorerStore.makeSnapshotPreviewStore())
        let destination = ExplorerWorkspace(store: ExplorerStore.makeSnapshotPreviewStore())
        let moving: TestWindow
        let receiving: TestWindow
        let pane = ExplorerDockHost()
        let visible: CGRect

        init() {
            _ = NSApplication.shared
            let screen = NSScreen.screens.first?.frame ?? .zero
            let frame = CGRect(x: screen.midX - 450, y: screen.midY - 300, width: 900, height: 600)
            moving = TestWindow.make(at: frame)
            receiving = TestWindow.make(at: frame)
            let clip = NSView(frame: CGRect(x: 180, y: 60, width: 600, height: 420))
            visible = receiving.convertToScreen(clip.frame)

            let sourceHost = ExplorerDockHost(frame: CGRect(origin: .zero, size: frame.size))
            sourceHost.workspace = source
            sourceHost.store = source.focused
            moving.contentView?.addSubview(sourceHost)

            // A nested listing can extend beyond its scroll viewport. Only
            // the visible portion should be used for hit testing and preview.
            clip.clipsToBounds = true
            receiving.contentView?.addSubview(clip)
            pane.frame = clip.bounds.insetBy(dx: -45, dy: -32)
            pane.workspace = destination
            pane.store = destination.focused
            clip.addSubview(pane)
            moving.orderBack(nil)
            receiving.order(.below, relativeTo: moving.windowNumber)
            moving.displayIfNeeded()
            receiving.displayIfNeeded()
        }

        // AppKit updates isVisible before WindowServer commits the new order.
        func waitForWindowBelow(_ window: NSWindow, at point: CGPoint, location: SourceLocation = #_sourceLocation) async throws {
            func below() -> Int {
                NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: moving.windowNumber)
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while below() != window.windowNumber && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(below() == window.windowNumber, sourceLocation: location)
        }

        func target(at point: CGPoint) -> ExplorerDockHost.Target? {
            ExplorerDockHost.target(at: point, below: moving, source: source)
        }

        func close() {
            moving.contentView = nil
            receiving.contentView = nil
            if moving.isVisible { moving.close() }
            receiving.close()
        }
    }

    @Test("Releasing on the previewed edge transfers the entire source split and focus",
          arguments: [ExplorerDockEdge.left, .right, .top, .bottom])
    func transfer(_ edge: ExplorerDockEdge) async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let source = fixture.source, destination = fixture.destination
        let original = destination.layout
        source.focused.newTab(at: .thisPC)
        try #require(source.moveTab(source.focused.activeTabID, to: source.focused, edge: .bottom))
        let incoming = source.layout, selected = source.focused
        let frame = fixture.visible
        let expected: CGRect
        let point: CGPoint
        switch edge {
        case .left:
            point = CGPoint(x: frame.minX + 10, y: frame.midY)
            expected = frame.divided(atDistance: frame.width / 2, from: .minXEdge).slice
        case .right:
            point = CGPoint(x: frame.maxX - 10, y: frame.midY)
            expected = frame.divided(atDistance: frame.width / 2, from: .maxXEdge).slice
        case .top:
            point = CGPoint(x: frame.midX, y: frame.maxY - 10)
            expected = frame.divided(atDistance: frame.height / 2, from: .maxYEdge).slice
        case .bottom:
            point = CGPoint(x: frame.midX, y: frame.minY + 10)
            expected = frame.divided(atDistance: frame.height / 2, from: .minYEdge).slice
        case .center:
            Issue.record("A whole window cannot be dropped in the center")
            return
        }
        try await fixture.waitForWindowBelow(fixture.receiving, at: point)
        let preview = try #require(fixture.target(at: point))
        #expect(preview.host === fixture.pane)
        #expect(preview.edge == edge)
        #expect(preview.preview == expected)
        #expect(destination.layout == original)
        #expect(!source.isEmpty)

        let release = try #require(fixture.target(at: point))
        try #require(release.host === preview.host && release.edge == preview.edge)
        try #require(release.commit(from: source, window: fixture.moving))
        #expect(source.isEmpty)
        #expect(destination.focused === selected)
        guard case .split(_, let horizontal, let first, let second) = destination.layout else {
            Issue.record("Drop did not create a split")
            return
        }
        let before = edge == .left || edge == .top
        #expect(horizontal == (edge == .left || edge == .right))
        #expect(first == (before ? incoming : original))
        #expect(second == (before ? original : incoming))
        #expect(!release.commit(from: source, window: fixture.moving))
        // finishTransfer must defer closing until AppKit has left its drop callback.
        #expect(fixture.moving.isVisible)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(!fixture.moving.isVisible)
        #expect(fixture.receiving.isVisible)
        #expect(fixture.receiving.requestedFocus)
    }

    @Test("An intervening window blocks release and a detached host invalidates the old preview")
    func cancellation() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let frame = fixture.visible
        let point = CGPoint(x: frame.minX + 8, y: frame.midY)
        try await fixture.waitForWindowBelow(fixture.receiving, at: point)
        let preview = try #require(fixture.target(at: point))
        #expect(fixture.target(at: CGPoint(x: frame.midX, y: frame.midY)) == nil)
        #expect(fixture.target(at: CGPoint(x: frame.minX + 73, y: frame.midY)) == nil)
        #expect(fixture.target(at: CGPoint(x: frame.minX - 1, y: frame.midY)) == nil)

        let blocker = TestWindow.make(at: frame)
        defer { blocker.close() }
        blocker.order(.below, relativeTo: fixture.moving.windowNumber)
        try await fixture.waitForWindowBelow(blocker, at: point)
        #expect(fixture.target(at: point) == nil)
        blocker.orderOut(nil)
        try await fixture.waitForWindowBelow(fixture.receiving, at: point)
        #expect(fixture.target(at: point)?.host === preview.host)

        fixture.pane.removeFromSuperview()
        #expect(ExplorerDockHost.window(for: fixture.destination) == nil)
        #expect(fixture.target(at: point) == nil)
        #expect(!preview.commit(from: fixture.source, window: fixture.moving))
        #expect(!fixture.source.isEmpty && !fixture.destination.isSplit)
        #expect(fixture.moving.isVisible && fixture.receiving.isVisible)
    }
}
