import AppKit
import FileExplorerCore

/// The view tracks the live pane rectangle, including nested dividers and
/// scroll clipping. It is never a mouse or file-drop destination itself.
@MainActor
package final class ExplorerDockHost: NSView {
    private static let hosts = NSHashTable<ExplorerDockHost>.weakObjects()
    private static var monitor: Any?
    weak var workspace: ExplorerWorkspace?
    weak var store: ExplorerStore?

    override package var isFlipped: Bool { true }
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        Self.hosts.add(self)
        guard Self.monitor == nil else { return }
        Self.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            if let window = event.window,
               let host = Self.hosts.allObjects.first(where: {
                   $0.window === window && $0.visibleRect.intersection($0.bounds).contains($0.convert(event.locationInWindow, from: nil))
               }), let store = host.store {
                host.workspace?.focus(store)
            }
            return event
        }
    }

    func stop() {
        Self.hosts.remove(self)
        if Self.hosts.allObjects.isEmpty, let monitor = Self.monitor {
            NSEvent.removeMonitor(monitor)
            Self.monitor = nil
        }
    }

    package static func window(for workspace: ExplorerWorkspace) -> NSWindow? {
        hosts.allObjects.first { $0.workspace === workspace && $0.window != nil }?.window
    }

    static func pane(at point: CGPoint, in windowNumber: Int) -> ExplorerDockHost? {
        hosts.allObjects.first { host in
            guard let window = host.window, window.windowNumber == windowNumber,
                  window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
                  !host.isHiddenOrHasHiddenAncestor else { return false }
            return host.screenFrame.contains(point)
        }
    }

    var screenFrame: CGRect {
        // A SwiftUI background can opt out of clipping. Its visibleRect then
        // includes neighboring views, so also constrain it to this pane.
        window?.convertToScreen(convert(visibleRect.intersection(bounds), to: nil)) ?? .zero
    }

    static func hasOtherWindow(than source: NSWindow) -> Bool {
        hosts.allObjects.contains { host in
            guard let window = host.window, window !== source else { return false }
            return window.isVisible && !window.isMiniaturized
        }
    }

    static func finishTransfer(from source: NSWindow?, to destination: NSWindow?) {
        // Leave AppKit's drop callback before tearing down its source view.
        DispatchQueue.main.async {
            if source !== destination { source?.close() }
            destination?.makeKeyAndOrderFront(nil)
        }
    }

    struct Target {
        let host: ExplorerDockHost
        let edge: ExplorerDockEdge
        let preview: CGRect

        @MainActor
        func commit(from source: ExplorerWorkspace, window: NSWindow) -> Bool {
            guard let destination = host.workspace, let store = host.store, let targetWindow = host.window,
                  targetWindow !== window, targetWindow.attachedSheet == nil, window.attachedSheet == nil,
                  ExplorerDockHost.window(for: source) === window,
                  destination.dockWindow(source, to: store, edge: edge) else { return false }
            ExplorerDockHost.finishTransfer(from: window, to: targetWindow)
            return true
        }
    }

    /// AppKit's screen coordinates start at the bottom. Shared tab hit testing
    /// and the preview use the top-left origin of a flipped pane.
    static func placement(at point: CGPoint, in frame: CGRect) -> (edge: ExplorerDockEdge, preview: CGRect)? {
        let local = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        guard let edge = DockTarget.edge(at: local, in: frame.size), edge != .center else { return nil }
        // A normal title drag through the middle must remain a window move.
        let distance = min(local.x, local.y, frame.width - local.x, frame.height - local.y)
        guard distance <= 72 else { return nil }
        let half = DockTarget.preview(edge, in: frame.size)
        return (edge, CGRect(x: frame.minX + half.minX, y: frame.maxY - half.maxY,
                             width: half.width, height: half.height))
    }

    static func target(at point: CGPoint, below window: NSWindow, source: ExplorerWorkspace) -> Target? {
        // Never dock through an intervening app or a different Explorer window.
        // The click-through preview is above the source, so it is excluded.
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: window.windowNumber)
        guard number > 0, let host = pane(at: point, in: number), host.window !== window,
              let destination = host.workspace, destination !== source, let store = host.store,
              let placement = placement(at: point, in: host.screenFrame),
              destination.canDockWindow(source, to: store, edge: placement.edge) else { return nil }
        return Target(host: host, edge: placement.edge, preview: placement.preview)
    }
}
