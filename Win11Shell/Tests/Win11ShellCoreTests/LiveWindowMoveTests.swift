import Foundation
import Synchronization
import Testing
@testable import Win11ShellCore

@Suite("Live caption dragging")
@MainActor
struct LiveWindowMoveTests {
    private let start = CGRect(x: 0, y: 34, width: 3840, height: 1518)

    @Test("A burst of motion requests only the latest position and restores size once")
    func coalescing() async throws {
        let requests = Mutex<[(CGRect, Bool)]>([])
        let (frames, output) = AsyncStream<CGRect>.makeStream()
        let move = LiveWindowMove(frame: start, write: { target, restore in
            requests.withLock { $0.append((target, restore)) }
            return target.offsetBy(dx: 0, dy: 1)
        }, update: { output.yield($0) })
        var observed = frames.makeAsyncIterator()
        let pulled = CGRect(x: 200, y: 151, width: 1280, height: 720)
        var resolved: [Int] = []
        for x in 1...40 {
            move.request {
                resolved.append(x)
                return pulled.offsetBy(dx: CGFloat(x), dy: 0)
            }
        }
        let first = await observed.next()
        #expect(resolved == [40])
        #expect(first == pulled.offsetBy(dx: 40, dy: 1))
        move.request { pulled }
        let second = await observed.next()
        #expect(second == pulled.offsetBy(dx: 0, dy: 1))
        let end = await move.finish()
        #expect(end == second)
        #expect(requests.withLock { $0.map { $0.1 } } == [true, false])
    }

    @Test("Release cancels pending writes and waits for the last accepted frame before snapping")
    func stopAtRelease() async {
        let (writes, output) = AsyncStream<CGRect>.makeStream()
        let gate = DispatchSemaphore(value: 0)
        var observed = writes.makeAsyncIterator()
        let move = LiveWindowMove(frame: start, write: { target, restore in
            #expect(!restore)
            output.yield(target)
            _ = gate.wait(timeout: .now() + 2)
            return target
        }, update: { _ in Issue.record("A late frame moved the caption after release") })
        let target = start.offsetBy(dx: 90, dy: 20)
        move.request { target }
        let sent = await observed.next()
        #expect(sent == target)
        #expect(move.needsWindowSample())
        move.request {
            Issue.record("A pending pointer sample changed the snap preview after release")
            return target.offsetBy(dx: 32, dy: 0)
        }
        move.cancel()
        gate.signal()
        let final = await move.finish()
        #expect(final == target)
        #expect(!move.needsFinalPosition(target.origin, observed: target.origin))
        #expect(move.needsFinalPosition(target.origin, observed: start.origin))
        // A reversal can arrive on mouse-up while the display still shows
        // the start position and the previous request is pending in the app.
        #expect(move.needsFinalPosition(start.origin, observed: start.origin))
        output.finish()
        let stale = await observed.next()
        #expect(stale == nil)
    }

    @Test("Returning to the start still sends a reversal when the first write reports the old frame")
    func reverseBeforePaint() async throws {
        let requests = Mutex<[CGRect]>([])
        let gate = DispatchSemaphore(value: 0)
        let (writes, output) = AsyncStream<CGRect>.makeStream()
        var observed = writes.makeAsyncIterator()
        let original = start
        let move = LiveWindowMove(frame: original, write: { target, _ in
            requests.withLock { $0.append(target) }
            output.yield(target)
            if target != original { _ = gate.wait(timeout: .now() + 2) }
            return original
        }, update: { _ in Issue.record("The window has not visibly moved") })
        let away = original.offsetBy(dx: -126, dy: 49)
        move.request { away }
        let first = await observed.next()
        #expect(first == away)
        move.request { original }
        gate.signal()
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while requests.withLock({ $0.count }) < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        _ = await move.finish()
        #expect(requests.withLock { $0 } == [away, original])
    }

