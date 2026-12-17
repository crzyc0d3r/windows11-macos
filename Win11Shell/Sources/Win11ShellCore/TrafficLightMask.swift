import CoreGraphics

/// The native window buttons that can be covered by one titlebar mask.
public struct TrafficLightMask: Sendable {
    public let relativeRect: CGRect
    public let frameAX: CGRect
    public let buttonCount: Int

    private init(relativeRect: CGRect, in window: CGRect, buttonCount: Int) {
        self.relativeRect = relativeRect
        frameAX = relativeRect.offsetBy(dx: window.minX, dy: window.minY)
        self.buttonCount = buttonCount
    }

    /// Supply only frames from native AX window-button attributes or subroles.
    public init?(windowAXFrame window: CGRect, buttonAXFrames: [CGRect]) {
        let bounds = CGRect(origin: .zero, size: window.size)
        let buttons = buttonAXFrames.compactMap { frame -> CGRect? in
            let rect = frame.offsetBy(dx: -window.minX, dy: -window.minY)
            guard (8...32).contains(rect.width), (8...32).contains(rect.height),
                  rect.minX >= -2, rect.maxX <= min(112, bounds.width + 2),
                  rect.minY >= -2, rect.minY <= 56, rect.maxY <= bounds.height + 2
            else { return nil }
            return rect
        }.sorted { $0.midX < $1.midX }

        // Zoom and Full Screen can name the same button, or one may be elsewhere
        // on the toolbar. Prefer the longest aligned row, allowing a missing middle.
        var best = CGRect.null
        var count = 0
        for first in buttons where first.minX <= 60 {
            var row = first
            var rowCount = 1
            var lastX = first.midX
            for other in buttons where abs(other.midY - first.midY) <= 4 {
                guard (8...52).contains(other.midX - lastX) else { continue }
                row = row.union(other)
                lastX = other.midX
                rowCount += 1
                if rowCount == 3 { break }
            }
            if rowCount > count {
                best = row
                count = rowCount
            }
        }
        guard count > 0 else { return nil }

        // Round outwards so fractional AX coordinates never shave off the rim.
        let mask = best.insetBy(dx: -4, dy: -4).integral.intersection(bounds)
        guard WindowChromeGeometry.isValidTrafficLightRelativeRect(mask, forWindowSize: window.size) else {
            return nil
        }
        self.init(relativeRect: mask, in: window, buttonCount: count)
    }

    /// System Settings can return button positions from a different step of
    /// its move animation. Its native button backing is two points inside
    /// the padded AX mask. Measure both surfaces from the same server frame.
    package func alignedToSettingsButtons(
        in window: CGRect, pid: pid_t, windowID: CGWindowID,
        snapshots: [OnScreenWindowSnapshot], previous: CGRect?
    ) -> Self {
        guard buttonCount == 3 else { return self }
        func plausible(_ rect: CGRect) -> Bool {
            rect.size == relativeRect.size &&
                abs(rect.midX - relativeRect.midX) <= relativeRect.height / 2 &&
                abs(rect.midY - relativeRect.midY) <= relativeRect.height / 2 &&
                WindowChromeGeometry.isValidTrafficLightRelativeRect(rect, forWindowSize: window.size)
        }
        if let index = snapshots.firstIndex(where: { $0.pid == pid && $0.windowID == windowID }) {
            let parent = snapshots[index].axBounds
            let matches = snapshots[..<index].compactMap { child -> CGRect? in
                guard child.pid == pid, parent.contains(child.axBounds) else { return nil }
                let rect = child.axBounds.insetBy(dx: -2, dy: -2)
                    .offsetBy(dx: -parent.minX, dy: -parent.minY)
                return plausible(rect) ? rect : nil
            }
            if matches.count == 1 {
                return Self(relativeRect: matches[0], in: window, buttonCount: buttonCount)
            }
        }
        // The backing can disappear as the controls redraw. Keep the last
        // measured offset only for a nearby row with unchanged dimensions.
        guard let previous, plausible(previous) else { return self }
        return Self(relativeRect: previous, in: window, buttonCount: buttonCount)
    }
}
