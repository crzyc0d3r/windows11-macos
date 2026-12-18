import AppKit
import Testing
import Win11ShellCore
@testable import Win11ShellApp

@Suite("Focused text shortcuts")
@MainActor
struct KeyboardShortcutTests {
    @Test("Control+A becomes a native Select All event, including when the input already contains a control character")
    func selectAll() throws {
        for bundle in ["com.openai.chat", "com.openai.codex", Win11Config.default.fileExplorerBundleID] {
            for down in [true, false] {
                let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down))
                key.flags = .maskControl
                var controlA: UniChar = 1
                key.keyboardSetUnicodeString(stringLength: 1, unicodeString: &controlA)
                let decision = KeyboardRemapper.decide(keyCode: 0, flagsRaw: key.flags.rawValue,
                                                       frontmostBundleID: bundle, config: .default)
                guard case .remap(let target) = decision else {
                    Issue.record("Control+A must be remapped in \(bundle)")
                    continue
                }
                #expect(CustomKeyboardEngine.translateSelectAll(key, to: target))
                let result = try #require(NSEvent(cgEvent: key))
                #expect(result.type == (down ? .keyDown : .keyUp))
                #expect(result.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command)
                #expect(result.charactersIgnoringModifiers == "a")
            }
        }
    }

    @Test("Terminal Control+A and Windows+A retain their own actions")
    func otherActions() {
        #expect(KeyboardRemapper.decide(keyCode: 0, flagsRaw: CGEventFlags.maskControl.rawValue,
                                       frontmostBundleID: "com.apple.Terminal", config: .default) == .passthrough)
        #expect(KeyboardRemapper.decide(keyCode: 0, flagsRaw: CGEventFlags.maskCommand.rawValue,
                                       frontmostBundleID: "com.openai.chat", config: .default) == .command(.toggleQuickSettings))
    }
}
