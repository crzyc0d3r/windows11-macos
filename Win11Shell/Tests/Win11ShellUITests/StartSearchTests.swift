import AppKit
import SwiftUI
import Testing
import Win11ShellUI

@MainActor
@Suite("Start search focus")
struct StartSearchTests {
    private final class TestPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    @Test("Typing immediately works on both the first and subsequent opens")
    func typeOnOpen() throws {
        _ = NSApplication.shared
        let panel = TestPanel(contentRect: CGRect(x: -10000, y: -10000, width: 360, height: 32),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        let focus = StartSearchFocus()
        var query = ""
        let binding = Binding(get: { query }, set: { query = $0 })
        let host = NSHostingView(rootView: StartSearchField(text: binding, focus: focus))
        panel.contentView = host
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        for word in ["mail", "calendar"] {
            query = ""
            host.layoutSubtreeIfNeeded()
            focus.prepare(in: panel)
            focus.focus(in: panel)
            let editor = try #require(panel.firstResponder as? NSTextView)
            #expect(editor.string.isEmpty)
            for letter in word {
                editor.insertText(String(letter), replacementRange: editor.selectedRange())
                focus.focus(in: panel)
            }
            #expect(query == word)
            panel.makeFirstResponder(nil)
        }
    }
}
