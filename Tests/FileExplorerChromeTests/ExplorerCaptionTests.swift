import AppKit
import Testing
@testable import FileExplorerChrome

/// Exercise AppKit's real window configuration without bringing a window forward.
@MainActor
@Suite("Integrated Explorer caption")
struct ExplorerCaptionTests {
    private final class TestWindow: NSWindow {
        var receivedClose = false
        var receivedMinimize = false

        override func close() { receivedClose = true }
        override func miniaturize(_ sender: Any?) { receivedMinimize = true }
    }

    private func makeWindow(controls: ExplorerWindowControls?) throws -> TestWindow {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let area = screen.visibleFrame
        let window = TestWindow(
            contentRect: area.insetBy(dx: area.width / 10, dy: area.height / 10).integral,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let view = WindowConfiguratorNSView()
        view.controls = controls
        window.contentView = view
        return window
    }

    @Test("Only windows with the integrated caption hide native buttons")
    func buttons() throws {
        let controls = ExplorerWindowControls()
        let explorer = try makeWindow(controls: controls)
        let other = try makeWindow(controls: nil)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            #expect(explorer.standardWindowButton(button)?.isHidden == true)
            #expect(other.standardWindowButton(button)?.isHidden == false)
        }
        #expect(!explorer.isVisible)
    }

    @Test("Caption actions operate on the owning window with native buttons hidden")
    func windowActions() throws {
        let first = ExplorerWindowControls()
        let second = ExplorerWindowControls()
        let a = try makeWindow(controls: first)
        let b = try makeWindow(controls: second)
        let original = a.frame
        let untouched = b.frame
        first.toggleMaximize()
        #expect(first.isMaximized)
        #expect(a.frame != original)
        #expect(b.frame == untouched)
        first.toggleMaximize()
        #expect(!first.isMaximized)
        #expect(a.frame == original)
        second.minimize()
        #expect(b.receivedMinimize && !a.receivedMinimize)
        first.close()
        #expect(a.receivedClose && !b.receivedClose)
    }

    @Test("A narrow snap keeps the caption reachable and restores after maximizing")
    func snapAndRestore() throws {
        let controls = ExplorerWindowControls()
        let explorer = try makeWindow(controls: controls)
        let screen = try #require(explorer.screen)
        controls.snap(to: .rightOneThird)
        let snapped = explorer.frame
        #expect(abs(snapped.maxX - screen.visibleFrame.maxX) < 2)
        #expect(snapped.width >= explorer.minSize.width)
        #expect(snapped.minY >= screen.visibleFrame.minY)
        controls.toggleMaximize()
        #expect(controls.isMaximized)
        controls.toggleMaximize()
        #expect(explorer.frame == snapped)
    }

    @Test("The actual window follows the pointer and maximizes only on release")
    func dragRelease() throws {
        let controls = ExplorerWindowControls()
        let explorer = try makeWindow(controls: controls)
        controls.attach(explorer, shellRunning: true)
        let screen = try #require(explorer.screen)
        let original = explorer.frame
        let grab = CGPoint(x: original.midX, y: original.maxY - 20)
        let drag = try #require(controls.beginDrag(at: grab))
        #expect(explorer.frame == original)
        explorer.isMovable = false
        let point = CGPoint(x: grab.x - 102, y: grab.y + 30)
        let motion = try #require(controls.dragPlacement(drag, at: point))
        #expect(motion.snapFrame == nil)
        controls.move(to: motion.movingFrame)
        #expect(explorer.frame == original.offsetBy(dx: -102, dy: 30))
        let edge = try #require(controls.dragPlacement(drag, at: CGPoint(x: screen.frame.midX, y: screen.frame.maxY - 2)))
        controls.move(to: edge.movingFrame)
        #expect(explorer.frame.size == original.size)
        let target = try #require(edge.snapFrame)
        controls.finishDrag(edge)
        #expect(explorer.frame == target)
        #expect(controls.isMaximized)
        let pull = try #require(controls.beginDrag(at: CGPoint(x: target.midX, y: target.maxY - 20)))
        #expect(pull.restoreSize == original.size)
        #expect(!explorer.isVisible)
    }
}