    @Test("A delayed AX write keeps sampling until the target is visible, then backs off")
    func delayedObservation() async {
        let (writes, output) = AsyncStream<CGRect>.makeStream()
        let gate = DispatchSemaphore(value: 0)
        var observed = writes.makeAsyncIterator()
        let move = LiveWindowMove(frame: start, write: { target, _ in
            output.yield(target)
            _ = gate.wait(timeout: .now() + 2)
            return target
        }, update: { _ in })
        let away = start.offsetBy(dx: 200, dy: 16)
        move.request { away }
        let sent = await observed.next()
        #expect(sent == away)
        let now = ContinuousClock.now
        move.observe(start, at: now)
        #expect(move.needsWindowSample(at: now))
        move.observe(away, at: now.advanced(by: .milliseconds(3)))
        #expect(!move.needsWindowSample(at: now.advanced(by: .milliseconds(8))))
        #expect(move.needsWindowSample(at: now.advanced(by: .milliseconds(60))))
        gate.signal()
        _ = await move.finish()
    }

    @Test("A late write reply cannot move a caption back behind a newer observed window")
    func newestSampleWins() async {
        var painted: [CGRect] = []
        let move = LiveWindowMove(frame: start, write: { _, _ in nil }, update: { painted.append($0) })
        let first = ContinuousClock.now
        let newFrame = start.offsetBy(dx: 252, dy: 58)
        move.observe(newFrame, at: first.advanced(by: .milliseconds(3)))
        move.observe(start.offsetBy(dx: 50, dy: 10), at: first)
        move.observe(newFrame, at: first.advanced(by: .milliseconds(4)))
        let final = await move.finish()
        #expect(painted == [newFrame])
        #expect(final == newFrame)
    }

    @Test("A long drag keeps the caption, corners and traffic-light cover at fixed offsets")
    func translation() throws {
        let window = CGRect(x: -1440, y: 115, width: 877, height: 499)
        let bar = CGRect(x: -1440, y: 614, width: 877, height: 34)
        let anchor = FloatingCaptionPlacement(
            window: window, bar: bar, panel: CGRect(x: -1444, y: 609, width: 885, height: 43),
            skirt: CGRect(x: -1440, y: 590, width: 877, height: 24),
            mask: CGRect(x: -1428, y: 580, width: 68, height: 22)
        )
        let usable = CGRect(x: -1916, y: 48, width: 1912, height: 914)
        for i in 0..<500 {
            let bounds = window.offsetBy(dx: CGFloat(i % 277) * 0.5, dy: CGFloat(i % 155) - 70)
            let translated = try #require(anchor.translated(to: bounds, inside: usable))
            #expect(translated.bar.minY == bounds.maxY)
            #expect(translated.panel.minX == bounds.minX - 4)
            #expect(translated.skirt?.maxY == bounds.maxY)
            #expect(translated.mask?.minX == bounds.minX + 12)
            #expect(translated.mask?.maxY == bounds.maxY - 12)
        }
        for edge in [window.offsetBy(dx: 565, dy: 0), window.offsetBy(dx: -480, dy: 0),
                     window.offsetBy(dx: 0, dy: 320), window.insetBy(dx: 1, dy: 1)] {
            #expect(anchor.translated(to: edge, inside: usable) == nil)
        }
    }

    @Test("The restored window stays under the same horizontal and vertical grip")
    func grip() {
        let mouse = CGPoint(x: 960, y: 14)
        for reserved: CGFloat in [0, 6, 34] {
            let grip = WindowChromeGeometry.restoredGrip(
                at: mouse, window: start, captionTop: 0, restoredWidth: 1200, reservedHeight: reserved
            )
            #expect(grip.x == 300)
            #expect(mouse.y - grip.y - reserved == 0)
        }
    }

