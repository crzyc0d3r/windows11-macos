import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Window captions and native toolbar boundaries")
struct CoveredWindowTests {
    @Test("The caption owns both corners and the native row has no second resize handle",
          arguments: ["com.apple.Terminal", "com.jetbrains.rider", "com.openai.codex"])
    func caption(_ bundle: String) {
        let config = Win11Config.default
        let covered = config.usesExternalBar(for: bundle)
        let width: CGFloat = bundle == "com.apple.Terminal" ? 876 : 1280
        let bar = CGRect(x: 4, y: 4, width: width, height: config.externalBarHeight(for: bundle))
        let window = CGRect(x: 4, y: bar.maxY, width: width, height: 600)
        let bounds = CGRect(x: 0, y: 0, width: width + 8, height: bar.maxY + 8)
        let lights = CGRect(x: 8, y: bundle == "com.apple.Terminal" ? 6 : 14, width: 64, height: 16)
        let cursors = WindowChromeGeometry.captionCursorRects(
            bar: bar, bounds: bounds, leftClipped: false, rightClipped: false
        )
        for x in [0.5, 4.5, 10.5, 17.5, 27.5, bar.midX, bar.maxX - 23,
                  bar.maxX - 13, bar.maxX - 4, bar.maxX - 0.5, bar.maxX + 3] {
            for row in 0..<Int(bounds.height) {
                let point = CGPoint(x: x, y: CGFloat(row) + 0.5)
                let edge = WindowChromeGeometry.windowResizeEdge(
                    atAXPoint: point, combinedFrameAX: bar.union(window), titleBarHeight: bar.height
                )
                let regions = cursors.filter { $0.0.contains(point) }
                #expect(regions.count <= 1)
                #expect(regions.first?.1 == edge)
                if window.contains(point) {
                    #expect(edge == nil)
                    #expect(NativeTitlebar.press(at: point, window: window, covered: covered,
                          replacedHeight: 0, lights: lights, hit: { .interactiveControl }) == .block)
                }
            }
        }
        func press(_ hit: NativeTitlebar.Hit, y: CGFloat, replaced: CGFloat = 0) -> NativeTitlebar.Press {
            NativeTitlebar.press(at: CGPoint(x: window.midX, y: window.minY + y),
                window: window, covered: covered, replacedHeight: replaced, lights: lights, hit: { hit })
        }
        #expect(press(.nativeTitlebarDragSurface, y: lights.midY) == .block)
        #expect(press(.trafficLight, y: lights.midY) == .block)
        #expect(press(.ambiguousContainer, y: lights.midY) == .clickOnly)
        #expect(press(.unknown, y: lights.midY) == .clickOnly)
        #expect(press(.interactiveControl, y: lights.midY) == .passThrough)
        #expect(press(.nativeTitlebarDragSurface, y: 40, replaced: 28) == .passThrough)
        #expect(press(.unknown, y: 70) == .passThrough)
        #expect(NativeTitlebar.press(at: CGPoint(x: window.midX, y: window.minY), window: window,
            covered: false, replacedHeight: 0, lights: lights, hit: { .unknown }) == .passThrough)
    }

    @Test("Only maximized external captions on flat displays occupy the menu band")
    func reservedTop() throws {
        let main = CGRect(x: 0, y: 0, width: 3840, height: 1600)
        let laptop = CGRect(x: -1512, y: 109, width: 1512, height: 982)
        let external = CGRect(x: 3840, y: 557, width: 1800, height: 1169)
        let config = Win11Config.default
        let cases: [(String, CGFloat)] = [
            (config.fileExplorerBundleID, 0), ("com.openai.chat", 0),
            ("com.jetbrains.rider", 28), ("com.apple.Terminal", 34)
        ]
        for screen in [main, laptop, external] {
            let inset: CGFloat = screen == laptop ? 38 : 0
            for menu in [0, 24, 29, 40] {
                var visible = screen
                visible.size.height -= CGFloat(menu)
                let work = MenuBarEdgeGuard.workFrame(screen: screen, visible: visible, safeTop: inset)
                #expect(work.maxY == screen.maxY - max(34, inset, CGFloat(menu)))
                for zoom in WindowSnapZone.allCases {
                    for (bundle, replaced) in cases {
                        let bar = config.externalBarHeight(for: bundle)
                        let caption = WindowChromeGeometry.reservedBarHeight(bar, replacing: replaced)
                        let maximum = WindowChromeGeometry.maximizedCaptionHeight(
                            screen: screen, workFrame: work, safeTop: inset, externalBarHeight: bar
                        )
                        let native = WindowChromeGeometry.snapAXFrame(
                            for: zoom, screenFrameCocoa: screen, visibleFrameCocoa: work,
                            primaryScreenHeight: main.height, barHeight: caption, taskbarHeight: 48,
                            maximizedCaptionHeight: maximum
                        )
                        let nativeTop = main.height - native.minY
                        #expect(nativeTop <= work.maxY)
                        #expect(WindowChromeGeometry.normalizedAXFrame(
                            forAXWindowFrame: native, screenFrameCocoa: screen, visibleFrameCocoa: work,
                            primaryScreenHeight: main.height, barHeight: caption, taskbarHeight: 48,
                            maximizedCaptionHeight: maximum
                        ) == nil)
                        let edge = zoom == .maximized && screen != laptop && bar > 0
                        let top = edge ? screen.maxY : nativeTop + caption
                        if !edge { #expect(top <= work.maxY) }
                        if bar > 0 {
                            let layout = try #require(WindowChromeGeometry.dockedBarLayout(
                                forAXWindowFrame: native, primaryScreenHeight: main.height,
                                screenFrameCocoa: screen, visibleFrameCocoa: work, safeAreaTopInset: 0,
                                auxiliaryTopLeftWidth: 0, auxiliaryTopRightWidth: 0,
                                barHeight: bar, taskbarHeight: 48, replacingTitleHeight: replaced,
                                maximizedCaptionHeight: maximum
                            ))
                            #expect(layout.frameCocoa.maxY == top)
                            if edge {
                                #expect(layout.frameCocoa.minY == nativeTop)
                                #expect(layout.frameCocoa.width == screen.width)
                                #expect(!layout.isNotchDocked)
                            }
                        }
                        let outline = WindowChromeGeometry.snapOutlineFrame(
                            forAXWindowFrame: native, primaryScreenHeight: main.height, screenFrameCocoa: screen,
                            visibleFrameCocoa: work, safeAreaTopInset: 0, barHeight: caption, taskbarHeight: 48,
                            maximizedCaptionHeight: maximum
                        )
                        #expect(outline.maxY == top - 6)
                    }
                }
            }
        }
    }

    @Test("Remove an existing double reservation once without lifting ordinary floating captions")
    func normalizeOldMaximize() {
        let screen = CGRect(x: -1920, y: -227, width: 1920, height: 1080)
        let work = MenuBarEdgeGuard.workFrame(screen: screen, visible: screen, safeTop: 0)
        for reservation: CGFloat in [6, 34] {
            let previous = WindowChromeGeometry.snapAXFrame(
                for: .maximized, screenFrameCocoa: screen, visibleFrameCocoa: work,
                primaryScreenHeight: 1600, barHeight: reservation, taskbarHeight: 48
            )
            let expected = WindowChromeGeometry.snapAXFrame(
                for: .maximized, screenFrameCocoa: screen, visibleFrameCocoa: work,
                primaryScreenHeight: 1600, barHeight: reservation, taskbarHeight: 48, maximizedCaptionHeight: 34
            )
            func normalize(_ frame: CGRect) -> CGRect? {
                WindowChromeGeometry.normalizedAXFrame(
                    forAXWindowFrame: frame, screenFrameCocoa: screen, visibleFrameCocoa: work,
                    primaryScreenHeight: 1600, barHeight: reservation, taskbarHeight: 48, maximizedCaptionHeight: 34
                )
            }
            #expect(WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
                axFrame: previous, screenFrameCocoa: screen, visibleFrameCocoa: work,
                primaryScreenHeight: 1600, barHeight: reservation, taskbarHeight: 48, maximizedCaptionHeight: 34
            ))
            #expect(normalize(previous) == expected)
            #expect(normalize(expected) == nil)
            var intruding = expected
            intruding.origin.y -= 34
            intruding.size.height += 34
            #expect(normalize(intruding) == expected)
            #expect(normalize(previous.insetBy(dx: 100, dy: 0)) == nil)
            var shorter = previous
            shorter.size.height -= 100
            #expect(normalize(shorter) == nil)
        }
    }
}
