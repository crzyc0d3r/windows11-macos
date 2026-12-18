import AppKit

package extension NSPanel {
    /// The shell runs without an Edit menu. Its focused text editor can receive
    /// either raw Control+A or the keyboard engine's translated Command+A.
    func selectAllInFocusedEditor(for event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === self, isKeyWindow else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard flags == .control || flags == .command,
              event.charactersIgnoringModifiers?.lowercased() == "a",
              let editor = firstResponder as? NSTextView,
              editor.isSelectable, !editor.hasMarkedText() else { return false }
        editor.selectAll(nil)
        return true
    }
}
