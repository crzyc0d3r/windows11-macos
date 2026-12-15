import AppKit
import Win11ShellCore

extension NSScreen {
    var brightnessDisplayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// Session-only dimming on displays without writable backlight controls.
/// No display calibration, color profile or persistent preferences are changed.
@MainActor
final class DisplayDimmingController: NSObject {
    static let shared = DisplayDimmingController()
    private var panels: [CGDirectDisplayID: NonActivatingFloatingPanel] = [:]

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    @objc private func screensChanged() {
        for (id, panel) in panels {
            if let screen = NSScreen.screens.first(where: { $0.brightnessDisplayID == id }) {
                panel.setFrame(screen.frame, display: true)
            } else {
                panels.removeValue(forKey: id)?.orderOut(nil)
            }
        }
    }

    static func activeWindowIDs(intersectingAX rect: CGRect? = nil) -> Set<CGWindowID> {
        guard !shared.panels.isEmpty else { return [] }
        let height = AccessibilityBridge.primaryScreenHeight()
        return Set(shared.panels.values.compactMap { panel -> CGWindowID? in
            guard panel.isVisible, panel.windowNumber > 0 else { return nil }
            if let rect, !rect.intersects(WindowChromeGeometry.cocoaRectToAX(
                panel.frame, primaryScreenHeight: height
            )) { return nil }
            return CGWindowID(panel.windowNumber)
        })
    }

    func level(for id: CGDirectDisplayID) -> Double {
        1 - Double(panels[id]?.alphaValue ?? 0)
    }

    func setLevel(_ level: Double, on screen: NSScreen) {
        guard let id = screen.brightnessDisplayID else { return }
        guard level < 1 else {
            panels.removeValue(forKey: id)?.orderOut(nil)
            return
        }
        let panel: NonActivatingFloatingPanel
        if let existing = panels[id] {
            panel = existing
        } else {
            panel = NonActivatingFloatingPanel(
                contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            panel.allowsNotchAreaPlacement = true
            panel.setFrame(screen.frame, display: false)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 5)
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            panel.isOpaque = false
            panel.backgroundColor = .black
            panel.animationBehavior = .none
            panel.setAccessibilityElement(false)
            panels[id] = panel
        }
        panel.alphaValue = CGFloat(min(0.75, 1 - level))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}
