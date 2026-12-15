import CoreGraphics
import Foundation
import Testing
@testable import Win11ShellCore

@Suite("Win11ShellCore Tests")
struct Win11ShellCoreTests {
    @Test("Config round-trip serialization and no external tool exclusions")
    func configRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Win11ShellConfigTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = tempDir.appendingPathComponent("config.json")
        let store = Win11ConfigStore(configURL: url)
        var config = Win11Config.default
        config.taskbarAlignment = .left
        config.taskbarAutoHide = true
        config.showWidgetsButton = false

        try store.save(config)
        let loaded = store.load()
        #expect(loaded == config)
        #expect(!Win11Config.default.showSearchButton)
        #expect(!Win11Config.default.showTaskViewButton)
        #expect(loaded.windowBarExcludedBundleIDs == [
            "com.hackedple.win11shell",
            "com.apple.Spotlight",
            "com.apple.notificationcenterui",
            "com.apple.controlcenter"
        ])
    }

    @Test("AX <-> Cocoa geometry conversion, docked bar placement, and maximized frame")
    func geometryCalculations() {
        let primaryHeight: CGFloat = 982
        let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 944) // 38pt notch safe area at top

        let axWindow = CGRect(x: 100, y: 120, width: 800, height: 600)
        let cocoaWindow = WindowChromeGeometry.axRectToCocoa(axWindow, primaryScreenHeight: primaryHeight)
        #expect(cocoaWindow == CGRect(x: 100, y: 262, width: 800, height: 600))
        #expect(WindowChromeGeometry.cocoaRectToAX(cocoaWindow, primaryScreenHeight: primaryHeight) == axWindow)

        let barFrame = WindowChromeGeometry.dockedBarFrame(
            forAXWindowFrame: axWindow,
            primaryScreenHeight: primaryHeight,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(barFrame == CGRect(x: 100, y: 862, width: 800, height: 28))

        // Fullscreen window hides bar
        let fullscreenAX = CGRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(
            WindowChromeGeometry.dockedBarFrame(
                forAXWindowFrame: fullscreenAX,
                primaryScreenHeight: primaryHeight,
                screenFrameCocoa: screenFrame,
                visibleFrameCocoa: visibleFrame,
                barHeight: 28,
                taskbarHeight: 48
            ) == nil
        )

        // Maximized window reserves 28pt bar under visibleFrame top and 48pt taskbar at bottom
        let maxAX = WindowChromeGeometry.maximizedAXFrame(
            forScreenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        let maxCocoa = WindowChromeGeometry.axRectToCocoa(maxAX, primaryScreenHeight: primaryHeight)
        #expect(maxCocoa.minY == 48)
        #expect(maxCocoa.maxY == CGFloat(944 - 28))
        #expect(maxCocoa.width == 1512)
    }

    @Test("Snap zones reserve 28pt chrome bar and 48pt taskbar across halves, quadrants, and thirds")
    func snapZoneGeometry() {
        let primaryHeight: CGFloat = 982
        let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 944)

        let leftAX = WindowChromeGeometry.snapAXFrame(
            for: .leftHalf,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        let rightAX = WindowChromeGeometry.snapAXFrame(
            for: .rightHalf,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(leftAX.minX == 0)
        #expect(leftAX.width == 756)
        #expect(rightAX.minX == 756)
        #expect(rightAX.width == 756)
        #expect(leftAX.height == CGFloat(944 - 28 - 48))

        let topRightAX = WindowChromeGeometry.snapAXFrame(
            for: .topRight,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        let bottomLeftAX = WindowChromeGeometry.snapAXFrame(
            for: .bottomLeft,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(topRightAX.minY == leftAX.minY)
        #expect(topRightAX.height == leftAX.height / 2)
        #expect(bottomLeftAX.minY == leftAX.minY + leftAX.height / 2)

        let twoThirds = WindowChromeGeometry.snapAXFrame(
            for: .leftTwoThirds,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        let oneThird = WindowChromeGeometry.snapAXFrame(
            for: .rightOneThird,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(twoThirds.width + oneThird.width == 1512)
        #expect(oneThird.maxX == 1512)
    }

    @Test("Window normalization clamps overlapping windows into 28pt/48pt work area and skips clean or fullscreen windows")
    func windowNormalization() {
        let primaryHeight: CGFloat = 982
        let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 944)

        // Window extending into top bar and bottom taskbar
        let overlappingCocoa = CGRect(x: 80, y: 10, width: 900, height: 930)
        let overlappingAX = WindowChromeGeometry.cocoaRectToAX(overlappingCocoa, primaryScreenHeight: primaryHeight)
        let clampedAX = WindowChromeGeometry.normalizedAXFrame(
            forAXWindowFrame: overlappingAX,
            screenFrameCocoa: screenFrame,
            visibleFrameCocoa: visibleFrame,
            primaryScreenHeight: primaryHeight,
            barHeight: 28,
            taskbarHeight: 48
        )
        let clampedCocoa = clampedAX.map { WindowChromeGeometry.axRectToCocoa($0, primaryScreenHeight: primaryHeight) }
        #expect(clampedCocoa != nil)
        #expect(clampedCocoa!.minY >= 48)
        #expect(clampedCocoa!.maxY <= CGFloat(944 - 28))

        // Already clean window returns nil
        let cleanCocoa = CGRect(x: 100, y: 120, width: 800, height: 600)
        let cleanAX = WindowChromeGeometry.cocoaRectToAX(cleanCocoa, primaryScreenHeight: primaryHeight)
        #expect(
            WindowChromeGeometry.normalizedAXFrame(
                forAXWindowFrame: cleanAX,
                screenFrameCocoa: screenFrame,
                visibleFrameCocoa: visibleFrame,
                primaryScreenHeight: primaryHeight,
                barHeight: 28,
                taskbarHeight: 48
            ) == nil
        )

        // Fullscreen window returns nil
        let fullscreenAX = CGRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(
            WindowChromeGeometry.normalizedAXFrame(
                forAXWindowFrame: fullscreenAX,
                screenFrameCocoa: screenFrame,
                visibleFrameCocoa: visibleFrame,
                primaryScreenHeight: primaryHeight,
                barHeight: 28,
                taskbarHeight: 48
            ) == nil
        )
    }

    @Test("Drag-to-edge and corner snap zone detection")
    func dragSnapZones() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)

        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 4, y: 500), screenFrameCocoa: screen, visibleFrameCocoa: visible) == .leftHalf)
        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 1508, y: 500), screenFrameCocoa: screen, visibleFrameCocoa: visible) == .rightHalf)
        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 750, y: 940), screenFrameCocoa: screen, visibleFrameCocoa: visible) == .maximized)
        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 5, y: 940), screenFrameCocoa: screen, visibleFrameCocoa: visible) == .topLeft)
        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 1508, y: 940), screenFrameCocoa: screen, visibleFrameCocoa: visible) == .topRight)
        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 5, y: 20), screenFrameCocoa: screen, visibleFrameCocoa: visible) == .bottomLeft)
        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 1508, y: 20), screenFrameCocoa: screen, visibleFrameCocoa: visible) == .bottomRight)
        #expect(WindowChromeGeometry.dragSnapZone(forMouseCocoa: CGPoint(x: 750, y: 500), screenFrameCocoa: screen, visibleFrameCocoa: visible) == nil)
    }

    @Test("WindowClosePolicy quits on last window except keep-alive apps")
    func closePolicy() {
        let keepAlive: Set<String> = ["com.microsoft.Outlook", "com.apple.finder"]
        #expect(WindowClosePolicy.decide(bundleID: "com.google.Chrome", standardWindowCount: 2, keepAliveBundleIDs: keepAlive) == .closeWindow)
        #expect(WindowClosePolicy.decide(bundleID: "com.google.Chrome", standardWindowCount: 1, keepAliveBundleIDs: keepAlive) == .quitApp)
        #expect(WindowClosePolicy.decide(bundleID: "com.microsoft.Outlook", standardWindowCount: 1, keepAliveBundleIDs: keepAlive) == .hideApp)
    }

    @Test("AppCatalog hides Finder and ranks prefix matches first")
    func appCatalogSearch() {
        let sample = [
            InstalledAppEntry(bundleID: "com.apple.finder", name: "Finder", url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")),
            InstalledAppEntry(bundleID: "com.apple.Safari", name: "Safari", url: URL(fileURLWithPath: "/Applications/Safari.app")),
            InstalledAppEntry(bundleID: "com.hackedple.fileexplorer", name: "File Explorer", url: URL(fileURLWithPath: "/Applications/FileExplorer.app")),
            InstalledAppEntry(bundleID: "com.foo.myfiles", name: "My Files", url: URL(fileURLWithPath: "/Applications/MyFiles.app"))
        ]

        let all = AppCatalog.filterApps(sample, query: "", hideFinder: true)
        #expect(!all.contains { $0.bundleID == "com.apple.finder" })
        #expect(all.count == 3)

        let queryMatches = AppCatalog.filterApps(sample, query: "file", hideFinder: true)
        #expect(queryMatches.map(\.name) == ["File Explorer", "My Files"])
    }

    @Test("Native titlebar band detection preserves 4pt resize borders, covers unified 52pt toolbars, and excludes client content")
    func nativeTitlebarBandDetection() {
        let winFrame = CGRect(x: 100, y: 120, width: 800, height: 600)

        // Resize borders (outer 4pt top/left/right) must pass through
        #expect(!WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 400, y: 122), windowAXFrame: winFrame))
        #expect(!WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 102, y: 138), windowAXFrame: winFrame))
        #expect(!WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 897, y: 138), windowAXFrame: winFrame))

        // Interior native titlebar band (including ~52pt unified Tahoe toolbar) returns true
        #expect(WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 400, y: 138), windowAXFrame: winFrame))
        #expect(WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 120, y: 138), windowAXFrame: winFrame))
        #expect(WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 400, y: 170), windowAXFrame: winFrame))

        // Below unified titlebar (client content) and outside window return false
        #expect(!WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 400, y: 185), windowAXFrame: winFrame))
        #expect(!WindowChromeGeometry.isInNativeTitlebarBand(axPoint: CGPoint(x: 50, y: 138), windowAXFrame: winFrame))

        // Estimated height from traffic lights (52pt default for unified toolbars when unknown)
        #expect(WindowChromeGeometry.estimatedNativeTitlebarHeight(trafficLightRelativeRect: nil) == 52)
        #expect(WindowChromeGeometry.estimatedNativeTitlebarHeight(trafficLightRelativeRect: CGRect(x: 8, y: 8, width: 62, height: 22)) == 50)
        #expect(WindowChromeGeometry.estimatedNativeTitlebarHeight(trafficLightRelativeRect: CGRect(x: 8, y: 4, width: 60, height: 14)) == 44)
        #expect(WindowChromeGeometry.estimatedNativeTitlebarHeight(trafficLightRelativeRect: CGRect(x: 8, y: 16, width: 62, height: 22)) == 58)
        #expect(WindowChromeGeometry.estimatedNativeTitlebarHeight(trafficLightRelativeRect: CGRect(x: 8, y: 20, width: 60, height: 30)) == 60)
    }

    @Test("Titlebar Accessibility element classification distinguishes traffic lights, controls, and drag surfaces")
    func titlebarElementClassification() {
        for subrole in ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"] {
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: "AXButton", subrole: subrole, actions: ["AXPress"])
                    == .trafficLight
            )
        }

        for role in [
            "AXButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton",
            "AXTextField", "AXSearchField", "AXComboBox", "AXTab", "AXLink",
            "AXDisclosureTriangle", "AXMenuItem", "AXMenuBarItem", "AXSegmentedControl",
            "AXSlider", "AXIncrementor", "AXColorWell"
        ] {
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: ["AXPress"])
                    == .interactiveControl
            )
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: [])
                    == .interactiveControl
            )
        }

        // Custom clickable Electron/web group control
        #expect(
            WindowChromeGeometry.classifyTitlebarElement(role: "AXGroup", subrole: nil, actions: ["AXPress"])
                == .interactiveControl
        )

        // Nested Chromium/Electron tab-strip containers classify as ambiguousContainer so clicks reach tabs while dragGuard blocks real window drags
        for role in ["AXGroup", "AXWebArea", "AXTabGroup"] {
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: ["AXShowMenu"])
                    == .ambiguousContainer
            )
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: [])
                    == .ambiguousContainer
            )
        }
        for role in ["AXWebArea", "AXTabGroup"] {
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: ["AXPress"])
                    == .ambiguousContainer
            )
        }

        // Nil role and nil subrole without actions also classifies as ambiguousContainer
        #expect(
            WindowChromeGeometry.classifyTitlebarElement(role: nil, subrole: nil, actions: [])
                == .ambiguousContainer
        )

        // Confirmed bare native titlebar surfaces stay fail-closed dragSurface
        for role in ["AXWindow", "AXToolbar", "AXSplitGroup", "AXScrollArea", "AXMenuBar", "AXApplication", "AXStaticText"] {
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: ["AXShowMenu"])
                    == .dragSurface
            )
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: [])
                    == .dragSurface
            )
        }

        for role in ["AXWindow", "AXToolbar", "AXSplitGroup", "AXScrollArea", "AXMenuBar", "AXApplication"] {
            #expect(
                WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: nil, actions: ["AXPress"])
                    == .dragSurface
            )
        }
    }

    @Test("Notch bezel frame covers top safe area band on notched displays and returns nil otherwise")
    func notchBezelFrameGeometry() {
        let notchedScreen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let bezel = WindowChromeGeometry.notchBezelFrameCocoa(
            screenFrameCocoa: notchedScreen,
            safeAreaTopInset: 38
        )
        #expect(bezel == CGRect(x: 0, y: 1130, width: 1800, height: 39))

        let standardScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(WindowChromeGeometry.notchBezelFrameCocoa(screenFrameCocoa: standardScreen, safeAreaTopInset: 0) == nil)
    }

    @Test("Auto-normalization catches native zoom and bottom-clipped maximized windows while leaving floating windows")
    func autoNormalizationFocusedCheck() {
        let primaryH: CGFloat = 1169
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let visible = CGRect(x: 0, y: 0, width: 1800, height: 1131)

        // Native macOS Zoom (0, 38, 1800, 1131) extends into top chrome bar and bottom taskbar
        #expect(WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
            axFrame: CGRect(x: 0, y: 38, width: 1800, height: 1131),
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48
        ))

        // Bottom-clipped maximized window (0, 66, 1800, 1103) extends behind taskbar
        #expect(WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
            axFrame: CGRect(x: 0, y: 66, width: 1800, height: 1103),
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48
        ))

        // Clean Win11 maximized window (0, 66, 1800, 1055) does not trigger normalization
        #expect(!WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
            axFrame: CGRect(x: 0, y: 66, width: 1800, height: 1055),
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48
        ))

        // Small floating window positioned partially near bottom taskbar stays untouched
        #expect(!WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
            axFrame: CGRect(x: 200, y: 650, width: 700, height: 500),
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48
        ))
    }

    @Test("Notch-integrated maximize and dockedBarLayout split cleanly around the 220pt hardware notch with zero top gap")
    func notchIntegratedMaximizeAndLayout() {
        let primaryH: CGFloat = 1169
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let visible = CGRect(x: 0, y: 0, width: 1800, height: 1131)

        let maxNotchedAX = WindowChromeGeometry.maximizedAXFrame(
            forScreenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 38
        )
        #expect(maxNotchedAX == CGRect(x: 0, y: 38, width: 1800, height: 1083))

        let notchedLayout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: maxNotchedAX,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            safeAreaTopInset: 38,
            auxiliaryTopLeftWidth: 790,
            auxiliaryTopRightWidth: 790,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(notchedLayout == DockedBarLayout(
            frameCocoa: CGRect(x: 0, y: 1130, width: 1800, height: 39),
            isNotchDocked: true,
            leftNotchWidth: 790,
            notchWidth: 220,
            rightNotchWidth: 790
        ))

        let floatingAX = CGRect(x: 200, y: 180, width: 1000, height: 600)
        let floatingLayout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: floatingAX,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            safeAreaTopInset: 38,
            auxiliaryTopLeftWidth: 790,
            auxiliaryTopRightWidth: 790,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(floatingLayout != nil)
        #expect(floatingLayout?.isNotchDocked == false)
        #expect(floatingLayout?.frameCocoa == CGRect(x: 200, y: 989, width: 1000, height: 28))

        #expect(!WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
            axFrame: maxNotchedAX,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 38
        ))
        #expect(WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
            axFrame: CGRect(x: 0, y: 38, width: 1800, height: 1131),
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 38
        ))
        let normalizedNotched = WindowChromeGeometry.normalizedAXFrame(
            forAXWindowFrame: CGRect(x: 0, y: 38, width: 1800, height: 1131),
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 38
        )
        #expect(normalizedNotched == maxNotchedAX)
    }

    @Test("Only windows aligned with the display's top and both sides use the notch")
    func notchDockingRequiresAlignment() throws {
        let primaryH: CGFloat = 1169
        let screen = CGRect(x: -1512, y: 300, width: 1512, height: 982)
        let visible = CGRect(x: -1512, y: 300, width: 1512, height: 944)
        let maximized = CGRect(x: screen.minX, y: primaryH - visible.maxY, width: screen.width, height: 896)

        func layout(_ window: CGRect) -> DockedBarLayout? {
            WindowChromeGeometry.dockedBarLayout(
                forAXWindowFrame: window, primaryScreenHeight: primaryH,
                screenFrameCocoa: screen, visibleFrameCocoa: visible,
                safeAreaTopInset: 38, auxiliaryTopLeftWidth: 646, auxiliaryTopRightWidth: 646,
                barHeight: 28, taskbarHeight: 48
            )
        }

        #expect(layout(maximized)?.isNotchDocked == true)
        // A display change can report the whole screen as visible and stale auxiliary widths.
        let refreshed = WindowChromeGeometry.maximizedAXFrame(
            forScreenFrameCocoa: screen, visibleFrameCocoa: screen,
            primaryScreenHeight: primaryH, barHeight: 28, taskbarHeight: 48, safeAreaTopInset: 38
        )
        #expect(refreshed == maximized)
        let bezel = try #require(WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: refreshed, primaryScreenHeight: primaryH,
            screenFrameCocoa: screen, visibleFrameCocoa: screen,
            safeAreaTopInset: 38, auxiliaryTopLeftWidth: 790, auxiliaryTopRightWidth: 790,
            barHeight: 28, taskbarHeight: 48
        ))
        #expect(bezel.isNotchDocked)
        #expect(bezel.leftNotchWidth + bezel.notchWidth + bezel.rightNotchWidth == screen.width)

        for window in [
            maximized.offsetBy(dx: -140, dy: 0),
            maximized.offsetBy(dx: 140, dy: 0),
            maximized.insetBy(dx: -200, dy: 0),
            maximized.offsetBy(dx: 0, dy: 9)
        ] {
            let bar = try #require(layout(window))
            #expect(!bar.isNotchDocked)
            #expect(bar.frameCocoa.minX == max(window.minX, screen.minX))
            #expect(bar.frameCocoa.maxX == min(window.maxX, screen.maxX))
            #expect(WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
                axFrame: window, screenFrameCocoa: screen, visibleFrameCocoa: visible,
                primaryScreenHeight: primaryH, barHeight: 28, taskbarHeight: 48, safeAreaTopInset: 38
            ))
            let normalized = try #require(WindowChromeGeometry.normalizedAXFrame(
                forAXWindowFrame: window, screenFrameCocoa: screen, visibleFrameCocoa: visible,
                primaryScreenHeight: primaryH, barHeight: 28, taskbarHeight: 48, safeAreaTopInset: 38
            ))
            #expect(normalized.minY == maximized.minY + 28)
            #expect(layout(normalized)?.frameCocoa.minY == primaryH - normalized.minY)
        }
    }

    @Test("Screen-sized windows keep their controls when displaced from the display")
    func offsetScreenSizedWindows() {
        let screen = CGRect(x: 1512, y: -100, width: 1920, height: 1080)
        let primaryH: CGFloat = 982
        #expect(WindowChromeGeometry.isFullscreenWindow(screen, on: screen))
        for window in [screen.offsetBy(dx: 160, dy: 0), screen.offsetBy(dx: 0, dy: -50)] {
            #expect(!WindowChromeGeometry.isFullscreenWindow(window, on: screen))
            let axWindow = WindowChromeGeometry.cocoaRectToAX(window, primaryScreenHeight: primaryH)
            let bar = WindowChromeGeometry.dockedBarFrame(
                forAXWindowFrame: axWindow, primaryScreenHeight: primaryH,
                screenFrameCocoa: screen, visibleFrameCocoa: screen, barHeight: 28, taskbarHeight: 48
            )
            #expect(bar?.width == window.intersection(screen).width)
            #expect(WindowChromeGeometry.normalizedAXFrame(
                forAXWindowFrame: axWindow, screenFrameCocoa: screen, visibleFrameCocoa: screen,
                primaryScreenHeight: primaryH, barHeight: 28, taskbarHeight: 48
            ) != nil)
        }
    }

    @Test("Rendered floating bar panel expands downward for corner skirts when flush above window")
    func renderedBarPanelSkirtGeometry() {
        let primaryH: CGFloat = 1169
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let visible = CGRect(x: 0, y: 0, width: 1800, height: 1131)

        // Floating window: bar is flush atop window -> panel expands 20pt downward into window top corners
        let floatingAX = CGRect(x: 200, y: 180, width: 1000, height: 600)
        let floatingCocoa = WindowChromeGeometry.axRectToCocoa(floatingAX, primaryScreenHeight: primaryH)
        let floatingLayout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: floatingAX,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            safeAreaTopInset: 38,
            auxiliaryTopLeftWidth: 790,
            auxiliaryTopRightWidth: 790,
            barHeight: 28,
            taskbarHeight: 48
        )!
        let floatingRendered = WindowChromeGeometry.renderedBarPanelFrame(
            for: floatingLayout,
            windowCocoaFrame: floatingCocoa,
            skirtHeight: 20
        )
        #expect(floatingRendered.effectiveSkirtHeight == 20)
        #expect(floatingRendered.panelFrameCocoa.maxY == floatingLayout.frameCocoa.maxY)
        #expect(floatingRendered.panelFrameCocoa.minY == floatingLayout.frameCocoa.minY - 20)
        #expect(floatingRendered.panelFrameCocoa.height == 48)

        // Notch-docked window -> effectiveSkirtHeight == 0, frame unchanged
        let maxNotchedAX = WindowChromeGeometry.maximizedAXFrame(
            forScreenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 38
        )
        let maxCocoa = WindowChromeGeometry.axRectToCocoa(maxNotchedAX, primaryScreenHeight: primaryH)
        let notchedLayout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: maxNotchedAX,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            safeAreaTopInset: 38,
            auxiliaryTopLeftWidth: 790,
            auxiliaryTopRightWidth: 790,
            barHeight: 28,
            taskbarHeight: 48
        )!
        let notchedRendered = WindowChromeGeometry.renderedBarPanelFrame(
            for: notchedLayout,
            windowCocoaFrame: maxCocoa,
            skirtHeight: 20
        )
        #expect(notchedRendered.effectiveSkirtHeight == 0)
        #expect(notchedRendered.panelFrameCocoa == notchedLayout.frameCocoa)

        // Detached/clamped floating bar away from window top -> effectiveSkirtHeight == 0
        let clippedTopAX = CGRect(x: 200, y: 10, width: 1000, height: 600)
        let clippedTopCocoa = WindowChromeGeometry.axRectToCocoa(clippedTopAX, primaryScreenHeight: primaryH)
        let detachedLayout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: clippedTopAX,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: CGRect(x: 0, y: 0, width: 1800, height: 1169),
            safeAreaTopInset: 0,
            auxiliaryTopLeftWidth: 0,
            auxiliaryTopRightWidth: 0,
            barHeight: 28,
            taskbarHeight: 48
        )!
        let detachedRendered = WindowChromeGeometry.renderedBarPanelFrame(
            for: detachedLayout,
            windowCocoaFrame: clippedTopCocoa,
            skirtHeight: 20
        )
        #expect(detachedRendered.effectiveSkirtHeight == 0)
        #expect(detachedRendered.panelFrameCocoa == detachedLayout.frameCocoa)
    }

    @Test("dockedBarFrame clips cleanly to visible window edges without overhanging when off-screen")
    func dockedBarFrameOffscreenClipping() {
        let primaryH: CGFloat = 1169
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let visible = CGRect(x: 0, y: 0, width: 1800, height: 1131)

        // Window extends 130pt off the left edge (x = -130, width = 1800 -> visible right edge at 1670)
        let leftOffscreenAX = CGRect(x: -130, y: 120, width: 1800, height: 800)
        let leftClippedBar = WindowChromeGeometry.dockedBarFrame(
            forAXWindowFrame: leftOffscreenAX,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(leftClippedBar == CGRect(x: 0, y: 1049, width: 1670, height: 28))
        #expect(leftClippedBar?.maxX == 1670)

        // Window extends past right edge (x = 1200, width = 1000 -> visible 1200..1800)
        let rightOffscreenAX = CGRect(x: 1200, y: 120, width: 1000, height: 800)
        let rightClippedBar = WindowChromeGeometry.dockedBarFrame(
            forAXWindowFrame: rightOffscreenAX,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(rightClippedBar == CGRect(x: 1200, y: 1049, width: 600, height: 28))

        // Neither side may extend a thin visible sliver into an unrelated window's space.
        for window in [
            CGRect(x: -1650, y: 120, width: 1800, height: 800),
            CGRect(x: 1650, y: 120, width: 1800, height: 800),
            CGRect(x: 2000, y: 120, width: 1800, height: 800),
            CGRect(x: 100, y: 1200, width: 800, height: 600)
        ] {
            #expect(WindowChromeGeometry.dockedBarFrame(
                forAXWindowFrame: window,
                primaryScreenHeight: primaryH,
                screenFrameCocoa: screen,
                visibleFrameCocoa: visible,
                barHeight: 28,
                taskbarHeight: 48
            ) == nil)
        }
    }

    @Test("occludedLocalRects maps occluding windows into top-left local bar coordinates")
    func occludedLocalRectsMapping() {
        let barAX = CGRect(x: 200, y: 100, width: 800, height: 28)

        // Non-intersecting and edge-touching occluders yield empty
        #expect(WindowChromeGeometry.occludedLocalRects(
            in: barAX,
            occludedBy: [
                CGRect(x: 0, y: 0, width: 200, height: 200),
                CGRect(x: 200, y: 128, width: 800, height: 500)
            ]
        ).isEmpty)

        // Partial overlaps produce exact top-left local rects
        let occ1 = CGRect(x: 150, y: 80, width: 250, height: 40) // overlaps x: 200..400, y: 100..120
        let occ2 = CGRect(x: 700, y: 110, width: 400, height: 100) // overlaps x: 700..1000, y: 110..128
        let locals = WindowChromeGeometry.occludedLocalRects(in: barAX, occludedBy: [occ1, occ2])
        #expect(locals == [
            CGRect(x: 0, y: 0, width: 200, height: 20),
            CGRect(x: 500, y: 10, width: 300, height: 18)
        ])
    }

    @Test("isFullyOccluded detects exact multi-window coverage vs tiny uncovered gaps")
    func fullOcclusionSweepCheck() {
        let barAX = CGRect(x: 100, y: 200, width: 800, height: 28)

        // Single partial occluder
        #expect(!WindowChromeGeometry.isFullyOccluded(
            barAX,
            occludedBy: [CGRect(x: 100, y: 200, width: 799, height: 28)]
        ))

        // Side-by-side split coverage across two front windows
        #expect(WindowChromeGeometry.isFullyOccluded(
            barAX,
            occludedBy: [
                CGRect(x: 50, y: 150, width: 450, height: 200),
                CGRect(x: 500, y: 180, width: 500, height: 100)
            ]
        ))

        // Vertical split coverage (top half + bottom half)
        #expect(WindowChromeGeometry.isFullyOccluded(
            barAX,
            occludedBy: [
                CGRect(x: 100, y: 200, width: 800, height: 14),
                CGRect(x: 100, y: 214, width: 800, height: 14)
            ]
        ))

        // Overlapping quadrants leaving a 2pt gap in the middle
        #expect(!WindowChromeGeometry.isFullyOccluded(
            barAX,
            occludedBy: [
                CGRect(x: 100, y: 200, width: 399, height: 28),
                CGRect(x: 501, y: 200, width: 399, height: 28),
                CGRect(x: 400, y: 200, width: 200, height: 12),
                CGRect(x: 400, y: 214, width: 200, height: 14)
            ]
        ))

        // Filling that 2pt gap completes full occlusion
        #expect(WindowChromeGeometry.isFullyOccluded(
            barAX,
            occludedBy: [
                CGRect(x: 100, y: 200, width: 399, height: 28),
                CGRect(x: 501, y: 200, width: 399, height: 28),
                CGRect(x: 400, y: 200, width: 200, height: 14),
                CGRect(x: 400, y: 214, width: 200, height: 14)
            ]
        ))
    }

    @Test("chromeBarResizeEdge hit-tests outer borders, corners, interior controls, and clipped edges")
    func chromeBarResizeEdgeHitTesting() {
        let size = CGSize(width: 800, height: 28)

        // 10x10 top corners
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 0, y: 0), barSize: size) == .topLeft)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 9, y: 9), barSize: size) == .topLeft)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 790, y: 8), barSize: size) == .topRight)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 800, y: 0), barSize: size) == .topRight)

        // Outer 5pt borders
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 400, y: 3), barSize: size) == .top)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 4, y: 18), barSize: size) == .left)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 796, y: 22), barSize: size) == .right)

        // Interior points and out-of-bounds return nil
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 15, y: 6), barSize: size) == nil)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 400, y: 14), barSize: size) == nil)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 794, y: 18), barSize: size) == nil)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: -1, y: 10), barSize: size) == nil)

        // Clipped edges suppress corresponding resize edge/corner
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 2, y: 2), barSize: size, isLeftClipped: true) == .top)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 2, y: 18), barSize: size, isLeftClipped: true) == nil)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 798, y: 2), barSize: size, isRightClipped: true) == .top)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 798, y: 18), barSize: size, isRightClipped: true) == nil)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 400, y: 2), barSize: size, isTopClipped: true) == nil)
        #expect(WindowChromeGeometry.chromeBarResizeEdge(atLocalPoint: CGPoint(x: 2, y: 2), barSize: size, isTopClipped: true) == .left)
    }

    @Test("resizedWindowAXFrame resizes from each edge while enforcing minSize and minWindowTopAX")
    func resizedWindowAXFrameClamping() {
        let start = CGRect(x: 200, y: 180, width: 800, height: 600)
        let minTop: CGFloat = 66

        // Left resize keeps maxX (1000) fixed and clamps at minSize.width (260)
        let leftGrow = WindowChromeGeometry.resizedWindowAXFrame(
            startWindowAXFrame: start,
            edge: .left,
            deltaAX: CGSize(width: -50, height: 40),
            minWindowTopAX: minTop
        )
        #expect(leftGrow == CGRect(x: 150, y: 180, width: 850, height: 600))

        let leftClamped = WindowChromeGeometry.resizedWindowAXFrame(
            startWindowAXFrame: start,
            edge: .left,
            deltaAX: CGSize(width: 700, height: 0),
            minWindowTopAX: minTop
        )
        #expect(leftClamped == CGRect(x: 740, y: 180, width: 260, height: 600))

        // Right resize keeps minX (200) fixed
        let rightShrinkClamped = WindowChromeGeometry.resizedWindowAXFrame(
            startWindowAXFrame: start,
            edge: .right,
            deltaAX: CGSize(width: -700, height: 0),
            minWindowTopAX: minTop
        )
        #expect(rightShrinkClamped == CGRect(x: 200, y: 180, width: 260, height: 600))

        // Top resize keeps maxY (780) fixed and clamps both above minWindowTopAX and below minHeight
        let topGrowClamped = WindowChromeGeometry.resizedWindowAXFrame(
            startWindowAXFrame: start,
            edge: .top,
            deltaAX: CGSize(width: 0, height: -200),
            minWindowTopAX: minTop
        )
        #expect(topGrowClamped == CGRect(x: 200, y: 66, width: 800, height: 714))

        let topShrinkClamped = WindowChromeGeometry.resizedWindowAXFrame(
            startWindowAXFrame: start,
            edge: .top,
            deltaAX: CGSize(width: 0, height: 550),
            minWindowTopAX: minTop
        )
        #expect(topShrinkClamped == CGRect(x: 200, y: 620, width: 800, height: 160))

        // Top-right corner moves top and right together
        let topRight = WindowChromeGeometry.resizedWindowAXFrame(
            startWindowAXFrame: start,
            edge: .topRight,
            deltaAX: CGSize(width: 120, height: -30),
            minWindowTopAX: minTop
        )
        #expect(topRight == CGRect(x: 200, y: 150, width: 920, height: 630))
    }

    @Test("Floating windows touching the notch keep their attached chrome bar and non-maximized snaps reserve barHeight")
    func floatingWindowNotchAndSnapBarReservation() {
        let primaryH: CGFloat = 982
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 950) // 32pt notch safe area

        // Narrow floating window (e.g. Chrome) touching notch top (y = 32)
        let floatingAtNotch = CGRect(x: 238, y: 32, width: 973, height: 902)
        let layout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: floatingAtNotch,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            safeAreaTopInset: 32,
            auxiliaryTopLeftWidth: 663.5,
            auxiliaryTopRightWidth: 663.5,
            barHeight: 28,
            taskbarHeight: 48
        )
        #expect(layout?.isNotchDocked == false)
        #expect(layout?.frameCocoa == CGRect(x: 238, y: 922, width: 973, height: 28))

        #expect(WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
            axFrame: floatingAtNotch,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 32
        ))

        let normalizedFloating = WindowChromeGeometry.normalizedAXFrame(
            forAXWindowFrame: floatingAtNotch,
            screenFrameCocoa: screen,
            visibleFrameCocoa: visible,
            primaryScreenHeight: primaryH,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 32
        )
        #expect(normalizedFloating?.minY == 60) // 32 + 28
        #expect(normalizedFloating?.minX == 238)
        #expect(normalizedFloating?.width == 973)

        // Side-snapped zones reserve 28pt bar below notch while maximized docks flush at 38
        let maxSnap = WindowChromeGeometry.snapAXFrame(
            for: .maximized,
            screenFrameCocoa: CGRect(x: 0, y: 0, width: 1800, height: 1169),
            visibleFrameCocoa: CGRect(x: 0, y: 0, width: 1800, height: 1131),
            primaryScreenHeight: 1169,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 38
        )
        #expect(maxSnap.minY == 38)

        let leftSnap = WindowChromeGeometry.snapAXFrame(
            for: .leftHalf,
            screenFrameCocoa: CGRect(x: 0, y: 0, width: 1800, height: 1169),
            visibleFrameCocoa: CGRect(x: 0, y: 0, width: 1800, height: 1131),
            primaryScreenHeight: 1169,
            barHeight: 28,
            taskbarHeight: 48,
            safeAreaTopInset: 38
        )
        #expect(leftSnap.minY == 66) // 38 + 28
    }

    @Test("Dynamic menu folding adapts to narrow popup windows and notch halves without overflow")
    func dynamicMenuFolding() {
        let chromeMenus = ["Chrome", "File", "Edit", "View", "History", "Bookmarks", "Profiles", "Tab", "Window", "Help"]

        // Wide window keeps full 7 visible items
        #expect(WindowChromeGeometry.visibleMenuCount(forMenuTitles: chromeMenus, barWidth: 1277) == 7)

        // Narrow Chrome OAuth popup (~500pt wide) folds excess menus into overflow while preserving title + captions
        let popupVisible = WindowChromeGeometry.visibleMenuCount(forMenuTitles: chromeMenus, barWidth: 500)
        #expect(popupVisible >= 3 && popupVisible < 7)

        // Very narrow window folds all menus into overflow button
        #expect(WindowChromeGeometry.visibleMenuCount(forMenuTitles: chromeMenus, barWidth: 240) == 0)

        // Notch-docked left half has no caption buttons on the left side
        let notchVisible = WindowChromeGeometry.visibleMenuCount(
            forMenuTitles: chromeMenus,
            barWidth: 663.5,
            maxVisibleMenus: 6,
            leadingReservedWidth: 27,
            trailingReservedWidth: 0,
            minTitleWidth: 56
        )
        #expect(notchVisible == 6)

        // Short menu list fits completely without reserving overflow button width
        let shortMenus = ["App", "File", "Edit"]
        #expect(WindowChromeGeometry.visibleMenuCount(forMenuTitles: shortMenus, barWidth: 420) == 3)
    }

    @Test("Traffic light relative rect validation accepts standard titlebar offsets and rejects bogus offsets")
    func trafficLightRelativeRectValidation() {
        let popupSize = CGSize(width: 500, height: 650)
        #expect(WindowChromeGeometry.isValidTrafficLightRelativeRect(
            CGRect(x: 6, y: 7, width: 64, height: 22),
            forWindowSize: popupSize
        ))
        // A dialog can expose just the close button.
        #expect(WindowChromeGeometry.isValidTrafficLightRelativeRect(
            CGRect(x: 6, y: 7, width: 16, height: 18),
            forWindowSize: popupSize
        ))

        // Bogus origin shifted outside top-left titlebar band
        #expect(!WindowChromeGeometry.isValidTrafficLightRelativeRect(
            CGRect(x: 120, y: 7, width: 64, height: 22),
            forWindowSize: popupSize
        ))
        #expect(!WindowChromeGeometry.isValidTrafficLightRelativeRect(
            CGRect(x: 6, y: 90, width: 64, height: 22),
            forWindowSize: popupSize
        ))

        // Bogus tiny or oversized bounds
        #expect(!WindowChromeGeometry.isValidTrafficLightRelativeRect(
            CGRect(x: 6, y: 7, width: 12, height: 22),
            forWindowSize: popupSize
        ))
        #expect(!WindowChromeGeometry.isValidTrafficLightRelativeRect(
            CGRect(x: 6, y: 7, width: 150, height: 22),
            forWindowSize: popupSize
        ))
    }

    @Test("combinedWindowAndBarAXFrame returns the union of window and chrome bar AX rects")
    func combinedWindowAndBarAXFrameUnion() {
        let winAX = CGRect(x: 200, y: 180, width: 800, height: 600)
        let barAX = CGRect(x: 200, y: 152, width: 800, height: 28)
        let combined = WindowChromeGeometry.combinedWindowAndBarAXFrame(
            windowAXFrame: winAX,
            barAXFrame: barAX
        )
        #expect(combined == CGRect(x: 200, y: 152, width: 800, height: 628))

        // Detached/clamped bar (e.g. notch-docked wider than window) still unions cleanly
        let wideBarAX = CGRect(x: 0, y: 0, width: 1800, height: 39)
        let maximizedWinAX = CGRect(x: 0, y: 38, width: 1800, height: 1083)
        #expect(
            WindowChromeGeometry.combinedWindowAndBarAXFrame(
                windowAXFrame: maximizedWinAX,
                barAXFrame: wideBarAX
            ) == CGRect(x: 0, y: 0, width: 1800, height: 1121)
        )
    }

    @Test("windowResizeEdge hit-tests all 8 edges, outsets, corners, excludes interior/seam, and respects clipped flags")
    func windowResizeEdgeHitTesting() {
        let combined = CGRect(x: 200, y: 152, width: 800, height: 628) // bar 152..<180, window 180..<780

        // All 4 straight edges inside 6pt borderThickness
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 155), combinedFrameAX: combined) == .top)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 777), combinedFrameAX: combined) == .bottom)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 203, y: 400), combinedFrameAX: combined) == .left)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 997, y: 400), combinedFrameAX: combined) == .right)

        // Up to 2pt outset outside outer perimeter
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 150), combinedFrameAX: combined) == .top)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 782), combinedFrameAX: combined) == .bottom)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 198, y: 400), combinedFrameAX: combined) == .left)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 1002, y: 400), combinedFrameAX: combined) == .right)

        // Beyond 2pt outset returns nil
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 149), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 783), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 197, y: 400), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 1003, y: 400), combinedFrameAX: combined) == nil)

        // All 4 14pt corner catch zones (including 2pt outset corners)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 198, y: 150), combinedFrameAX: combined) == .topLeft)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 214, y: 166), combinedFrameAX: combined) == .topLeft)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 1002, y: 150), combinedFrameAX: combined) == .topRight)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 986, y: 166), combinedFrameAX: combined) == .topRight)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 198, y: 782), combinedFrameAX: combined) == .bottomLeft)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 214, y: 766), combinedFrameAX: combined) == .bottomLeft)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 1002, y: 782), combinedFrameAX: combined) == .bottomRight)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 986, y: 766), combinedFrameAX: combined) == .bottomRight)

        // Interior points and internal bar-to-window seam (y = 180) must return nil
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 180), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 215, y: 180), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 166), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 400), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 207, y: 400), combinedFrameAX: combined) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 773), combinedFrameAX: combined) == nil)

        // All 4 is*Clipped flags suppress their edge/corner and outset
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 155), combinedFrameAX: combined, isTopClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 150), combinedFrameAX: combined, isTopClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 202, y: 155), combinedFrameAX: combined, isTopClipped: true) == .left)

        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 203, y: 400), combinedFrameAX: combined, isLeftClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 199, y: 400), combinedFrameAX: combined, isLeftClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 203, y: 155), combinedFrameAX: combined, isLeftClipped: true) == .top)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 203, y: 777), combinedFrameAX: combined, isLeftClipped: true) == .bottom)

        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 997, y: 400), combinedFrameAX: combined, isRightClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 1001, y: 400), combinedFrameAX: combined, isRightClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 997, y: 777), combinedFrameAX: combined, isRightClipped: true) == .bottom)

        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 777), combinedFrameAX: combined, isBottomClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 600, y: 781), combinedFrameAX: combined, isBottomClipped: true) == nil)
        #expect(WindowChromeGeometry.windowResizeEdge(atAXPoint: CGPoint(x: 997, y: 777), combinedFrameAX: combined, isBottomClipped: true) == .right)
    }

    @Test("8-edge resizedWindowAXFrame supports bottom corners and clamps minSize, minWindowTopAX, and maxWindowBottomAX")
    func eightEdgeResizedWindowAXFrameClamping() {
        let start = CGRect(x: 200, y: 180, width: 800, height: 600)
        let minTop: CGFloat = 66
        let maxBottom: CGFloat = 900

        // Top, left, right, topLeft, topRight
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .top,
                deltaAX: CGSize(width: 0, height: -200),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 200, y: 66, width: 800, height: 714)
        )
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .left,
                deltaAX: CGSize(width: -40, height: 30),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 160, y: 180, width: 840, height: 600)
        )
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .right,
                deltaAX: CGSize(width: 60, height: -20),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 200, y: 180, width: 860, height: 600)
        )
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .topLeft,
                deltaAX: CGSize(width: 700, height: 550),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 740, y: 620, width: 260, height: 160)
        )
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .topRight,
                deltaAX: CGSize(width: -700, height: -200),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 200, y: 66, width: 260, height: 714)
        )

        // Bottom resize clamps at maxWindowBottomAX and minSize.height without moving top (minY = 180)
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .bottom,
                deltaAX: CGSize(width: 25, height: 250),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 200, y: 180, width: 800, height: 720)
        )
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .bottom,
                deltaAX: CGSize(width: 0, height: -500),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 200, y: 180, width: 800, height: 160)
        )

        // bottomLeft and bottomRight clamp both dimensions and keep top fixed
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .bottomLeft,
                deltaAX: CGSize(width: 650, height: 200),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 740, y: 180, width: 260, height: 720)
        )
        #expect(
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: start,
                edge: .bottomRight,
                deltaAX: CGSize(width: -700, height: -520),
                minWindowTopAX: minTop,
                maxWindowBottomAX: maxBottom
            ) == CGRect(x: 200, y: 180, width: 260, height: 160)
        )
    }
}
