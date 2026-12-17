import CoreGraphics
import Testing
import Win11ShellCore
@testable import FileExplorerChrome

@Suite("Explorer tab strip dragging")
struct ExplorerWindowDragTests {
    let screen = CGRect(x: -1920, y: -150, width: 1920, height: 1200)
    let minimum = CGSize(width: 920, height: 580)
    let start = CGPoint(x: 600, y: 740)
    let frame = CGRect(x: 100, y: 100, width: 1000, height: 660)

    @Test("A click stays a click and the normal drag preserves the grab offset")
    func threshold() {
        let drag = ExplorerWindowDrag(start: start, frame: frame, minimum: minimum, restoreSize: nil)
        #expect(!drag.crossedThreshold(at: CGPoint(x: 602, y: 742)))
        #expect(drag.crossedThreshold(at: CGPoint(x: 603, y: 740)))
        let main = CGRect(x: 0, y: 0, width: 1800, height: 1100)
        let point = CGPoint(x: 675, y: 710)
        #expect(drag.placement(at: point, screen: main, area: main).movingFrame == frame.offsetBy(dx: 75, dy: -30))
    }

    @Test("Top edge maximizes on the pointer's display without covering its notch or taskbar")
    func top() throws {
        let drag = ExplorerWindowDrag(start: start, frame: frame, minimum: minimum, restoreSize: nil)
        let area = try #require(ExplorerWindowDrag.workArea(
            screen: screen, visible: screen, safeTop: 38, taskbar: 48
        ))
        #expect(area == CGRect(x: -1920, y: -102, width: 1920, height: 1114))
        for y in [screen.maxY, screen.maxY - 2, area.maxY - 10] {
            let point = CGPoint(x: screen.midX, y: y)
            #expect(drag.placement(at: point, screen: screen, area: area).snapFrame == area)
        }
        let visible = screen.insetBy(dx: 20, dy: 70)
        #expect(ExplorerWindowDrag.workArea(screen: screen, visible: visible, safeTop: 38, taskbar: 48) == visible)
    }

    @Test("The caption snaps to halves and corners with a minimum-size correction")
    func corners() {
        let drag = ExplorerWindowDrag(start: start, frame: frame, minimum: minimum, restoreSize: nil)
        let area = CGRect(x: -1920, y: -102, width: 1920, height: 1114)
        let right = drag.placement(at: CGPoint(x: -1, y: 300), screen: screen, area: area).snapFrame
        #expect(right == CGRect(x: -960, y: -102, width: 960, height: 1114))
        let left = drag.placement(at: CGPoint(x: -1900, y: 1048), screen: screen, area: area).snapFrame
        #expect(left == CGRect(x: -1920, y: 432, width: 960, height: 580))
        let lower = drag.placement(at: CGPoint(x: -1, y: -145), screen: screen, area: area).snapFrame
        #expect(lower == CGRect(x: -960, y: -102, width: 960, height: 580))
    }

    @Test("The hidden native menu retains one band for moves and every snap on a secondary display")
    func reservedMenu() throws {
        let area = try #require(ExplorerWindowDrag.workArea(
            screen: screen, visible: screen, safeTop: 0, taskbar: 48, menuHeight: 34
        ))
        #expect(area.maxY == screen.maxY - 34)
        #expect(area.minY == screen.minY + 48)
        let drag = ExplorerWindowDrag(start: start, frame: frame, minimum: minimum, restoreSize: nil)
        let placement = drag.placement(at: CGPoint(x: screen.midX, y: screen.maxY), screen: screen, area: area)
        #expect(placement.movingFrame.maxY == area.maxY)
        #expect(placement.snapFrame == area)
        let pull = ExplorerWindowDrag(start: start, frame: frame, minimum: minimum,
                                      restoreSize: CGSize(width: 1000, height: 660.25))
        let edge = CGPoint(x: screen.midX, y: screen.maxY)
        #expect(pull.placement(at: edge, screen: screen, area: area).movingFrame.maxY == area.maxY)
        for zone in WindowSnapZone.allCases {
            let snapped = ExplorerWindowDrag.snap(zone, in: area, minimum: minimum)
            #expect(snapped.maxY <= area.maxY)
            #expect(snapped.minY >= area.minY)
        }
    }

    @Test("A menu, a notch and visible desktop insets overlap instead of adding together")
    func desktopInsets() throws {
        let visible = CGRect(x: -1900, y: -85, width: 1900, height: 1101)
        #expect(ExplorerWindowDrag.workArea(
            screen: screen, visible: visible, safeTop: 0, taskbar: 48, menuHeight: 34
        ) == visible)
        let notch = try #require(ExplorerWindowDrag.workArea(
            screen: screen, visible: visible, safeTop: 39, taskbar: 0, menuHeight: 34
        ))
        #expect(notch.maxY == screen.maxY - 39)
        #expect(notch.minY == visible.minY)
        let hiddenTaskbar = try #require(ExplorerWindowDrag.workArea(
            screen: screen, visible: screen, safeTop: 0, taskbar: 0, menuHeight: 34
        ))
        #expect(hiddenTaskbar.minY == screen.minY)
        #expect(hiddenTaskbar.maxY == screen.maxY - 34)
        #expect(ExplorerWindowDrag.workArea(screen: screen, visible: screen, safeTop: 0, taskbar: 0) == screen)
    }

    @Test("A resize stops at the band with a fixed lower edge and a restore keeps its size")
    func resizeAndRestore() {
        let area = CGRect(x: -1920, y: -102, width: 1920, height: 1123)
        let overshoot = CGRect(x: -1500, y: 250, width: 990, height: 800)
        let resized = ExplorerWindowDrag.belowMenu(overshoot, in: area, minimumHeight: 580, resizing: true)
        #expect(resized == CGRect(x: -1500, y: 250, width: 990, height: 771))
        let restored = ExplorerWindowDrag.belowMenu(overshoot, in: area, minimumHeight: 580, resizing: false)
        #expect(restored == CGRect(x: -1500, y: 221, width: 990, height: 800))
        for corrected in [resized, restored, area] {
            #expect(ExplorerWindowDrag.belowMenu(corrected, in: area, minimumHeight: 580, resizing: true) == corrected)
        }
        #expect(ExplorerWindowDrag.belowMenu(screen, in: area, minimumHeight: 580, resizing: false) == area)
    }

    @Test("Pulling a maximized window away from the edge restores it under the pointer")
    func restore() {
        let maximized = CGRect(x: 0, y: 48, width: 2000, height: 1052)
        let drag = ExplorerWindowDrag(start: CGPoint(x: 1500, y: 1080), frame: maximized,
                                      minimum: minimum, restoreSize: frame.size)
        let dropped = drag.placement(at: CGPoint(x: -960, y: 850), screen: screen, area: screen).movingFrame
        #expect(dropped == CGRect(x: -1710, y: 210, width: 1000, height: 660))
    }

    @Test("Crossing the display seam moves by the pointer delta without fitting or snapping the live frame")
    func seam() {
        let drag = ExplorerWindowDrag(start: start, frame: frame, minimum: minimum, restoreSize: nil)
        let right = CGRect(x: 0, y: 0, width: 1800, height: 1100)
        let leftSide = drag.placement(at: CGPoint(x: -1, y: 750), screen: screen, area: screen)
        let rightSide = drag.placement(at: CGPoint(x: 1, y: 750), screen: right, area: right)
        #expect(leftSide.movingFrame.offsetBy(dx: 2, dy: 0) == rightSide.movingFrame)
        #expect(leftSide.movingFrame.size == frame.size)
        #expect(rightSide.snapFrame != nil)
        #expect(drag.placement(at: CGPoint(x: 60, y: 750), screen: right, area: right).snapFrame == nil)
    }
}
