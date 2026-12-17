import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Plain title replacement")
struct NativeTitlebarTests {
    private typealias Child = NativeTitlebar.Child
    private let window = CGRect(x: -1600, y: -75, width: 980, height: 630)

    private func row(height: CGFloat = 28) -> [Child] {
        let lights: [Child] = [12, 33, 54].map { x in
            let frame = CGRect(x: window.minX + CGFloat(x), y: window.minY + height / 2 - 7, width: 14, height: 14)
            return ("AXButton", frame, false, true)
        }
        let title = CGRect(x: window.midX - 70, y: window.minY + height / 2 - 8, width: 140, height: 16)
        let content = CGRect(x: window.minX, y: window.minY + height, width: window.width, height: window.height - height)
        return lights + [("AXStaticText", title, true, false), ("AXScrollArea", content, false, false)]
    }

    private func measure(
        _ children: [Child], count: Int? = nil, capabilities: WindowChromeCapabilities = .standard
    ) -> CGFloat {
        let lights = children.filter { $0.isWindowButton }.map { $0.frame }
        return NativeTitlebar.replaceableHeight(
            window: window, mask: TrafficLightMask(windowAXFrame: window, buttonAXFrames: lights),
            capabilities: capabilities, childCount: count ?? children.count, children: children
        )
    }

    @Test("The measured content edge is rounded toward the title and respects the display origin")
    func measuredHeight() {
        #expect(measure(row(height: 22)) == 22)
        #expect(measure(row(height: 28.75)) == 28)
        #expect(measure(row(height: 34).reversed()) == 34)
    }

    @Test("Missing title identity, incomplete geometry and dialog frames cannot be covered")
    func incomplete() {
        let plain = row()
        #expect(measure(plain, count: plain.count + 1) == 0)
        #expect(measure(Array(plain.dropFirst())) == 0)
        #expect(measure(Array(plain.dropLast())) == 0)
        #expect(measure(plain, capabilities: .init(isModal: true)) == 0)
        #expect(measure(plain, capabilities: .init(hasAttachedSheet: true)) == 0)
        var ambiguous = plain
        ambiguous[3].isTitle = false
        #expect(measure(ambiguous) == 0)
        ambiguous = plain
        ambiguous[4].frame.size.width -= 80
        #expect(measure(ambiguous) == 0)
        #expect(measure(row(height: 55)) == 0)
    }

    @Test("Mixed headers, browser tabs and full-bleed content stay accessible")
    func mixedHeader() {
        let plain = row()
        for role in ["AXToolbar", "AXTabGroup", "AXTab", "AXButton", "AXSearchField", "AXGroup", "AXStaticText"] {
            let extra = CGRect(x: window.maxX - 90, y: window.minY + 4, width: 80, height: 20)
            #expect(measure(plain + [(role, extra, false, false)]) == 0)
        }
        #expect(measure(plain + [("AXWebArea", window, false, false)]) == 0)
        #expect(measure(plain + [("AXButton", .zero, false, false)]) == 0)
        var interactive = plain
        interactive[3].role = "AXButton"
        #expect(measure(interactive) == 0)
    }
}
