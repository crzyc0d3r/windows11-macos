import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Menu bar edge guard")
struct MenuBarEdgeGuardTests {
    @Test("A hidden menu leaves no desktop strip and a reveal never uses mismatched wallpaper")
    func coverPreparation() {
        for visible in [false, true] {
            #expect(MenuBarEdgeGuard.shouldShowCover(notched: false, hasImage: true, matchesDesktop: true, menuVisible: visible) == visible)
            #expect(!MenuBarEdgeGuard.shouldShowCover(notched: false, hasImage: false, matchesDesktop: false, menuVisible: visible))
            #expect(!MenuBarEdgeGuard.shouldShowCover(notched: false, hasImage: true, matchesDesktop: false, menuVisible: visible))
            #expect(MenuBarEdgeGuard.shouldShowCover(notched: true, hasImage: false, matchesDesktop: false, menuVisible: visible))
        }
        #expect(!MenuBarEdgeGuard.protectsWindowContent(isShell: true, ignoresMouseEvents: true))
        #expect(MenuBarEdgeGuard.protectsWindowContent(isShell: true, ignoresMouseEvents: false))
        #expect(MenuBarEdgeGuard.protectsWindowContent(isShell: false, ignoresMouseEvents: true))
    }

    @Test("A held title drag remains eligible at release without suppressing keyboard reveals")
    func longHold() {
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        let point = CGPoint(x: 210, y: 10)
        for keyAge in [0.2, 12.0] {
            var recovery = MenuBarEdgeGuard.RevealRecovery()
            recovery.recordContact(point, at: 1)
            recovery.released(at: point, screens: [main], now: 4, secondsSinceKeyDown: keyAge)
            let target = recovery.target(for: point, screens: [main], revealedBands: [band],
                                         now: 4.1, secondsSinceKeyDown: keyAge + 0.1, interacting: false)
            #expect(target == (keyAge < 1 ? nil : CGPoint(x: 210, y: 35)))
        }
    }

