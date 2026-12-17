import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

/// Tabs are an in-process gesture. Keep tracking the original mouse press
/// across scroll views and file drop targets without starting a pasteboard drag.
@MainActor
@Observable
package final class ExplorerTabDrag {
    package static let shared = ExplorerTabDrag()

    struct Preview: Equatable {
        enum Kind: Equatable {
            case split(ExplorerDockEdge)
            case join
            case guide
            case needsAnotherTab
            case insert(anchor: UUID?, after: Bool)
        }
        let store: ExplorerStore
        let kind: Kind

        static func == (lhs: Preview, rhs: Preview) -> Bool {
            lhs.store === rhs.store && lhs.kind == rhs.kind
        }
    }

    private(set) var tabID: UUID?
    private(set) var preview: Preview?
    private(set) weak var source: ExplorerWorkspace?
    @ObservationIgnored let strips = NSHashTable<ExplorerTabTrackingView>.weakObjects()

    func begin(_ id: UUID, in workspace: ExplorerWorkspace) {
        source = workspace
        tabID = id
        preview = nil
    }

    func finish() {
        preview = nil
        tabID = nil
        source = nil
    }

    func canDrop(in destination: ExplorerWorkspace, on target: ExplorerStore) -> Bool {
        guard let source, let tabID else { return false }
        return destination.canReceiveTab(tabID, from: source, to: target, edge: .center)
    }

    private func target(at point: CGPoint, from window: NSWindow) -> Preview? {
        guard let tabID, window.attachedSheet == nil else { return nil }
        // The clicked window is in front. Outside its frame, find the first
        // window beneath it so a covered Explorer never takes the drop.
        let number = window.frame.contains(point) ? window.windowNumber
            : NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: window.windowNumber)
        guard number > 0 else { return nil }
        for strip in strips.allObjects {
            guard let owner = strip.window, owner.windowNumber == number, owner.isVisible,
                  !owner.isMiniaturized, owner.attachedSheet == nil, !strip.isHiddenOrHasHiddenAncestor,
                  let store = strip.store, let destination = store.workspace else { continue }
            let local = strip.convert(owner.convertPoint(fromScreen: point), from: nil)
            guard strip.bounds.contains(local), strip.visibleRect.contains(local) else { continue }
            guard canDrop(in: destination, on: store) else { return nil }
            let after = strip.tabID != nil && local.x >= strip.bounds.midX
            return Preview(store: store, kind: .insert(anchor: strip.tabID, after: after))
        }
        guard let host = ExplorerDockHost.pane(at: point, in: number),
              let store = host.store, let destination = host.workspace else { return nil }
        if source === destination, store.tabs.count == 1, store.activeTabID == tabID {
            return Preview(store: store, kind: .needsAnotherTab)
        }
        guard canDrop(in: destination, on: store) else { return nil }
        let frame = host.screenFrame
        let local = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        guard let edge = DockTarget.edge(at: local, in: frame.size) else { return nil }
        if edge == .center {
            return Preview(store: store, kind: store.tabs.contains { $0.id == tabID } ? .guide : .join)
        }
        return Preview(store: store, kind: .split(edge))
    }

    func update(at point: CGPoint, from window: NSWindow) {
        let next = target(at: point, from: window)
        if next != preview { preview = next }
    }

    func release(at point: CGPoint, from window: NSWindow) {
        defer { finish() }
        guard let preview, preview == target(at: point, from: window),
              let destination = preview.store.workspace else { return }
        let store = preview.store
        switch preview.kind {
        case .split(let edge):
            drop(in: destination, on: store, edge: edge)
        case .join:
            drop(in: destination, on: store, edge: .center)
        case .insert(let anchor, let after):
            var index = store.tabs.count
            if let anchor {
                guard let position = store.tabs.firstIndex(where: { $0.id == anchor }) else { return }
                index = position + (after ? 1 : 0)
            }
            drop(in: destination, on: store, edge: .center, index: index)
        case .guide, .needsAnotherTab: break
        }
    }

    @discardableResult
    func drop(in destination: ExplorerWorkspace, on target: ExplorerStore,
              edge: ExplorerDockEdge, index: Int? = nil) -> Bool {
        defer { finish() }
        guard let source, let tabID else { return false }
        let sourceWindow = ExplorerDockHost.window(for: source)
        let targetWindow = ExplorerDockHost.window(for: destination)
        guard sourceWindow?.attachedSheet == nil, targetWindow?.attachedSheet == nil,
              destination.receiveTab(tabID, from: source, to: target, edge: edge, index: index) else { return false }
        if source !== destination {
            ExplorerDockHost.finishTransfer(from: source.isEmpty ? sourceWindow : nil, to: targetWindow)
        }
        return true
    }
}

