import AppKit
import SwiftUI

/// The Start panel is reused. Restore its field editor on every presentation.
@MainActor
package final class StartSearchFocus {
    fileprivate weak var field: NSTextField?

    package init() {}

    package func prepare(in panel: NSPanel) {
        guard let field, field.window === panel else { return }
        field.stringValue = ""
        panel.initialFirstResponder = field
    }

    package func focus(in panel: NSPanel) {
        guard let field, field.window === panel, field.currentEditor() == nil else { return }
        panel.makeFirstResponder(field)
    }

    package func refocus() {
        if let panel = field?.window as? NSPanel { focus(in: panel) }
    }

    package var composing: Bool {
        (field?.currentEditor() as? NSTextView)?.hasMarkedText() == true
    }

    package static func isTyping(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
              let characters = event.charactersIgnoringModifiers else { return false }
        return characters.unicodeScalars.contains { !CharacterSet.controlCharacters.contains($0) }
    }
}

package struct StartSearchField: NSViewRepresentable {
    @Binding private var text: String
    private let focus: StartSearchFocus

    package init(text: Binding<String>, focus: StartSearchFocus) {
        self._text = text
        self.focus = focus
    }

    package final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        package func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField {
                text.wrappedValue = field.stringValue
            }
        }
    }

    package func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    package func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderString = "Search for apps, settings, and files"
        field.setAccessibilityLabel("Search Start")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 13.5)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        focus.field = field
        return field
    }

    package func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text && !focus.composing { field.stringValue = text }
    }
}