    private let main = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test("Visible maximized controls own the top row without trapping the pointer")
    func maximizedCaption() {
        let external = CGRect(x: -3840, y: -126, width: 3840, height: 1600)
        let band = CGRect(x: external.minX, y: external.minY, width: external.width, height: 34)
        var state = MenuBarEdgeGuard.RevealRecovery()
        var hitTests = 0
        func motion(_ point: CGPoint, delta: Int64, visible: Bool) -> CGPoint? {
            state.motion(at: point, screens: [main, external], draggingWindow: false, deltaY: delta, now: 1) { point in
                hitTests += 1
                return visible && band.contains(point)
            }
        }
        for button in 0..<3 {
            let point = CGPoint(x: external.maxX - CGFloat(button * 46 + 23), y: external.minY)
            for _ in 0..<20 {
                #expect(motion(point, delta: -1, visible: true) == nil)
            }
            #expect(hitTests == button + 1)
            #expect(state.target(for: point, screens: [main, external], revealedBands: [band],
                                 now: 1.1, secondsSinceKeyDown: 30, interacting: false) == nil)
            #expect(motion(CGPoint(x: point.x, y: point.y + 0.5), delta: 0, visible: true) == nil)
            #expect(motion(CGPoint(x: point.x, y: point.y + 15), delta: 14, visible: true) == nil)
        }
        let edge = CGPoint(x: -23, y: external.minY)
        #expect(motion(edge, delta: -1, visible: false) == CGPoint(x: -23, y: edge.y + 4))
    }

    @Test("A caption appearing at snap release cancels any pending reveal warp")
    func captionAfterSnap() throws {
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        let edge = CGPoint(x: main.maxX - 23, y: 0)
        var state = MenuBarEdgeGuard.RevealRecovery()
        let target = state.motion(
            at: edge, screens: [main], draggingWindow: true, deltaY: -5, now: 2,
            isMaximizedCaptionAtPoint: { _ in true }
        )
        let point = try #require(target)
        #expect(point.y == 10)
        state.released(at: point, screens: [main], now: 4, secondsSinceKeyDown: 10)
        #expect(state.target(
            for: point, screens: [main], revealedBands: [band], now: 4.1, secondsSinceKeyDown: 10,
            interacting: false, isMaximizedCaptionAtPoint: { band.contains($0) }
        ) == nil)
        // Closing the window underneath the pointer must not replay the warp.
        #expect(state.target(for: point, screens: [main], revealedBands: [band],
                             now: 4.2, secondsSinceKeyDown: 10, interacting: false) == nil)
    }

    @Test("One outward correction per approach leaves the pointer free to escape",
          arguments: [true, false])
    func escapedEdge(dragging: Bool) {
        var guardState = MenuBarEdgeGuard.RevealRecovery()
        func motion(_ y: CGFloat, delta: Int64) -> CGPoint? {
            guardState.motion(at: CGPoint(x: 315, y: y), screens: [main], draggingWindow: dragging,
                              deltaY: delta, now: 1)
        }
        let inset = CGPoint(x: 315, y: dragging ? 10 : 4)
        #expect(motion(0, delta: 1) == nil)
        #expect(motion(0, delta: 0) == nil)
        #expect(motion(0, delta: -2) == inset)
        for _ in 0..<250 {
            #expect(motion(0, delta: -1) == nil)
            #expect(motion(0, delta: 0) == nil)
        }
        #expect(motion(1, delta: 1) == nil)
        // A delayed menu poll must not move the pointer during the escape.
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        #expect(guardState.target(
            for: CGPoint(x: 315, y: 1), screens: [main], revealedBands: [band],
            now: 1.1, secondsSinceKeyDown: 8, interacting: false
        ) == nil)
        #expect(motion(0, delta: -1) == nil)
        #expect(motion(15, delta: 15) == nil)
        #expect(motion(0, delta: -15) == inset)
    }

    @Test("Sliding across caption buttons cancels a pending reveal dismissal")
    func slideAlongEdge() {
        var state = MenuBarEdgeGuard.RevealRecovery()
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        let point = CGPoint(x: 1480, y: 0)
        #expect(state.motion(at: point, screens: [main], draggingWindow: false, deltaY: -1, now: 2) != nil)
        #expect(state.motion(at: CGPoint(x: 1440, y: 0), screens: [main], draggingWindow: false,
                             deltaY: 0, now: 2.1) == nil)
        #expect(state.target(for: point, screens: [main], revealedBands: [band],
                             now: 2.2, secondsSinceKeyDown: 10, interacting: false) == nil)
    }

    @Test("A sustained upward push defers menu dismissal until the pointer is stationary")
    func sustainedPush() {
        var state = MenuBarEdgeGuard.RevealRecovery()
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        let point = CGPoint(x: 540, y: 0)
        #expect(state.motion(at: point, screens: [main], draggingWindow: false, deltaY: -6, now: 1) != nil)
        for sample in 1...100 {
            let time = 1 + Double(sample) * 0.02
            #expect(state.motion(at: point, screens: [main], draggingWindow: false, deltaY: -2, now: time) == nil)
            #expect(state.target(for: point, screens: [main], revealedBands: [band], now: time + 0.01,
                                 secondsSinceKeyDown: 8, interacting: false) == nil)
        }
        #expect(state.target(for: point, screens: [main], revealedBands: [band],
                             now: 3.1, secondsSinceKeyDown: 8, interacting: false) == CGPoint(x: 540, y: 35))
    }

    @Test("A held snap can dismiss a stationary reveal once and queued events cannot pull it back")
    func heldSnap() throws {
        var state = MenuBarEdgeGuard.RevealRecovery()
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        let point = CGPoint(x: 560, y: 0)
        let correction = state.motion(
            at: point, screens: [main], draggingWindow: true, deltaY: -18, now: 1
        )
        let guarded = try #require(correction)
        state.released(at: guarded, screens: [main], now: 6, secondsSinceKeyDown: 15)
        #expect(state.target(for: guarded, screens: [main], revealedBands: [band],
                             now: 6.1, secondsSinceKeyDown: 15, interacting: false) == CGPoint(x: 560, y: 35))
        #expect(state.motion(at: point, screens: [main], draggingWindow: false, deltaY: -1, now: 6.2) == nil)
        #expect(state.target(for: guarded, screens: [main], revealedBands: [band],
                             now: 6.3, secondsSinceKeyDown: 15, interacting: false) == nil)
    }

    @Test("External covers use only the reserved top band and honor each display origin")
    func externalCover() {
        let display = CGRect(x: -3840, y: -126, width: 3840, height: 1600)
        let cover = MenuBarEdgeGuard.coverFrame(screenFrameCocoa: display, safeAreaTopInset: 0, barHeight: 28)
        #expect(cover == CGRect(x: -3840, y: 1446, width: 3840, height: 28))
        #expect(MenuBarEdgeGuard.coverFrame(
            screenFrameCocoa: main, safeAreaTopInset: 0, barHeight: 32
        ) == CGRect(x: 0, y: 950, width: 1512, height: 32))
        #expect(MenuBarEdgeGuard.coverFrame(screenFrameCocoa: .zero, safeAreaTopInset: 0, barHeight: 28) == nil)
        #expect(MenuBarEdgeGuard.coverFrame(screenFrameCocoa: main, safeAreaTopInset: 0, barHeight: 0) == nil)
        #expect(MenuBarEdgeGuard.coverFrame(screenFrameCocoa: main, safeAreaTopInset: 0, barHeight: main.height) == nil)
    }

    @Test("A notched display keeps its entire bezel covered")
    func notchCover() {
        let display = CGRect(x: 3840, y: -126, width: 1800, height: 1169)
        #expect(MenuBarEdgeGuard.coverFrame(
            screenFrameCocoa: display, safeAreaTopInset: 38, barHeight: 28
        ) == CGRect(x: 3840, y: 1004, width: 1800, height: 39))
    }

    @Test("A wallpaper cover cannot obscure maximized or snapped Explorer tabs")
    func integratedCaption() {
        let band = CGRect(x: -1920, y: 1052, width: 1920, height: 28)
        let maximized = CGRect(x: -1920, y: 48, width: 1920, height: 1032)
        let snapped = CGRect(x: -960, y: 48, width: 960, height: 1032)
        #expect(!MenuBarEdgeGuard.canCoverDesktop(band, windows: [maximized]))
        #expect(!MenuBarEdgeGuard.canCoverDesktop(band, windows: [snapped]))
        #expect(MenuBarEdgeGuard.canCoverDesktop(band, windows: [main, snapped.offsetBy(dx: 0, dy: -28)]))
        #expect(MenuBarEdgeGuard.canCoverDesktop(band, windows: []))
    }

    @Test("No replacement strip over an empty desktop or another screen's menu")
    func clearDesktop() {
        let band = CGRect(x: -3840, y: 120, width: 3840, height: 28)
        let unrelated = [
            CGRect(x: 0, y: 120, width: 1800, height: 39),
            CGRect(x: -3840, y: 94, width: 3840, height: 28),
            CGRect(x: -3840, y: 1680, width: 3840, height: 40),
            CGRect(x: -280, y: 120, width: 210, height: 500)
        ]
        func visible(_ rects: [CGRect]) -> Bool {
            MenuBarEdgeGuard.containsNativeMenu(in: band, surfacesAX: rects.map { ($0, 25) }, statusLayer: 25)
        }
        #expect(!visible([]))
        #expect(!visible(unrelated))
        #expect(visible([band]))
        #expect(visible(unrelated + [CGRect(x: -180, y: 121, width: 175, height: 25)]))
    }

    @Test("An edge hit and the Window Server backdrop alone leave the real wallpaper visible")
    func hiddenMainMenu() {
        let external = CGRect(x: 0, y: 0, width: 3840, height: 1600)
        let band = CGRect(x: 0, y: 0, width: 3840, height: 28)
        let backdrop = CGRect(x: 0, y: 0, width: 3840, height: 30)
        let notebook = CGRect(x: 3840, y: 557, width: 1800, height: 39)
        let surfaces = [(backdrop, 24), (notebook, 25)]
        #expect(MenuBarEdgeGuard.guardedLocation(
            for: CGPoint(x: 850, y: 0), screenFramesAX: [external]
        ) == CGPoint(x: 850, y: 4))
        #expect(!MenuBarEdgeGuard.containsNativeMenu(in: band, surfacesAX: surfaces, statusLayer: 25))
        #expect(MenuBarEdgeGuard.containsNativeMenu(
            in: band, surfacesAX: surfaces + [(backdrop, 25)], statusLayer: 25
        ))
    }

    @Test("Dragging to the exposed LG edge still selects maximize or the correct corner")
    func dragToTop() throws {
        let screen = CGRect(x: 0, y: 0, width: 3840, height: 1600)
        let notebook = CGRect(x: 3840, y: 557, width: 1800, height: 1169)
        for (x, expected) in [(20, WindowSnapZone.topLeft), (1700, .maximized), (3830, .topRight)] {
            let guarded = try #require(MenuBarEdgeGuard.guardedLocation(
                for: CGPoint(x: x, y: 0), screenFramesAX: [screen, notebook], draggingWindow: true
            ))
            #expect(guarded.y == 10)
            #expect(WindowChromeGeometry.dragSnapZone(
                forMouseCocoa: CGPoint(x: guarded.x, y: screen.height - guarded.y),
                screenFrameCocoa: screen, visibleFrameCocoa: screen
            ) == expected)
        }
        let above = CGRect(x: 0, y: -900, width: 1600, height: 900)
        #expect(MenuBarEdgeGuard.guardedLocation(
            for: CGPoint(x: 50, y: 0), screenFramesAX: [above, screen], draggingWindow: true
        ) == nil)
    }

    @Test("The four-point hover inset preserves the top resize handles and display origin")
    func exposedTop() {
        let left = CGRect(x: -1920, y: -108.5, width: 1920, height: 1080)
        let screens = [main, left]
        #expect(MenuBarEdgeGuard.guardedLocation(for: .zero, screenFramesAX: screens) == CGPoint(x: 0, y: 4))
        #expect(MenuBarEdgeGuard.guardedLocation(
            for: CGPoint(x: -10.75, y: -106.75), screenFramesAX: screens
        ) == CGPoint(x: -10.75, y: -104.5))
        #expect(MenuBarEdgeGuard.guardedLocation(for: CGPoint(x: 44, y: 4), screenFramesAX: screens) == nil)
        #expect(MenuBarEdgeGuard.guardedLocation(for: CGPoint(x: 44, y: -1), screenFramesAX: screens) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(
            atAXPoint: CGPoint(x: 44, y: 4), combinedFrameAX: main, titleBarHeight: 34
        ) == .top)
    }

    @Test("Inset status items and a partial app menu are visible on the Teams display")
    func insetMenu() {
        let band = CGRect(x: 0, y: 0, width: 3840, height: 34)
        let status = CGRect(x: 3700, y: 6, width: 24, height: 16)
        let app = CGRect(x: 0, y: 0, width: 400, height: 27)
        #expect(MenuBarEdgeGuard.containsNativeMenu(in: band, surfacesAX: [(status, 25)], statusLayer: 25))
        #expect(MenuBarEdgeGuard.containsNativeMenu(in: band, surfacesAX: [(app, 24)], statusLayer: 25))
        #expect(!MenuBarEdgeGuard.containsNativeMenu(in: band, surfacesAX: [(band, 24)], statusLayer: 25))
    }

    @Test("An edge reveal is guarded across pointer warps but never across a monitor seam")
    func contact() {
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        let above = CGRect(x: 0, y: -900, width: 1000, height: 900)
        let screens = [main, above]
        for y in [0, 4, 10] {
            #expect(MenuBarEdgeGuard.isNearExposedEdge(point: CGPoint(x: 1200, y: y), band: band, screens: screens))
            #expect(!MenuBarEdgeGuard.isNearExposedEdge(point: CGPoint(x: 900, y: y), band: band, screens: screens))
        }
        #expect(!MenuBarEdgeGuard.isNearExposedEdge(point: CGPoint(x: 1200, y: 50), band: band, screens: screens))
    }

    @Test("Exposed edges stay guarded on every display while stacked seams remain accessible")
    func stackedDisplays() {
        let above = CGRect(x: -100, y: -900, width: 1200, height: 900)
        let screens = [main, above]
        func guarded(_ point: CGPoint) -> CGPoint? {
            MenuBarEdgeGuard.guardedLocation(for: point, screenFramesAX: screens)
        }
        #expect(guarded(CGPoint(x: 500, y: -900)) == CGPoint(x: 500, y: -896))
        #expect(guarded(CGPoint(x: 1099.5, y: 0.25)) == nil)
        #expect(guarded(CGPoint(x: 1100, y: 0.25)) == CGPoint(x: 1100, y: 4))
    }

    @Test("A menu revealed over Explorer after a snap is dismissed once after release")
    func revealOverTabs() {
        let screen = CGRect(x: 0, y: 0, width: 3840, height: 1600)
        let band = CGRect(x: 0, y: 0, width: 3840, height: 34)
        let explorer = CGRect(x: 0, y: 0, width: 3840, height: 1552)
        let point = CGPoint(x: 1200.5, y: 10)
        #expect(!MenuBarEdgeGuard.canCoverDesktop(band, windows: [explorer]))
        var recovery = MenuBarEdgeGuard.RevealRecovery()
        recovery.recordContact(point, at: 1)
        func target(_ now: Double, visible: Bool = true, dragging: Bool = false) -> CGPoint? {
            recovery.target(
                for: point, screens: [screen], revealedBands: visible ? [band] : [],
                now: now, secondsSinceKeyDown: 30, interacting: dragging
            )
        }
        #expect(target(1.1, visible: false) == nil)
        #expect(target(1.2, dragging: true) == nil)
        #expect(target(1.3) == CGPoint(x: 1200.5, y: 35))
        recovery.recordContact(point, at: 1.4)
        #expect(target(1.5) == nil)
        #expect(target(1.6, visible: false) == nil)
        recovery.recordContact(point, at: 2)
        #expect(target(2.1) == CGPoint(x: 1200.5, y: 35))
    }

    @Test("Recovery ignores keyboard reveals, unrelated screens, seams and stale contacts")
    func safeRecovery() {
        let band = CGRect(x: 0, y: 0, width: main.width, height: 34)
        let above = CGRect(x: 0, y: -900, width: 1000, height: 900)
        let point = CGPoint(x: 1200, y: 4)
        var recovery = MenuBarEdgeGuard.RevealRecovery()
        func target(_ position: CGPoint, now: Double = 5.2, keyAge: Double = 30) -> CGPoint? {
            recovery.target(
                for: position, screens: [above, main], revealedBands: [band],
                now: now, secondsSinceKeyDown: keyAge, interacting: false
            )
        }
        #expect(target(point) == nil)
        recovery.recordContact(point, at: 5)
        #expect(target(CGPoint(x: 300, y: 4)) == nil)
        #expect(target(CGPoint(x: 300, y: -896)) == nil)
        #expect(target(CGPoint(x: 1200, y: 28)) == nil)
        #expect(target(point, keyAge: 0.1) == nil)
        #expect(target(point, now: 6.2) == nil)
    }
}