struct ExplorerTabTarget: View {
    @Environment(ExplorerTabDrag.self) private var drag
    @Environment(\.fluentTheme) private var theme
    let store: ExplorerStore
    var tabID: UUID?
    var closeInset: CGFloat = 0

    var body: some View {
        TrackingView(drag: drag, store: store, tabID: tabID, closeInset: closeInset)
            .overlay {
                if let preview = drag.preview, preview.store === store,
                   case .insert(let anchor, let after) = preview.kind, anchor == tabID {
                    Capsule().fill(theme.palette.accentBlue).frame(width: 3, height: 26)
                        .frame(maxWidth: .infinity, alignment: after ? .trailing : .leading)
                        .allowsHitTesting(false)
                }
            }
    }

    private struct TrackingView: NSViewRepresentable {
        let drag: ExplorerTabDrag
        let store: ExplorerStore
        let tabID: UUID?
        let closeInset: CGFloat

        func makeNSView(context: Context) -> ExplorerTabTrackingView {
            let view = ExplorerTabTrackingView()
            view.drag = drag
            drag.strips.add(view)
            return view
        }

        func updateNSView(_ view: ExplorerTabTrackingView, context: Context) {
            view.store = store
            view.tabID = tabID
            view.closeInset = closeInset
        }
    }
}

final class ExplorerTabTrackingView: NSView {
    weak var drag: ExplorerTabDrag?
    weak var store: ExplorerStore?
    var tabID: UUID?
    var closeInset: CGFloat = 0
    private var press: CGPoint?
    private var escapeMonitor: Any?
    private var wasMovable = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // SwiftUI owns the close button, context menu, + and empty title space.
        guard tabID != nil, NSApp.currentEvent?.type != .rightMouseDown,
              NSApp.currentEvent?.modifierFlags.contains(.control) != true
        else { return nil }
        let close = CGRect(x: bounds.maxX - closeInset - 18, y: bounds.maxY - 25, width: 18, height: 19)
        guard !close.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        stop()
        guard let window, let store, let tabID, store.tabs.contains(where: { $0.id == tabID }) else { return }
        press = event.locationInWindow
        wasMovable = window.isMovable
        window.isMovable = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(interrupted(_:)), name: NSWindow.didResignKeyNotification, object: window
        )
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let window, let drag, let tabID, let source = store?.workspace else { return }
        let point = event.locationInWindow
        if drag.tabID == nil {
            guard hypot(point.x - press.x, point.y - press.y) >= 4 else { return }
            drag.begin(tabID, in: source)
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                self?.cancelOperation(nil)
                return nil
            }
        }
        drag.update(at: window.convertPoint(toScreen: point), from: window)
    }

    override func mouseUp(with event: NSEvent) {
        defer { stop() }
        guard press != nil, let window, let drag, let id = tabID, let store else { return }
        if drag.tabID == id {
            drag.release(at: window.convertPoint(toScreen: event.locationInWindow), from: window)
        } else if visibleRect.intersection(bounds).contains(convert(event.locationInWindow, from: nil)) {
            store.workspace?.focus(store)
            if id != store.activeTabID { store.selectTab(id: id) }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { stop() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func cancelOperation(_ sender: Any?) { stop() }
    @objc private func interrupted(_ notification: Notification) { stop() }

    private func stop() {
        guard press != nil else { return }
        press = nil
        window?.isMovable = wasMovable
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if drag?.tabID == tabID { drag?.finish() }
    }
}

struct ExplorerTabPreview: View {
    @Environment(ExplorerTabDrag.self) private var drag
    @Environment(\.fluentTheme) private var theme
    let store: ExplorerStore

    var body: some View {
        if let preview = drag.preview, preview.store === store {
            GeometryReader { proxy in
                switch preview.kind {
                case .split(let edge): region(edge, in: proxy.size, title: "Split " + edge.rawValue)
                case .join: region(.center, in: proxy.size, title: "Move to group")
                case .guide, .needsAnotherTab:
                    label(preview.kind == .needsAnotherTab ? "Open another tab to split" : "Drag to an edge to split")
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .insert: EmptyView()
                }
            }
        }
    }

    private func region(_ edge: ExplorerDockEdge, in size: CGSize, title: String) -> some View {
        let rect = DockTarget.preview(edge, in: size).insetBy(dx: 4, dy: 4)
        let accent = theme.palette.accentBlue
        return RoundedRectangle(cornerRadius: 6)
            .fill(accent.opacity(0.22))
            .strokeBorder(accent, lineWidth: 3)
            .overlay { label(title) }
            .frame(width: max(0, rect.width), height: max(0, rect.height))
            .position(x: rect.midX, y: rect.midY)
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.black.opacity(0.8), in: Capsule())
    }
}
