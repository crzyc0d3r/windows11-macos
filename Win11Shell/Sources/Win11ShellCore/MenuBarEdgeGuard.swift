import CoreGraphics

public enum MenuBarEdgeGuard {
    /// Auto-hide makes the reported visible frame grow and shrink on hover.
    /// Keep the caption below the same band throughout a drag and its restore.
    public static func workFrame(
        screen: CGRect, visible: CGRect, safeTop: CGFloat,
        menuHeight: CGFloat = CGFloat(Win11Config.default.windowBarHeight)
    ) -> CGRect {
        let top = min(visible.maxY, screen.maxY - max(safeTop, menuHeight)).rounded(.down)
        return CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: max(0, top - visible.minY))
    }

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

    /// The shell's transparent outline is a normal-level window so it can
    /// sit behind the moving app. It has no controls to protect.
    package static func protectsWindowContent(isShell: Bool, ignoresMouseEvents: Bool) -> Bool {
        !isShell || !ignoresMouseEvents
    }

    /// A cached strip becomes conspicuous as the wallpaper or window changes.
    /// Expose it only over a real menu and only with verified desktop pixels.
    package static func shouldShowCover(
        notched: Bool, hasImage: Bool, matchesDesktop: Bool, menuVisible: Bool
    ) -> Bool {
        notched || (menuVisible && hasImage && matchesDesktop)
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
        // macOS screen-edge gesture. Hover still reaches the six-point resize handles.
        let inset: CGFloat = draggingWindow ? 10 : 4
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

    /// A reveal can outlive the edge hit. A pointer resting at the guarded
    /// inset is still inside the menu, so macOS will keep it open over tabs.
    package struct RevealRecovery: Sendable {
        private var contact: (point: CGPoint, time: Double)?
        private var handledBand: CGRect?
        private var guardedScreen: CGRect?

        package init() {}

        /// One correction per approach. A warp can leave queued events at the
        /// old edge. Warping again on those events suppresses real motion and
        /// can prevent even downward movement from escaping the top row.
        package mutating func motion(
            at point: CGPoint, screens: [CGRect], draggingWindow: Bool, deltaY: Int64, now: Double,
            isMaximizedCaptionAtPoint: (CGPoint) -> Bool = { _ in false }
        ) -> CGPoint? {
            if let screen = guardedScreen {
                if screen.contains(point), point.y <= screen.minY + 14 {
                    // Moving along the edge or away from it cancels any
                    // pending menu dismissal, even inside the resize handle.
                    if let contact {
                        if deltaY > 0 || point.x != contact.point.x || point.y > contact.point.y ||
                            (deltaY == 0 && point.y != contact.point.y) {
                            self.contact = nil
                        } else if deltaY < 0 {
                            // A sustained push is still one approach. Wait
                            // until the pointer comes to rest before dismissal.
                            recordContact(point, at: now)
                        }
                    }
                    return nil
                }
                guardedScreen = nil
                contact = nil
            }
            guard deltaY < 0,
                  let target = MenuBarEdgeGuard.guardedLocation(
                    for: point, screenFramesAX: screens, draggingWindow: draggingWindow
                  ) else { return nil }
            guardedScreen = screens.first { $0.contains(point) }
            // Test only a new edge approach. Keep the one-approach latch
            // even when the caption owns this point and needs no correction.
            guard draggingWindow || !isMaximizedCaptionAtPoint(point) else {
                contact = nil
                return nil
            }
            recordContact(target, at: now)
            return target
        }

        package mutating func recordContact(_ point: CGPoint, at time: Double) {
            contact = (point, time)
        }

        /// A stationary snap drag can outlast the one-second contact window.
        /// Refresh only an actual edge hit on the same display, never an
        /// ordinary click on a title bar or a keyboard-initiated reveal.
        package mutating func released(
            at point: CGPoint, screens: [CGRect], now: Double, secondsSinceKeyDown: Double
        ) {
            guard let contact, now >= contact.time, now - contact.time < secondsSinceKeyDown,
                  let screen = screens.first(where: { $0.contains(point) }),
                  screen.contains(contact.point), point.y <= screen.minY + 12,
                  abs(contact.point.x - point.x) < 16 else { return }
            recordContact(point, at: now)
        }

        package mutating func target(
            for point: CGPoint?, screens: [CGRect], revealedBands: [CGRect],
            now: Double, secondsSinceKeyDown: Double, interacting: Bool,
            isMaximizedCaptionAtPoint: (CGPoint) -> Bool = { _ in false }
        ) -> CGPoint? {
            if let handledBand, !revealedBands.contains(handledBand) { self.handledBand = nil }
            guard let contact, let point, !interacting else { return nil }
            let age = now - contact.time
            guard age >= 0.05, age < 1, age < secondsSinceKeyDown,
                  abs(point.x - contact.point.x) <= 0.5, point.y <= contact.point.y + 0.5,
                  let band = revealedBands.first(where: { $0.contains(contact.point) && $0.contains(point) }),
                  band != handledBand,
                  MenuBarEdgeGuard.isNearExposedEdge(point: point, band: band, screens: screens)
            else { return nil }
            // Consume this reveal once. Moving back to a caption button must
            // work even if the menu's dismissal animation is still running.
            self.contact = nil
            // Recheck at release. A snap may have placed a real caption
            // above the native menu since the initial pointer sample.
            guard !isMaximizedCaptionAtPoint(point) else { return nil }
            handledBand = band
            return CGPoint(x: point.x, y: band.maxY + 1)
        }
    }
}
