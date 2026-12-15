import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Window caption controls")
struct WindowChromeCapabilitiesTests {
    @Test("Standard windows use the enabled native buttons and support fullscreen as a zoom alternative")
    func standardWindows() {
        let full = WindowChromeCapabilities(
            closeEnabled: true, minimizeEnabled: true, zoomEnabled: false, fullScreenEnabled: true
        )
        #expect(full == .standard)
        #expect(full.showsAppMenus && !full.isDialog)
        #expect(full.buttons == [.minimize, .maximize, .close])
        #expect(full.captionWidth == 126)

        let fixed = WindowChromeCapabilities(closeEnabled: true, zoomEnabled: true, isResizable: false)
        #expect(fixed.buttons == [.close])
        #expect(WindowChromeCapabilities(isResizable: true).buttons.isEmpty)
        #expect(!WindowChromeCapabilities(subrole: "AXFloatingWindow").showsAppMenus)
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
            #expect(dialog.captionWidth == 42)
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
        #expect(compact.captionWidth == 84)
        #expect(compact.button(atDistanceFromRight: -1) == nil)
        #expect(compact.button(atDistanceFromRight: 0) == .maximize)
        #expect(compact.button(atDistanceFromRight: 42) == .maximize)
        #expect(compact.button(atDistanceFromRight: 42.5) == .minimize)
        #expect(compact.button(atDistanceFromRight: 84.5) == nil)
    }
}
