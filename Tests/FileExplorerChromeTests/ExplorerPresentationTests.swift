import AppKit
import Combine
import Testing
@testable import FileExplorerChrome

@MainActor
@Suite("Explorer menu bar presentation")
struct ExplorerPresentationTests {
    private typealias Options = NSApplication.PresentationOptions
    private let hidden: Options = [.hideMenuBar, .hideDock]
    private let autoHide: Options = [.autoHideMenuBar, .autoHideDock]

    @Test("A hovering pointer cannot reveal an auto-hidden menu over Explorer")
    func replacesAutoHide() {
        var policy = ExplorerMenuPresentation()
        let original = autoHide.union(.disableMenuBarTransparency)
        let expected = hidden.union(.disableMenuBarTransparency)
        #expect(policy.nextOptions(original, hide: true, fullScreenWindow: false) == expected)
        #expect(policy.nextOptions(expected, hide: true, fullScreenWindow: false) == nil)
        #expect(policy.nextOptions(expected, hide: false, fullScreenWindow: false) == original)
        #expect(policy.nextOptions(original, hide: false, fullScreenWindow: false) == nil)
    }

    @Test("Reactivation and display changes repair AppKit resets without losing the original flags")
    func reactivation() {
        let center = NotificationCenter()
        var policy = ExplorerMenuPresentation()
        var current = autoHide
        let observer = ExplorerMenuPresentation.refreshEvents(in: center).sink { _ in
            if let options = policy.nextOptions(current, hide: true, fullScreenWindow: false) {
                current = options
            }
        }
        defer { observer.cancel() }
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(current == hidden)
        for event in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification,
                      NSApplication.didChangeScreenParametersNotification, NSWindow.didExitFullScreenNotification,
                      NSWindow.willMiniaturizeNotification, NSWindow.didMiniaturizeNotification,
                      NSWindow.didDeminiaturizeNotification,
                      NSWindow.willCloseNotification] {
            current = []
            center.post(name: event, object: nil)
            #expect(current == hidden)
        }
        #expect(policy.nextOptions(current, hide: false, fullScreenWindow: false) == autoHide)
    }

    @Test("Minimize temporarily requests auto-hide without losing the original presentation")
    func minimizeCycle() {
        var policy = ExplorerMenuPresentation()
        let original: Options = [.disableMenuBarTransparency]
        let kiosk = hidden.union(original)
        let minimized = autoHide.union(original)
        #expect(policy.nextOptions(original, hide: true, fullScreenWindow: false) == kiosk)
        #expect(policy.nextOptions(kiosk, hide: true, fullScreenWindow: false, needsMinimizeSupport: true) == minimized)
        #expect(policy.nextOptions(minimized, hide: true, fullScreenWindow: false, needsMinimizeSupport: true) == nil)
        #expect(policy.nextOptions(original, hide: true, fullScreenWindow: false, needsMinimizeSupport: true) == minimized)
        #expect(policy.nextOptions(minimized, hide: true, fullScreenWindow: false) == kiosk)
        #expect(policy.nextOptions(kiosk, hide: false, fullScreenWindow: false) == original)
    }

    @Test("Shell shutdown while minimized restores options unless another component changed them")
    func shutdownWhileMinimized() {
        var policy = ExplorerMenuPresentation()
        #expect(policy.nextOptions([], hide: true, fullScreenWindow: false, needsMinimizeSupport: true) == autoHide)
        #expect(policy.nextOptions(autoHide, hide: false, fullScreenWindow: false, needsMinimizeSupport: true) == [])
        #expect(policy.nextOptions([], hide: true, fullScreenWindow: false, needsMinimizeSupport: true) == autoHide)
        #expect(policy.nextOptions(hidden, hide: false, fullScreenWindow: false, needsMinimizeSupport: true) == nil)
        #expect(policy.nextOptions([], hide: true, fullScreenWindow: true, needsMinimizeSupport: true) == nil)
    }

    @Test("Native fullscreen owns presentation until the window and application have exited")
    func fullScreen() {
        var policy = ExplorerMenuPresentation()
        #expect(policy.nextOptions([], hide: true, fullScreenWindow: true) == nil)
        #expect(policy.nextOptions(autoHide, hide: true, fullScreenWindow: false) == hidden)
        let fullScreen = hidden.union(.fullScreen)
        #expect(policy.nextOptions(fullScreen, hide: false, fullScreenWindow: false) == nil)
        #expect(policy.nextOptions(hidden, hide: false, fullScreenWindow: true) == nil)
        #expect(policy.nextOptions(hidden, hide: false, fullScreenWindow: false) == autoHide)
    }

    @Test("Shell shutdown leaves independently managed presentation options alone")
    func ownership() {
        var policy = ExplorerMenuPresentation()
        #expect(policy.nextOptions(hidden, hide: true, fullScreenWindow: false) == nil)
        #expect(policy.nextOptions(hidden, hide: false, fullScreenWindow: false) == nil)
        #expect(policy.nextOptions([], hide: true, fullScreenWindow: false) == hidden)
        #expect(policy.nextOptions(autoHide, hide: false, fullScreenWindow: false) == nil)
        #expect(policy.nextOptions(hidden, hide: false, fullScreenWindow: false) == nil)
    }
}
