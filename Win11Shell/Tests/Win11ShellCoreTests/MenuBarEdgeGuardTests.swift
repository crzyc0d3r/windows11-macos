import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Menu bar edge guard")
struct MenuBarEdgeGuardTests {
    private let main = CGRect(x: 0, y: 0, width: 1512, height: 982)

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
        ) == CGPoint(x: 850, y: 2))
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

    @Test("Only the exposed top two points move, preserving subpixel X and display origin")
    func exposedTop() {
        let left = CGRect(x: -1920, y: -108.5, width: 1920, height: 1080)
        let screens = [main, left]
        #expect(MenuBarEdgeGuard.guardedLocation(for: .zero, screenFramesAX: screens) == CGPoint(x: 0, y: 2))
        #expect(MenuBarEdgeGuard.guardedLocation(
            for: CGPoint(x: -10.75, y: -106.75), screenFramesAX: screens
        ) == CGPoint(x: -10.75, y: -106.5))
        #expect(MenuBarEdgeGuard.guardedLocation(for: CGPoint(x: 44, y: 2), screenFramesAX: screens) == nil)
        #expect(MenuBarEdgeGuard.guardedLocation(for: CGPoint(x: 44, y: -1), screenFramesAX: screens) == nil)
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
        for y in [0, 2, 10] {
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
        #expect(guarded(CGPoint(x: 500, y: -900)) == CGPoint(x: 500, y: -898))
        #expect(guarded(CGPoint(x: 1099.5, y: 0.25)) == nil)
        #expect(guarded(CGPoint(x: 1100, y: 0.25)) == CGPoint(x: 1100, y: 2))
    }
}
