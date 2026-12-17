import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Replacement bar corners")
struct WindowTopCornerTests {
    let window = CGRect(x: 100, y: 150, width: 960, height: 640)
    var bar: CGRect {
        let height = CGFloat(Win11Config.default.windowBarHeight)
        return CGRect(x: window.minX, y: window.minY - height, width: window.width, height: height)
    }

    @Test("Explorer owns one caption row and uses the top edge for snaps")
    func integratedExplorerCaption() {
        let config = Win11Config.default
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        #expect(!config.usesExternalBar(for: config.fileExplorerBundleID))
        #expect(config.usesExternalBar(for: "com.google.Chrome"))
        for zone in [WindowSnapZone.maximized, .leftHalf, .rightHalf, .topLeft, .topRight] {
            let frame = WindowChromeGeometry.snapAXFrame(
                for: zone, screenFrameCocoa: screen, visibleFrameCocoa: screen,
                primaryScreenHeight: screen.height, barHeight: config.externalBarHeight(for: config.fileExplorerBundleID),
                taskbarHeight: 48
            )
            #expect(frame.minY == 0)
            #expect(frame.maxY <= screen.height - 48)
        }
        #expect(config.externalBarHeight(for: "com.google.Chrome") == 34)
    }

    @Test("The taller overlay fits above snapped windows and docks around the notch when maximized")
    func overlayCaption() throws {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let height = bar.height
        for inset: CGFloat in [0, 38] {
            for zone in [WindowSnapZone.maximized, .leftHalf, .rightHalf, .topLeft, .topRight] {
                let target = WindowChromeGeometry.snapAXFrame(
                    for: zone, screenFrameCocoa: screen, visibleFrameCocoa: screen,
                    primaryScreenHeight: screen.height, barHeight: height, taskbarHeight: 48,
                    safeAreaTopInset: inset
                )
                let layout = try #require(WindowChromeGeometry.dockedBarLayout(
                    forAXWindowFrame: target, primaryScreenHeight: screen.height,
                    screenFrameCocoa: screen, visibleFrameCocoa: screen, safeAreaTopInset: inset,
                    auxiliaryTopLeftWidth: 790, auxiliaryTopRightWidth: 790,
                    barHeight: height, taskbarHeight: 48
                ))
                let docked = inset == 38 && zone == .maximized
                #expect(target.minY == (docked ? inset : inset + height))
                #expect(target.maxY <= screen.height - 48)
                #expect(layout.isNotchDocked == docked)
                #expect(layout.frameCocoa.height == (docked ? inset + 1 : height))
                #expect(layout.frameCocoa.maxY == (docked ? screen.maxY : screen.maxY - inset))
            }
        }
    }

    @Test("Top-edge preview includes the caption and stops above the taskbar on either display")
    func topEdgePreview() throws {
        let primary = CGRect(x: 0, y: 0, width: 3840, height: 1600)
        let laptop = CGRect(x: 3840, y: 557, width: 1800, height: 1169)
        for screen in [primary, laptop] {
            let inset: CGFloat = screen == laptop ? 38 : 0
            let point = CGPoint(x: screen.midX, y: screen.maxY - 3)
            let zone = try #require(WindowChromeGeometry.dragSnapZone(
                forMouseCocoa: point, screenFrameCocoa: screen, visibleFrameCocoa: screen
            ))
            #expect(zone == .maximized)
            for caption: CGFloat in [34, 0] {
                let target = WindowChromeGeometry.snapAXFrame(
                    for: zone, screenFrameCocoa: screen, visibleFrameCocoa: screen,
                    primaryScreenHeight: primary.height, barHeight: caption, taskbarHeight: 48,
                    safeAreaTopInset: inset
                )
                let outline = WindowChromeGeometry.snapOutlineFrame(
                    forAXWindowFrame: target, primaryScreenHeight: primary.height,
                    screenFrameCocoa: screen, visibleFrameCocoa: screen,
                    safeAreaTopInset: inset, barHeight: caption, taskbarHeight: 48
                )
                #expect(outline.minX == screen.minX + 6)
                #expect(outline.maxX == screen.maxX - 6)
                #expect(outline.minY == screen.minY + 48 + 6)
                #expect(outline.maxY == screen.maxY - (caption == 0 ? inset : 0) - 6)
            }
        }
    }

    @Test("Integrated caption picker and shell keyboard snaps agree for every zone")
    func integratedPicker() {
        let screen = CGRect(x: -2560, y: -100, width: 2560, height: 1440)
        let workArea = CGRect(x: -2560, y: -52, width: 2560, height: 1354)
        for zone in WindowSnapZone.allCases {
            let ax = WindowChromeGeometry.snapAXFrame(
                for: zone, screenFrameCocoa: screen, visibleFrameCocoa: screen,
                primaryScreenHeight: 1000, barHeight: 0, taskbarHeight: 48, safeAreaTopInset: 38
            )
            let frame = WindowChromeGeometry.snapCocoaFrame(for: zone, in: workArea)
            #expect(frame == WindowChromeGeometry.axRectToCocoa(ax, primaryScreenHeight: 1000))
            #expect(workArea.contains(frame))
        }
    }

    @Test("Both upper handles run from just outside the cap down to the native join")
    func handles() {
        let tracking = CGRect(x: bar.minX, y: bar.minY, width: bar.width,
                              height: bar.height + WindowChromeGeometry.nativeTopOverlap)
        for right in [false, true] {
            let expected: WindowChromeGeometry.WindowResizeEdge = right ? .topRight : .topLeft
            for (dx, dy) in [(-3,-3), (0,0), (13,13), (4,17), (4,22), (4,28), (11,32), (10,33), (2,33)] {
                let pt = CGPoint(x: right ? bar.maxX - CGFloat(dx) : bar.minX + CGFloat(dx), y: bar.minY + CGFloat(dy))
                let click = WindowChromeGeometry.windowResizeEdge(
                    atAXPoint: pt, combinedFrameAX: bar.union(window), titleBarHeight: bar.height
                )
                let hover = WindowChromeGeometry.windowResizeEdge(
                    atAXPoint: pt, combinedFrameAX: tracking, titleBarHeight: bar.height, isBottomClipped: true
                )
                #expect(click == expected)
                #expect(hover == click)
            }
        }
    }

    @Test("A resize changes both dimensions with the far bottom corner fixed")
    func diagonalDrags() {
        for right in [false, true] {
            let point = CGPoint(x: right ? bar.maxX - 3 : bar.minX + 3, y: bar.minY + 22)
            let edge = WindowChromeGeometry.windowResizeEdge(
                atAXPoint: point, combinedFrameAX: bar.union(window), titleBarHeight: bar.height
            )
            guard let edge else { Issue.record("Missing corner handle"); return }
            for (dx, dy) in [(75, 55), (75, -48), (-60, -50), (-90, 55)] {
                let frame = WindowChromeGeometry.resizedWindowAXFrame(
                    startWindowAXFrame: window, edge: edge,
                    deltaAX: CGSize(width: dx, height: dy), minWindowTopAX: bar.height
                )
                #expect(frame.width == window.width + CGFloat(right ? dx : -dx))
                #expect(frame.height == window.height - CGFloat(dy))
                #expect(frame.maxY == window.maxY)
                #expect(right ? frame.minX == window.minX : frame.maxX == window.maxX)
            }
        }
    }

    @Test("Close, icon, center seam, clipped edges and straight sides stay distinct")
    func exclusions() {
        func hit(x: CGFloat, y: CGFloat, leftClipped: Bool = false) -> WindowChromeGeometry.WindowResizeEdge? {
            WindowChromeGeometry.windowResizeEdge(
                atAXPoint: CGPoint(x: x, y: y), combinedFrameAX: bar.union(window),
                titleBarHeight: bar.height, isLeftClipped: leftClipped
            )
        }
        #expect(hit(x: bar.maxX - 21, y: bar.midY) == nil)
        #expect(hit(x: bar.minX + 16, y: bar.midY) == nil)
        #expect(hit(x: bar.midX, y: bar.maxY) == nil)
        #expect(hit(x: bar.minX + 2, y: bar.maxY, leftClipped: true) == nil)
        #expect(hit(x: bar.maxX - 3, y: bar.maxY + 20) == .right)
        #expect(hit(x: bar.minX + 3, y: bar.maxY + 20) == .left)
    }

    @Test("Transparent tracking insets respect adjacent screens")
    func tracking() {
        let screen = CGRect(x: -1600, y: 0, width: 1600, height: 1000)
        let title = CGRect(x: -1600, y: screen.maxY - bar.height, width: 800, height: bar.height)
        let frame = WindowChromeGeometry.resizeTrackingFrame(
            barCocoa: title, screenCocoa: screen, skirtHeight: 24, leftClipped: false, rightClipped: false
        )
        #expect(frame == CGRect(x: -1600, y: 958, width: 804, height: 42))
        #expect(screen.contains(frame))
    }

    @Test("The inactive App Store rim leaves no pixels across Teams", arguments: [1, 2])
    func foregroundClipsRim(scale: Int) throws {
        let panel = CGRect(x: 59, y: 81, width: 1180, height: 34 + 24)
        let teams = CGRect(x: 121, y: 35, width: 1185, height: 525)
        let covered = WindowChromeGeometry.occludedLocalRects(in: panel, occludedBy: [teams])
        let bounds = CGRect(origin: .zero, size: panel.size)
        let visible = WindowChromeGeometry.visibleBarClip(in: bounds, excluding: covered)
        let width = Int(panel.width) * scale
        let context = try #require(CGContext(
            data: nil, width: width, height: Int(panel.height) * scale, bitsPerComponent: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(bounds)
        context.addPath(visible)
        context.clip()
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: panel.width, height: 34 + 1.5))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let rim = 35 * scale * width
        let coveredStart = Int(teams.minX - panel.minX) * scale
        #expect(pixels[rim + coveredStart - 1] > 0)
        #expect((coveredStart..<width).allSatisfy { pixels[rim + $0] == 0 })
    }

    @Test("Overlapping foreground windows never reopen a hole for an inactive bar")
    func multipleForegroundWindows() {
        let visible = WindowChromeGeometry.visibleBarClip(
            in: CGRect(x: 0, y: 0, width: 800, height: 58),
            excluding: [
                CGRect(x: 100, y: 0, width: 420, height: 58),
                CGRect(x: 460, y: 18, width: 340, height: 40)
            ]
        )
        #expect(!visible.contains(CGPoint(x: 475, y: 35.25)))
        #expect(!visible.contains(CGPoint(x: 795, y: 46)))
        #expect(visible.contains(CGPoint(x: 795, y: 12)))
        #expect(visible.contains(CGPoint(x: 35, y: 35.25)))
    }

    @Test("The bar behind the foreground remains visible at both curved corners")
    func translucentCorners() {
        let underlying = bar.offsetBy(dx: -35, dy: -12).insetBy(dx: -60, dy: 0)
        let covers = WindowChromeGeometry.opaqueBarRects(bar, radius: 8, roundLeft: true, roundRight: true)
        for x in [bar.minX + 1, bar.maxX - 1] {
            let corner = CGPoint(x: x, y: bar.minY + 1)
            #expect(underlying.contains(corner))
            #expect(!covers.contains { $0.contains(corner) })
        }
        #expect(covers.contains { $0.contains(CGPoint(x: bar.midX, y: bar.minY + 1)) })
        #expect(covers.contains { $0.contains(CGPoint(x: bar.minX + 1, y: bar.midY)) })
        #expect(WindowChromeGeometry.opaqueBarRects(bar, radius: 0, roundLeft: true, roundRight: true) == [bar])
    }
}
