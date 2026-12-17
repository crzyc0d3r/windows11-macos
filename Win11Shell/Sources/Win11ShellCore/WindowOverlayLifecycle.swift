import CoreGraphics

public struct OnScreenWindowSnapshot: Equatable, Sendable {
    public let windowID: CGWindowID
    public let pid: pid_t
    public let ownerName: String
    public let axBounds: CGRect

    package init(windowID: CGWindowID, pid: pid_t, ownerName: String, axBounds: CGRect) {
        self.windowID = windowID
        self.pid = pid
        self.ownerName = ownerName
        self.axBounds = axBounds
    }
}

/// Capture the relative placement once, in Cocoa points. Always translate
/// from that anchor, not the previous (possibly pixel-rounded) panel origins.
package struct FloatingCaptionPlacement {
    package let window: CGRect
    package let bar: CGRect
    package let panel: CGRect
    package let skirt: CGRect?
    package let mask: CGRect?

    package init(window: CGRect, bar: CGRect, panel: CGRect, skirt: CGRect?, mask: CGRect?) {
        self.window = window
        self.bar = bar
        self.panel = panel
        self.skirt = skirt
        self.mask = mask
    }

    /// At a screen edge the hit area, corners or visible title width can
    /// change. Let the full layout path compute those transitions.
    package func translated(to bounds: CGRect, inside usableFrame: CGRect) -> Self? {
        guard bounds.size == window.size, bar.width == bounds.width, bar.minX == window.minX else { return nil }
        let dx = bounds.minX - window.minX, dy = bounds.minY - window.minY
        let newBar = bar.offsetBy(dx: dx, dy: dy)
        guard usableFrame.contains(bar), usableFrame.contains(newBar) else { return nil }
        return Self(window: bounds, bar: newBar, panel: panel.offsetBy(dx: dx, dy: dy),
                    skirt: skirt?.offsetBy(dx: dx, dy: dy), mask: mask?.offsetBy(dx: dx, dy: dy))
    }
}

/// AX and Window Server can keep reporting a window during a close or
/// minimize animation. Suppress both active and inactive overlays for
/// that window until the action settles.
package struct WindowOverlayLifecycle {
    private var dismissing: [CGWindowID: pid_t] = [:]

    package init() {}

    package mutating func beginDismissal(_ id: CGWindowID, pid: pid_t) -> Bool {
        guard dismissing[id] != pid else { return false }
        dismissing[id] = pid
        return true
    }

    package mutating func finishDismissal(_ id: CGWindowID, pid: pid_t) {
        if dismissing[id] == pid { dismissing.removeValue(forKey: id) }
    }

    package func isDismissing(_ id: CGWindowID, pid: pid_t) -> Bool {
        dismissing[id] == pid
    }

    /// Some apps expose a valid AX frame but no window number. Require a
    /// unique visible match before attaching independent floating controls.
    package static func matchingWindowID(
        pid: pid_t, axFrame: CGRect, snapshots: [OnScreenWindowSnapshot]
    ) -> CGWindowID? {
        let matches = snapshots.filter { candidate in
            let bounds = candidate.axBounds
            return candidate.pid == pid && abs(bounds.minX - axFrame.minX) <= 1
                && abs(bounds.minY - axFrame.minY) <= 1 && abs(bounds.width - axFrame.width) <= 1
                && abs(bounds.height - axFrame.height) <= 1
        }
        return matches.count == 1 ? matches[0].windowID : nil
    }

    /// Window Server orders snapshots front to back. If another window is
    /// above the caption or native buttons, use the clipped background path
    /// until AX focus catches up. Two documents may have the very same PID.
    package func canUseActiveBar(
        id: CGWindowID, pid: pid_t, caption: CGRect, snapshots: [OnScreenWindowSnapshot]
    ) -> Bool {
        guard !isDismissing(id, pid: pid) else { return false }
        guard id != kCGNullWindowID else { return false }
        guard let index = snapshots.firstIndex(where: { $0.windowID == id && $0.pid == pid }) else { return false }
        let frame = snapshots[index].axBounds
        let controls = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: min(48, frame.height))
        return !snapshots[..<index].contains { above in
            [caption, controls].contains { area in
                let overlap = area.intersection(above.axBounds)
                return overlap.width > 0 && overlap.height > 0
            }
        }
    }

    /// Never substitute an old AX frame for a window which has gone away.
    package func frame(
        id: CGWindowID, pid: pid_t, frontmostPID: pid_t?, visibleFrame: CGRect?
    ) -> CGRect? {
        guard id != kCGNullWindowID, frontmostPID == pid, !isDismissing(id, pid: pid) else { return nil }
        return visibleFrame
    }
}
