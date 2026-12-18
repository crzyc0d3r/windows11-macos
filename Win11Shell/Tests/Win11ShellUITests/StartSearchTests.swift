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

    private func makePanel() -> NSPanel {
        _ = NSApplication.shared
        let panel = TestPanel(contentRect: CGRect(x: -10000, y: -10000, width: 360, height: 32),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        return panel
    }

    private func key(_ flags: NSEvent.ModifierFlags, in panel: NSPanel, letter: String = "a") throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil,
            characters: flags == .control ? "\u{1}" : letter, charactersIgnoringModifiers: letter,
            isARepeat: false, keyCode: letter == "a" ? 0 : 8
        ))
    }

    @Test("Typing immediately works on both the first and subsequent opens")
    func typeOnOpen() throws {
        let panel = makePanel()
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
            for flags: NSEvent.ModifierFlags in [.control, .command] {
                let event = try key(flags, in: panel)
                #expect(panel.selectAllInFocusedEditor(for: event))
                #expect(editor.selectedRange() == NSRange(location: 0, length: query.utf16.count))
                editor.insertText("new query", replacementRange: editor.selectedRange())
                #expect(query == "new query")
            }
            panel.makeFirstResponder(nil)
        }
    }

    @Test("Only an active text editor handles Select All and composition takes priority")
    func inlineEditor() throws {
        let panel = makePanel()
        let field = NSTextField(string: "Text annotation")
        field.cell?.wraps = true
        panel.contentView = field
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        panel.makeFirstResponder(field)
        let editor = try #require(panel.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        for flags: NSEvent.ModifierFlags in [[], .option, [.control, .shift], [.command, .option], [.command, .control]] {
            let event = try key(flags, in: panel)
            #expect(!panel.selectAllInFocusedEditor(for: event))
        }
        let copy = try key(.command, in: panel, letter: "c")
        #expect(!panel.selectAllInFocusedEditor(for: copy))
        #expect(editor.selectedRange() == NSRange(location: 2, length: 0))
        let select = try key([.capsLock, .command], in: panel)
        #expect(panel.selectAllInFocusedEditor(for: select))
        #expect(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))
        editor.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0), replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText())
        #expect(!panel.selectAllInFocusedEditor(for: select))
        #expect(editor.hasMarkedText())
        editor.unmarkText()
        panel.makeFirstResponder(nil)
        #expect(!panel.selectAllInFocusedEditor(for: select))
    }
}
