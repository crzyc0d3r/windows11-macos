import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Window caption controls")
struct WindowChromeCapabilitiesTests {
    @Test("Only ordinary windows with native Zoom offer maximize")
    func standardWindows() {
        let full = WindowChromeCapabilities(
            closeEnabled: true, minimizeEnabled: true, zoomEnabled: true, fullScreenEnabled: false
        )
        #expect(full == .standard)
        #expect(full.showsAppMenus && !full.isDialog)
        #expect(full.buttons == [.minimize, .maximize, .close])
        #expect(full.captionWidth == 138)

        let fixed = WindowChromeCapabilities(closeEnabled: true, zoomEnabled: true, isResizable: false)
        #expect(fixed.buttons == [.close])
        #expect(WindowChromeCapabilities(isResizable: true).buttons.isEmpty)
        #expect(!WindowChromeCapabilities(subrole: "AXFloatingWindow").showsAppMenus)
        #expect(!WindowChromeCapabilities(subrole: "AXFloatingWindow", zoomEnabled: true).allowsMaximize)
        #expect(!WindowChromeCapabilities(role: nil, zoomEnabled: true).allowsMaximize)
    }

    @Test("Fullscreen and writable size cannot override a missing or disabled Zoom")
    func fullscreenIsNotZoom() {
        for zoom in [nil, false] as [Bool?] {
            let window = WindowChromeCapabilities(
                closeEnabled: true, minimizeEnabled: true, zoomEnabled: zoom,
                fullScreenEnabled: true, isResizable: true
            )
            #expect(window.allowsResize && !window.allowsMaximize)
            #expect(window.buttons == [.minimize, .close])
            #expect(window.captionWidth == 92)
            #expect(window.button(atDistanceFromRight: 55) == .minimize)
            #expect(window.button(atDistanceFromRight: 100) == nil)
        }
    }

    @Test("Single-axis Zoom keeps resize available without showing maximize")
    func limitedSize() {
        let minimum = CGSize(width: 740, height: 460)
        for maximum in [CGSize(width: 740, height: 2000), CGSize(width: 1700, height: 460)] {
            let window = WindowChromeCapabilities(
                zoomEnabled: true, fullScreenEnabled: true, isResizable: true,
                nativeMinimumSize: minimum, nativeMaximumSize: maximum
            )
            #expect(!window.allowsMaximize && window.allowsResize)
        }
        let fixed = WindowChromeCapabilities(
            zoomEnabled: true, isResizable: true, nativeMinimumSize: minimum, nativeMaximumSize: minimum
        )
        #expect(!fixed.allowsMaximize && !fixed.allowsResize)
    }

    @Test("System Settings requires evidence it can grow horizontally")
    func settingsWindow() {
        let settings = "com.apple.systempreferences"
        let window = WindowChromeCapabilities(
            closeEnabled: true, minimizeEnabled: true, zoomEnabled: true, fullScreenEnabled: true,
            isResizable: true, ownerBundleID: settings
        )
        #expect(window.buttons == [.minimize, .close])
        #expect(window.allowsResize)
        #expect(WindowChromeCapabilities(zoomEnabled: true, ownerBundleID: "com.apple.Terminal").allowsMaximize)
        let flexible = WindowChromeCapabilities(
            zoomEnabled: true, isResizable: true, nativeMinimumSize: CGSize(width: 740, height: 460),
            nativeMaximumSize: CGSize(width: 1900, height: 1200), ownerBundleID: settings
        )
        #expect(flexible.allowsMaximize)
    }

    @Test("Resize handles use writable size independently from zoom controls")
    func resizeHandles() {
        let resizable = WindowChromeCapabilities(zoomEnabled: false, isResizable: true)
        #expect(resizable.allowsResize && !resizable.allowsMaximize)
        #expect(!WindowChromeCapabilities(zoomEnabled: true, isResizable: false).allowsResize)
        #expect(!WindowChromeCapabilities().allowsResize)
        #expect(WindowChromeCapabilities.standard.allowsResize)
        #expect(WindowChromeCapabilities(isFileExplorer: true).allowsResize)
        #expect(!WindowChromeCapabilities(hasAttachedSheet: true, isResizable: true).allowsResize)
        #expect(!WindowChromeCapabilities(isModal: true, isResizable: true).allowsResize)
    }

    @Test("Modals, sheets and dialogs expose only an explicitly enabled close button")
    func dialogs() {
        for dialog in [
            WindowChromeCapabilities(subrole: "AXDialog", closeEnabled: true, minimizeEnabled: true),
            WindowChromeCapabilities(subrole: "AXSystemDialog", closeEnabled: true, zoomEnabled: true),
            WindowChromeCapabilities(role: "AXSheet", closeEnabled: true, fullScreenEnabled: true),
            WindowChromeCapabilities(isModal: true, closeEnabled: true, isFileExplorer: true)
        ] {
            #expect(dialog.isDialog && !dialog.showsAppMenus)
            #expect(dialog.buttons == [.close])
            #expect(dialog.captionWidth == 46)
        }
        let parent = WindowChromeCapabilities(
            hasAttachedSheet: true, closeEnabled: true, minimizeEnabled: true, zoomEnabled: true
        )
        #expect(parent.isDialog && !parent.showsAppMenus)
        #expect(parent.buttons.isEmpty)
        #expect(parent.button(atDistanceFromRight: 0) == nil)
    }

    @Test("Only ordinary File Explorer windows substitute for missing traffic lights")
    func fileExplorer() {
        #expect(WindowChromeCapabilities(isFileExplorer: true) == .standard)
        #expect(!WindowChromeCapabilities(closeEnabled: false, isFileExplorer: true).allowsClose)
        #expect(WindowChromeCapabilities(isModal: true, isFileExplorer: true).buttons.isEmpty)
    }

    @Test("Resize previews honor app minimums and keep an already smaller dimension unchanged")
    func resizeMinimum() {
        let start = CGSize(width: 1100, height: 700)
        let native = CGSize(width: 750, height: 540)
        let window = WindowChromeCapabilities(nativeMinimumSize: native)
        #expect(window.resizeMinimum(for: start, isFileExplorer: false) == native)
        #expect(window.resizeMinimum(for: start, isFileExplorer: true) == CGSize(width: 920, height: 580))
        let small = CGSize(width: 750, height: 410)
        #expect(window.resizeMinimum(for: small, isFileExplorer: true) == small)
        #expect(WindowChromeCapabilities.standard.resizeMinimum(for: start, isFileExplorer: false)
            == CGSize(width: 260, height: 160))
    }

    @Test("Hit testing follows the displayed buttons without gaps for disabled controls")
    func hitTesting() {
        let compact = WindowChromeCapabilities(closeEnabled: false, minimizeEnabled: true, zoomEnabled: true)
        #expect(compact.captionWidth == 92)
        #expect(compact.button(atDistanceFromRight: -1) == nil)
        #expect(compact.button(atDistanceFromRight: 0) == .maximize)
        #expect(compact.button(atDistanceFromRight: 46) == .maximize)
        #expect(compact.button(atDistanceFromRight: 46.5) == .minimize)
        #expect(compact.button(atDistanceFromRight: 92.5) == nil)
    }
}
