import Foundation

/// A caption drag keeps one application request in flight and only the newest
/// pending pointer position. A slow app cannot queue a trail of late moves.
@MainActor
package final class LiveWindowMove {
    private let write: @Sendable (CGRect, Bool) -> CGRect?
    private let update: (CGRect) -> Void
    private var pending: (@MainActor () -> CGRect?)?
    private var worker: Task<Void, Never>?
    private var ended = false
    private var firstMove = true
    private var submittedFrame: CGRect?
    private var latestObservation: ContinuousClock.Instant = .now
    private(set) package var frame: CGRect

    package init(frame: CGRect, write: @escaping @Sendable (CGRect, Bool) -> CGRect?,
                 update: @escaping (CGRect) -> Void) {
        self.frame = frame
        self.write = write
        self.update = update
    }

    /// Resolve the display, work area and snap zone only for the pointer
    /// sample we actually send. Mouse input can outpace both AX and display.
    package func request(_ target: @escaping @MainActor () -> CGRect?) {
        guard !ended else { return }
        pending = target
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    /// A confirmed write needs no duplicate Window Server query that frame.
    /// Keep a slower heartbeat while stationary for moves made by the app.
    package func needsWindowSample(at time: ContinuousClock.Instant = .now) -> Bool {
        ended || submittedFrame != frame || latestObservation.duration(to: time) >= .milliseconds(50)
    }

    /// Both a write completion and the fallback timer can observe the real
    /// window. A completion queued behind a newer observation must not rewind it.
    package func observe(_ bounds: CGRect, at time: ContinuousClock.Instant = .now) {
        guard time >= latestObservation else { return }
        latestObservation = time
        guard bounds != frame else { return }
        frame = bounds
        if !ended { update(bounds) }
    }

    private func drain() async {
        defer { worker = nil }
        while !ended, let resolve = pending {
            pending = nil
            guard let target = resolve(), !ended else { continue }
            let restore = firstMove && target.size != frame.size
            // A write to B can still report A while the app is drawing. If
            // the pointer reverses to A, that request must still be sent.
            firstMove = false
            submittedFrame = restore ? target : CGRect(origin: target.origin, size: frame.size)
            let nextWrite = ContinuousClock.now.advanced(by: .milliseconds(8))
            let (accepted, sampledAt) = await Task.detached(priority: .userInitiated) { [write] in
                (write(target, restore), ContinuousClock.now)
            }.value
            if let accepted { observe(accepted, at: sampledAt) }
            // The AX write and paint time count towards the frame budget.
            if !ended, nextWrite > .now { try? await Task.sleep(until: nextWrite, clock: .continuous) }
        }
    }

    package func cancel() {
        ended = true
        pending = nil
        worker?.cancel()
    }

    /// Window Server may still show the starting point when the pointer
    /// returns there on mouse-up. Supersede any different in-flight request.
    package func needsFinalPosition(_ destination: CGPoint, observed: CGPoint) -> Bool {
        observed != destination || (submittedFrame != nil && submittedFrame?.origin != destination)
    }

    /// Complete any in-flight write before applying the final position or snap.
    package func finish() async -> CGRect {
        cancel()
        await worker?.value
        return frame
    }
}

/// Position and size are separate AX writes. Don't take down the preview
/// when the first write lands and the second one is still in flight.
package struct WindowDropHandoff {
    private let start: CGRect
    private let destination: CGRect
    private let deadline: ContinuousClock.Instant
    private var sample: (frame: CGRect, since: ContinuousClock.Instant)?

    package init(start: CGRect, destination: CGRect, now: ContinuousClock.Instant = .now) {
        self.start = start
        self.destination = destination
        deadline = now.advanced(by: .milliseconds(160))
    }

    package mutating func ready(at frame: CGRect, now: ContinuousClock.Instant = .now) -> Bool {
        if frame == destination || now >= deadline { return true }
        // Terminal rounds to character cells and other apps impose minimum
        // sizes. Accept their result once both changes have stopped arriving.
        if sample?.frame != frame { sample = (frame, now) }
        guard let sample, frame != start else { return false }
        let unchangedPosition = start.origin != destination.origin && frame.origin == start.origin
        let unchangedSize = start.size != destination.size && frame.size == start.size
        return !unchangedPosition && !unchangedSize && sample.since.duration(to: now) >= .milliseconds(24)
    }
}