    @Test("A measured caption covers only the native title, leaving a single row above content")
    func singleCaption() throws {
        let screen = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        for height: CGFloat in [0, 22, 28, 34, 40] {
            let reservation = WindowChromeGeometry.reservedBarHeight(34, replacing: height)
            for zone in [WindowSnapZone.maximized, .leftHalf, .rightHalf, .topRight] {
                let target = WindowChromeGeometry.snapAXFrame(
                    for: zone, screenFrameCocoa: screen, visibleFrameCocoa: screen, primaryScreenHeight: 1600,
                    barHeight: reservation, taskbarHeight: 48
                )
                let bar = try #require(WindowChromeGeometry.dockedBarLayout(
                    forAXWindowFrame: target, primaryScreenHeight: 1600, screenFrameCocoa: screen,
                    visibleFrameCocoa: screen, safeAreaTopInset: 0,
                    auxiliaryTopLeftWidth: 0, auxiliaryTopRightWidth: 0,
                    barHeight: 34, taskbarHeight: 48, replacingTitleHeight: height
                ))
                #expect(bar.frameCocoa.maxY == screen.maxY)
                #expect(bar.frameCocoa.height == 34)
                let window = WindowChromeGeometry.axRectToCocoa(target, primaryScreenHeight: 1600)
                #expect(window.maxY - bar.frameCocoa.minY == min(34, height))
                #expect(WindowChromeGeometry.normalizedAXFrame(
                    forAXWindowFrame: target, screenFrameCocoa: screen, visibleFrameCocoa: screen,
                    primaryScreenHeight: 1600, barHeight: reservation, taskbarHeight: 48
                ) == nil)
            }
        }
    }
}

@Suite("Drop handoff")
struct WindowDropHandoffTests {
    let start = CGRect(x: 0, y: 34, width: 3840, height: 1518)
    let end = CGRect(x: 318, y: 180, width: 1280, height: 780)

    @Test("Restore and snap wait for both position and size", arguments: [true, false])
    func drop(resizingFirst: Bool) {
        let now = ContinuousClock.now
        var handoff = WindowDropHandoff(start: start, destination: end, now: now)
        func ready(_ frame: CGRect, at time: ContinuousClock.Instant) -> Bool { handoff.ready(at: frame, now: time) }
        let partial = CGRect(origin: resizingFirst ? start.origin : end.origin,
                             size: resizingFirst ? end.size : start.size)
        #expect(!ready(start, at: now))
        #expect(!ready(partial, at: now.advanced(by: .milliseconds(8))))
        #expect(!ready(partial, at: now.advanced(by: .milliseconds(45))))
        #expect(ready(end, at: now.advanced(by: .milliseconds(60))))
    }

    @Test("Constrained, reversed and rejected drops always release their images")
    func appConstraints() {
        let now = ContinuousClock.now
        var handoff = WindowDropHandoff(start: start, destination: end, now: now)
        func ready(_ frame: CGRect, at time: ContinuousClock.Instant) -> Bool { handoff.ready(at: frame, now: time) }
        let rounded = end.insetBy(dx: 1, dy: 3)
        #expect(!ready(rounded, at: now))
        #expect(ready(rounded, at: now.advanced(by: .milliseconds(30))))
        #expect(ready(start, at: now.advanced(by: .milliseconds(160))))
        var reversed = WindowDropHandoff(start: start, destination: start, now: now)
        let samePosition = reversed.ready(at: start, now: now)
        #expect(samePosition)
    }
}

@Suite("Window drag background")
struct DragBackdropTests {
    let flat = CGRect(x: 0, y: 0, width: 3840, height: 1600)
    let laptop = CGRect(x: 3840, y: 557, width: 1800, height: 1169)

    @Test("An interior drag conceals the original edge on all four sides")
    func interior() throws {
        let window = CGRect(x: 995, y: 362, width: 1255, height: 1080)
        let crop = try #require(WindowChromeGeometry.dragBackdrop(source: window, display: flat))
        #expect(crop.contains(window.insetBy(dx: -2, dy: -2)))
        #expect(WindowChromeGeometry.dragBackdrop(source: window, display: laptop) == nil)
        #expect(WindowChromeGeometry.dragBackdrop(source: flat, display: laptop) == nil)
    }

    @Test("A Rider window extending below and across displays gets both visible pieces")
    func clipped() throws {
        let source = CGRect(x: 2635, y: 861, width: 1255, height: 1080)
        let first = try #require(WindowChromeGeometry.dragBackdrop(source: source, display: flat))
        let second = try #require(WindowChromeGeometry.dragBackdrop(source: source, display: laptop))
        #expect(first.contains(source.intersection(flat)))
        #expect(second.contains(source.intersection(laptop)))
        #expect(first.maxX == second.minX)
        #expect(first.maxY == flat.maxY)
        #expect(second.maxY == laptop.maxY)
        #expect(flat.contains(first) && laptop.contains(second))
    }
}
