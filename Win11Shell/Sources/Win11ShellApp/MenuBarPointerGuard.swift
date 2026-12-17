import CoreGraphics
import Foundation
import Win11ShellCore

/// The session tap and menu visibility check both run on the main thread.
/// A second writer on a timer can replay a stale edge sample during escape.
@MainActor
final class MenuBarPointerGuard {
    private var screens: [CGRect] = []
    private var recovery = MenuBarEdgeGuard.RevealRecovery()

    func guardedLocation(
        for point: CGPoint, screenFramesAX: [CGRect], draggingWindow: Bool, deltaY: Int64,
        isMaximizedCaptionAtPoint: (CGPoint) -> Bool
    ) -> CGPoint? {
        guard !screens.isEmpty, screenFramesAX == screens else { return nil }
        return recovery.motion(
            at: point, screens: screens, draggingWindow: draggingWindow,
            deltaY: deltaY, now: ProcessInfo.processInfo.systemUptime,
            isMaximizedCaptionAtPoint: isMaximizedCaptionAtPoint
        )
    }

    func titleDragEnded(at point: CGPoint) {
        recovery.released(
            at: point, screens: screens, now: ProcessInfo.processInfo.systemUptime,
            secondsSinceKeyDown: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        )
    }

    private static var buttonDown: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
            || CGEventSource.buttonState(.combinedSessionState, button: .center)
    }

    func update(
        _ screens: [CGRect], revealedBands: [CGRect], interacting: Bool,
        isMaximizedCaptionAtPoint: (CGPoint) -> Bool
    ) {
        if self.screens != screens {
            self.screens = screens
            recovery = MenuBarEdgeGuard.RevealRecovery()
        }
        guard !screens.isEmpty else { return }
        // Dismiss a confirmed reveal once, while the pointer is still at the
        // contact. The event tap cancels this as soon as the user moves away.
        let point = revealedBands.isEmpty ? nil : CGEvent(source: nil)?.location
        if let target = recovery.target(
            for: point, screens: screens, revealedBands: revealedBands,
            now: ProcessInfo.processInfo.systemUptime,
            secondsSinceKeyDown: point == nil ? 0 : CGEventSource.secondsSinceLastEventType(
                .combinedSessionState, eventType: .keyDown
            ),
            interacting: interacting || (point != nil && Self.buttonDown),
            isMaximizedCaptionAtPoint: isMaximizedCaptionAtPoint
        ) {
            CGWarpMouseCursorPosition(target)
        }
    }
}
