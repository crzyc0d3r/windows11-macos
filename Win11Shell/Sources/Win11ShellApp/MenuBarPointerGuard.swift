import CoreGraphics
import Foundation
import Win11ShellCore

/// Keep the edge clear even while the main thread is tracking a menu or
/// waiting on an unresponsive app's Accessibility calls. Only screen geometry
/// crosses to this queue. No AppKit or window enumeration on the input path.
final class MenuBarPointerGuard: Sendable {
    private let queue = DispatchQueue(label: "com.hackedple.menu-edge", qos: .userInteractive)
    private let state = State()

    private final class State: @unchecked Sendable {
        // Owned exclusively by the serial guard queue.
        var timer: DispatchSourceTimer?
        var screens: [CGRect] = []
    }

    func update(_ screens: [CGRect]) {
        queue.async { [state, queue] in
            guard state.screens != screens else { return }
            state.screens = screens
            guard !screens.isEmpty else {
                state.timer?.cancel()
                state.timer = nil
                return
            }
            guard state.timer == nil else { return }
            // The session tap handles ordinary motion. Also check the physical
            // pointer independently, including when no more events arrive.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(32), leeway: .milliseconds(3))
            timer.setEventHandler { [weak state] in
                guard let state, let point = CGEvent(source: nil)?.location,
                      let target = MenuBarEdgeGuard.guardedLocation(for: point, screenFramesAX: state.screens)
                else { return }
                CGWarpMouseCursorPosition(target)
            }
            state.timer = timer
            timer.resume()
        }
    }
}
