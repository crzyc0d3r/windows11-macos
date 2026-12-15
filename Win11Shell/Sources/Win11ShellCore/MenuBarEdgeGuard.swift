import CoreGraphics

public enum MenuBarEdgeGuard {
    /// A notched screen has its own bezel. On other screens the cover must
    /// fit entirely in the space already reserved for the replacement bar.
    public static func coverFrame(
        screenFrameCocoa screen: CGRect, safeAreaTopInset: CGFloat, barHeight: CGFloat
    ) -> CGRect? {
        if safeAreaTopInset > 1 {
            return WindowChromeGeometry.notchBezelFrameCocoa(
                screenFrameCocoa: screen, safeAreaTopInset: safeAreaTopInset
            )
        }
        guard !screen.isEmpty, barHeight > 0, barHeight < screen.height else { return nil }
        return CGRect(x: screen.minX, y: screen.maxY - barHeight, width: screen.width, height: barHeight)
    }

    /// Window Server can leave a full-width main-menu backdrop at the
    /// top of an auto-hidden display. A menu label or a status item may
    /// occupy just part of the band and be inset below the top edge.
    public static func containsNativeMenu(
        in bandAX: CGRect, surfacesAX: [(frame: CGRect, layer: Int)], statusLayer: Int
    ) -> Bool {
        surfacesAX.contains { frame, layer in
            let appMenu = layer == statusLayer - 1 && frame.width < bandAX.width - 1
            guard layer == statusLayer || appMenu else { return false }
            let visible = frame.intersection(bandAX)
            return frame.height <= bandAX.height * 2 && frame.minY < bandAX.midY
                && visible.height > 2 && visible.width > 2
        }
    }

    /// An integrated caption (including Explorer tabs) can occupy the whole
    /// top edge. Never lay a wallpaper panel over a normal window there.
    public static func canCoverDesktop(_ band: CGRect, windows: [CGRect]) -> Bool {
        !windows.contains { window in
            let overlap = window.intersection(band)
            return overlap.width > 0 && overlap.height > 0
        }
    }

    /// Include the inset where the pointer rests after a warp. Shared seams
    /// remain traversable and never trigger a cover on the display below.
    public static func isNearExposedEdge(point: CGPoint, band: CGRect, screens: [CGRect]) -> Bool {
        guard band.contains(point), point.y <= band.minY + 12 else { return false }
        return guardedLocation(for: CGPoint(x: point.x, y: band.minY), screenFramesAX: screens) != nil
    }

    /// Keep the pointer below the auto-hide trigger on exposed top edges only.
    /// AX coordinates increase downwards. Keep shared display edges traversable.
    public static func guardedLocation(
        for point: CGPoint,
        screenFramesAX: [CGRect],
        draggingWindow: Bool = false
    ) -> CGPoint? {
        // Keep a title drag inside the 14-point snap target, clear of the
        // macOS screen-edge gesture. Ordinary hover retains the full button area.
        let inset: CGFloat = draggingWindow ? 10 : 2
        guard let screen = screenFramesAX.first(where: { $0.contains(point) }),
              screen.height > inset,
              point.y < screen.minY + inset
        else { return nil }

        let canCrossAbove = screenFramesAX.contains { other in
            other.minY < screen.minY && other.maxY >= screen.minY
                && point.x >= other.minX && point.x < other.maxX
        }
        return canCrossAbove ? nil : CGPoint(x: point.x, y: screen.minY + inset)
    }
}
