import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Native titlebar button masks")
struct TrafficLightMaskTests {
    private let window = CGRect(x: -1300, y: -500, width: 1000, height: 700)

    private func button(_ x: CGFloat, _ y: CGFloat = 10) -> CGRect {
        CGRect(x: window.minX + x, y: window.minY + y, width: 14, height: 14)
    }

    @Test("Duplicate zoom, unrelated full-screen and off-row buttons leave the real row intact")
    func buttonRow() throws {
        let mask = try #require(TrafficLightMask(
            windowAXFrame: window,
            buttonAXFrames: [button(54), button(12), button(54), button(33), button(970), button(18, 44)]
        ))
        #expect(mask.buttonCount == 3)
        #expect(mask.relativeRect == CGRect(x: 8, y: 6, width: 64, height: 22))
        #expect(mask.frameAX == CGRect(x: -1292, y: -494, width: 64, height: 22))
    }

    @Test("Missing middle button still covers the full span between the two known controls")
    func partialRow() {
        let mask = TrafficLightMask(windowAXFrame: window, buttonAXFrames: [button(12), button(54)])
        #expect(mask?.buttonCount == 2)
        #expect(mask?.relativeRect == CGRect(x: 8, y: 6, width: 64, height: 22))
    }

    @Test("A single native button only covers its padded, outward-rounded bounds")
    func singleButton() {
        let mask = TrafficLightMask(windowAXFrame: window, buttonAXFrames: [button(10.25, 8.75)])
        #expect(mask?.buttonCount == 1)
        #expect(mask?.relativeRect == CGRect(x: 6, y: 4, width: 23, height: 23))
        let edge = TrafficLightMask(windowAXFrame: window, buttonAXFrames: [button(1, 2)])
        #expect(edge?.relativeRect == CGRect(x: 0, y: 0, width: 19, height: 20))
    }

    @Test("No fallback rectangle for popups, stale coordinates or oversized elements")
    func noTitlebarButtons() {
        #expect(TrafficLightMask(windowAXFrame: window, buttonAXFrames: []) == nil)
        #expect(TrafficLightMask(
            windowAXFrame: window,
            buttonAXFrames: [button(200), button(12, 90), button(-40), window, .zero]
        ) == nil)
    }
}
