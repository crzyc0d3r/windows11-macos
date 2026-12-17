import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Caption ownership")
struct WindowOverlayLifecycleTests {
    private let old = CGRect(x: 113, y: 195, width: 877, height: 499)
    private let moved = CGRect(x: 242, y: 156, width: 877, height: 499)

    @Test("A close retires only that window, then a cancelled close can show the live frame")
    func close() {
        var overlays = WindowOverlayLifecycle()
        let accepted = overlays.beginDismissal(17, pid: 42)
        let duplicate = overlays.beginDismissal(17, pid: 42)
        #expect(accepted)
        #expect(!duplicate)
        #expect(overlays.frame(id: 17, pid: 42, frontmostPID: 42, visibleFrame: moved) == nil)
        #expect(overlays.frame(id: 18, pid: 42, frontmostPID: 42, visibleFrame: moved) == moved)
        overlays.finishDismissal(17, pid: 43)
        #expect(overlays.isDismissing(17, pid: 42))
        overlays.finishDismissal(17, pid: 42)
        #expect(overlays.frame(id: 17, pid: 42, frontmostPID: 42, visibleFrame: moved) == moved)
    }

    @Test("Minimize suppresses the animating caption and restores it only for its visible owner")
    func minimize() {
        var overlays = WindowOverlayLifecycle()
        let owner = OnScreenWindowSnapshot(windowID: 17, pid: 42, ownerName: "Editor", axBounds: old)
        let caption = CGRect(x: old.minX, y: old.minY - 34, width: old.width, height: 34)
        let started = overlays.beginDismissal(17, pid: 42)
        #expect(started)
        #expect(!overlays.canUseActiveBar(id: 17, pid: 42, caption: caption, snapshots: [owner]))
        #expect(!overlays.isDismissing(18, pid: 42))
        #expect(!overlays.isDismissing(17, pid: 43))
        overlays.finishDismissal(17, pid: 42)
        #expect(!overlays.canUseActiveBar(id: 17, pid: 42, caption: caption, snapshots: []))
        #expect(overlays.canUseActiveBar(id: 17, pid: 42, caption: caption, snapshots: [owner]))
    }

    @Test("Stale AX coordinates cannot resurrect closed or inactive windows, including after a drag")
    func inactive() {
        let overlays = WindowOverlayLifecycle()
        #expect(overlays.frame(id: 17, pid: 42, frontmostPID: 42, visibleFrame: nil) == nil)
        #expect(overlays.frame(id: 17, pid: 42, frontmostPID: 43, visibleFrame: moved) == nil)
        #expect(overlays.frame(id: 17, pid: 42, frontmostPID: 42, visibleFrame: moved) == moved)
    }

    @Test("Unknown AX IDs require one unique visible match from the right application")
    func missingID() {
        let first = OnScreenWindowSnapshot(windowID: 11, pid: 42, ownerName: "A", axBounds: moved)
        let second = OnScreenWindowSnapshot(windowID: 12, pid: 42, ownerName: "A", axBounds: moved)
        let other = OnScreenWindowSnapshot(windowID: 13, pid: 43, ownerName: "B", axBounds: moved)
        #expect(WindowOverlayLifecycle.matchingWindowID(pid: 42, axFrame: moved, snapshots: [first, other]) == 11)
        #expect(WindowOverlayLifecycle.matchingWindowID(pid: 42, axFrame: old, snapshots: [first]) == nil)
        #expect(WindowOverlayLifecycle.matchingWindowID(pid: 42, axFrame: moved, snapshots: [first, second]) == nil)
        #expect(WindowOverlayLifecycle().frame(id: 0, pid: 42, frontmostPID: 42, visibleFrame: moved) == nil)
    }

    @Test("Occluded tabs and native buttons use the clipped path even within the same app")
    func occludedCaption() {
        let overlays = WindowOverlayLifecycle()
        let owner = OnScreenWindowSnapshot(windowID: 17, pid: 42, ownerName: "Document", axBounds: moved)
        let bar = CGRect(x: moved.minX, y: moved.minY - 34, width: moved.width, height: 34)
        func active(_ snapshots: [OnScreenWindowSnapshot]) -> Bool {
            overlays.canUseActiveBar(id: 17, pid: 42, caption: bar, snapshots: snapshots)
        }
        #expect(!active([]))
        #expect(active([owner]))
        for pid: pid_t in [42, 43] {
            let above = OnScreenWindowSnapshot(windowID: 18, pid: pid, ownerName: "Document", axBounds: old)
            #expect(!active([above, owner]))
            #expect(active([owner, above]))
            let beside = OnScreenWindowSnapshot(windowID: 19, pid: pid, ownerName: "Document",
                                                 axBounds: moved.offsetBy(dx: moved.width, dy: 0))
            #expect(active([beside, owner]))
        }
        let reused = OnScreenWindowSnapshot(windowID: 17, pid: 43, ownerName: "Document", axBounds: moved)
        #expect(!active([reused]))
    }

    @Test("Sliding a second document off the traffic lights restores each exposed button")
    func revealTrafficLights() {
        let overlays = WindowOverlayLifecycle()
        let back = OnScreenWindowSnapshot(windowID: 1, pid: 42, ownerName: "Editor",
                                          axBounds: CGRect(x: 125, y: 87, width: 1136, height: 1044))
        let caption = CGRect(x: 125, y: 53, width: 1136, height: 34)
        let mask = CGRect(x: 137, y: 99, width: 68, height: 22)
        let buttons = [11, 34, 57].map { CGPoint(x: $0, y: 11) }
        for x in [125, 155, 180, 205, 1042, 1295, 125, 1295] {
            let front = OnScreenWindowSnapshot(windowID: 2, pid: 42, ownerName: "Editor",
                                               axBounds: CGRect(x: x, y: 77, width: 1136, height: 1092))
            let covering = [front.axBounds]
            let clipped = WindowChromeGeometry.occludedLocalRects(in: mask, occludedBy: covering)
            let exposed = buttons.filter { point in !clipped.contains { $0.contains(point) } }
            #expect(exposed.count == [148, 171, 194].filter { $0 < x }.count)
            #expect(WindowChromeGeometry.isFullyOccluded(mask, occludedBy: covering) == (x == 125))
            #expect(overlays.canUseActiveBar(id: 1, pid: 42, caption: caption,
                                             snapshots: [front, back]) == (x >= 1261))
        }
    }
}
