import AppKit
import FileExplorerApp
@testable import FileExplorerChrome
import FileExplorerCore
import SwiftUI
import Testing

/// Keep the actual Explorer executable separate from tests that exercise
/// AppKit's process-wide activation and Dock presentation policies.
@MainActor
@Suite("Explorer title gestures", .serialized)
struct ExplorerTitleGestureTests {
    private final class TitledWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        var attemptedWindowDrag = false
        override func performDrag(with event: NSEvent) { attemptedWindowDrag = true }
    }

    enum Grip: CaseIterable {
        case firstLabel, upperMargin, leftShoulder, rightShoulder, maximized, split
        var point: CGPoint {
            switch self {
            case .firstLabel, .maximized: CGPoint(x: 61, y: 23)
            case .upperMargin: CGPoint(x: 61, y: 6)
            case .leftShoulder: CGPoint(x: 5, y: 38)
            case .rightShoulder: CGPoint(x: 491, y: 38)
            case .split: CGPoint(x: 301, y: 159)
            }
        }
    }

    @Test("Explorer tabs and their shoulders keep the titled window stationary", arguments: Grip.allCases)
    func titledFirstTab(_ grip: Grip) async throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let workspace = ExplorerWorkspace(store: store)
        store.newTab(at: .thisPC, activate: grip == .rightShoulder)
        if grip == .split {
            try #require(workspace.moveTab(store.tabs[1].id, to: store, edge: .right))
            store.newTab(at: .network, activate: false)
        }
        let id = store.activeTabID
        let host = NSHostingView(rootView: MainExplorerWindowView(store: store))
        host.sizingOptions = []
        var origin = CGPoint(x: -20000, y: -20000)
        if grip == .maximized {
            let screen = try #require(NSScreen.screens.first)
            origin = CGPoint(x: screen.frame.midX - 620, y: screen.frame.midY - 430)
        }
        let window = TitledWindow(
            contentRect: NSRect(origin: origin, size: CGSize(width: 1240, height: 860)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 2)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        window.display()
        try await Task.sleep(for: .milliseconds(60))
        func send(_ type: NSEvent.EventType, at point: CGPoint) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            window.sendEvent(event)
        }
        if grip == .maximized {
            let button = CGPoint(x: host.bounds.width - 69, y: 15)
            let before = window.frame
            try send(.leftMouseDown, at: button)
            try send(.leftMouseUp, at: button)
            try await Task.sleep(for: .milliseconds(60))
            try #require(window.frame != before)
        }
        let initial = window.frame
        let edge = CGPoint(x: host.bounds.width - 30, y: host.bounds.midY + 60)
        try send(.leftMouseDown, at: grip.point)
        #expect(!window.isMovable)
        try send(.leftMouseDragged, at: CGPoint(x: 120, y: 180))
        try send(.leftMouseDragged, at: edge)
        #expect(ExplorerTabDrag.shared.tabID == id)
        #expect(ExplorerTabDrag.shared.preview?.kind == .split(.right))
        try send(.leftMouseUp, at: edge)
        #expect(!window.attemptedWindowDrag)
        #expect(window.isMovable)
        #expect(window.frame == initial)
        #expect(workspace.stores.count == (grip == .split ? 3 : 2))
        #expect(workspace.focused.activeTabID == id)
    }
}