extension MenuBarEdgeGuardTests {
    @Test("Ordinary hover releases on the first fractional step on both displays, even while the menu appears")
    func ordinaryPointerEscape() {
        let screens = [CGRect(x: 0, y: 0, width: 3840, height: 1600),
                       CGRect(x: -1512, y: 264, width: 1512, height: 982)]
        var state = MenuBarEdgeGuard.RevealRecovery()
        for screen in screens {
            let band = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 38)
            for attempt in 0..<20 {
                let start = Double(attempt) * 2
                let edge = CGPoint(x: screen.midX, y: screen.minY)
                #expect(state.motion(at: edge, screens: screens, draggingWindow: false,
                                     deltaY: -10, now: start) != nil)
                for sample in 1...32 {
                    let p = CGPoint(x: edge.x + (attempt.isMultiple(of: 2) ? 0 : 1),
                                    y: edge.y + CGFloat(sample) * 0.5)
                    let t = start + Double(sample) / 100
                    #expect(state.motion(at: p, screens: screens, draggingWindow: false,
                                         deltaY: sample.isMultiple(of: 2) ? 1 : 0, now: t) == nil)
                    #expect(state.target(for: p, screens: screens, revealedBands: [band], now: t + 0.06,
                                         secondsSinceKeyDown: 20, interacting: false) == nil)
                }
            }
        }
    }
}
