import AppKit
import FileExplorerCore
import Win11ShellCore

/// Screen coordinates stay in Cocoa's global space throughout the gesture.
/// The integrated caption belongs inside the work area, below the menu band.
struct ExplorerWindowDrag {
    let start: CGPoint
    let frame: CGRect
    let minimum: CGSize
    let restoreSize: CGSize?

    static func workArea(
        screen: CGRect, visible: CGRect, safeTop: CGFloat, taskbar: CGFloat, menuHeight: CGFloat = 0
    ) -> CGRect? {
        // The notch, a visible menu and the shell reservation overlap.
        let top = MenuBarEdgeGuard.workFrame(
            screen: screen, visible: visible, safeTop: safeTop, menuHeight: menuHeight
        ).maxY
        let bottom = max(visible.minY, screen.minY + taskbar)
        guard top > bottom, visible.width > 0 else { return nil }
        return CGRect(x: visible.minX, y: bottom, width: visible.width, height: top - bottom)
    }

    /// During a native top-edge resize, the bottom stays put. For ordinary
    /// moves or restores, preserve the size unless it no longer fits.
    static func belowMenu(
        _ frame: CGRect, in area: CGRect, minimumHeight: CGFloat, resizing: Bool
    ) -> CGRect {
        guard frame.maxY > area.maxY else { return frame }
        let requested = resizing ? area.maxY - frame.minY : frame.height
        let height = max(minimumHeight, min(requested, area.height))
        return CGRect(x: frame.minX, y: area.maxY - height, width: frame.width, height: height)
    }

    static func snap(_ zone: WindowSnapZone, in area: CGRect, minimum: CGSize) -> CGRect {
        let target = WindowChromeGeometry.snapCocoaFrame(for: zone, in: area)
        return fitted(target, in: area, minimum: minimum)
    }

    private static func fitted(_ target: CGRect, in area: CGRect, minimum: CGSize) -> CGRect {
        let width = min(area.width, max(target.width, minimum.width))
        let height = min(area.height, max(target.height, minimum.height))
        return CGRect(
            x: min(max(target.minX, area.minX), area.maxX - width),
            y: min(max(target.minY, area.minY), area.maxY - height),
            width: width, height: height
        )
    }

    func crossedThreshold(at point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= 3
    }

    struct Placement {
        let movingFrame: CGRect
        let snapFrame: CGRect?
    }

    func placement(at point: CGPoint, screen: CGRect, area: CGRect) -> Placement {
        let zone = WindowChromeGeometry.dragSnapZone(
            forMouseCocoa: point, screenFrameCocoa: screen, visibleFrameCocoa: area
        )
        // Keep a fixed grip and size across display boundaries. Fitting the
        // whole window to the pointer's display would jump at the seam.
        let size = restoreSize ?? frame.size
        let fraction = (start.x - frame.minX) / max(frame.width, 1)
        let top = min(area.maxY, max(area.minY + 40, point.y + (frame.maxY - start.y)))
        let origin = CGPoint(
            x: (point.x - size.width * fraction).rounded(),
            y: min(area.maxY - size.height, (top - size.height).rounded())
        )
        return Placement(
            movingFrame: CGRect(origin: origin, size: size),
            snapFrame: zone.map { Self.snap($0, in: area, minimum: minimum) }
        )
    }
}

final class WindowDragNSView: NSView {
    weak var controls: ExplorerWindowControls?
    weak var workspace: ExplorerWorkspace?
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    private var drag: ExplorerWindowDrag?
    private var hasMoved = false
    private var snapPreview: NSPanel?
    private(set) var dockPreview: NSPanel?
    private var dockTarget: ExplorerDockHost.Target?
    private var canDock = false
    private var enableSnap = false
    private var wasMovable = true

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        cancelDrag()
        guard let window, let controls, controls.window === window else { return }
        if event.clickCount == 2 {
            controls.toggleMaximize()
            return
        }
        canDock = workspace != nil && ExplorerDockHost.hasOtherWindow(than: window)
        enableSnap = controls.shellRunning || ShellPresence.shared.isRunning
        guard enableSnap || canDock else {
            window.performDrag(with: event)
            return
        }
        // Server-side window drags near the top can launch Mission Control.
        // Suppress them only during this gesture so idle windows remain movable.
        guard let start = controls.beginDrag(at: window.convertPoint(toScreen: event.locationInWindow)) else { return }
        drag = start
        wasMovable = window.isMovable
        window.isMovable = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(dragInterrupted(_:)), name: NSWindow.didResignKeyNotification, object: window
        )
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let drag, let controls, controls.window === window else { return }
        // Queued event locations are relative to an older window origin.
        let point = pointerLocation()
        guard hasMoved || drag.crossedThreshold(at: point),
              let placement = controls.dragPlacement(drag, at: point) else { return }
        hasMoved = true
        controls.move(to: placement.movingFrame)

        if canDock, let workspace, let target = ExplorerDockHost.target(at: point, below: window, source: workspace) {
            snapPreview?.orderOut(nil)
            dockTarget = target
            let frame = target.preview.insetBy(dx: 3, dy: 3)
            let preview = dockPreview ?? Self.makeSnapPreview(frame, level: window.level)
            dockPreview = preview
            if preview.frame != frame { preview.setFrame(frame, display: true, animate: false) }
            if !preview.isVisible {
                preview.contentView?.layer?.borderWidth = 2
                preview.contentView?.layer?.borderColor = NSColor.controlAccentColor.cgColor
                preview.contentView?.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.26).cgColor
                preview.order(.above, relativeTo: window.windowNumber)
            }
            return
        }
        clearDockPreview()
        guard enableSnap, let target = placement.snapFrame else {
            if snapPreview?.isVisible == true { snapPreview?.orderOut(nil) }
            return
        }
        let frame = target.insetBy(dx: 7, dy: 7)
        let panel = snapPreview ?? Self.makeSnapPreview(frame, level: window.level)
        snapPreview = panel
        if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
        if !panel.isVisible { panel.order(.below, relativeTo: window.windowNumber) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancelDrag() }
        let point = pointerLocation()
        guard let window, let drag, hasMoved, let controls, controls.window === window,
              let placement = controls.dragPlacement(drag, at: point)
        else { return }
        snapPreview?.orderOut(nil)
        if let dockTarget, let workspace,
           let drop = ExplorerDockHost.target(at: point, below: window, source: workspace),
           drop.host === dockTarget.host, drop.edge == dockTarget.edge,
           drop.commit(from: workspace, window: window) { return }
        if enableSnap { controls.finishDrag(placement) }
        else { controls.move(to: placement.movingFrame) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { cancelDrag() }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func dragInterrupted(_ notification: Notification) { cancelDrag() }

    private func clearDockPreview() {
        dockTarget = nil
        if dockPreview?.isVisible == true { dockPreview?.orderOut(nil) }
    }

    override func cancelOperation(_ sender: Any?) {
        guard let drag else { return }
        controls?.move(to: drag.frame)
        cancelDrag()
    }

    private func cancelDrag() {
        guard drag != nil else { return }
        clearDockPreview()
        dockPreview = nil
        drag = nil
        hasMoved = false
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        window?.isMovable = wasMovable
        snapPreview?.orderOut(nil)
        snapPreview = nil
    }

    private static func makeSnapPreview(_ frame: CGRect, level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = false
        panel.level = level
        panel.animationBehavior = .none
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.contentView?.wantsLayer = true
        let layer = panel.contentView?.layer
        layer?.cornerRadius = 8
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.5).cgColor
        layer?.borderWidth = 1
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        return panel
    }
}
