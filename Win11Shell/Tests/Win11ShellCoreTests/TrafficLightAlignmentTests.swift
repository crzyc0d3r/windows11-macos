import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("System Settings button backing")
struct TrafficLightAlignmentTests {
    private let window = CGRect(x: 849, y: 133, width: 740, height: 942)
    private let expected = CGRect(x: 14, y: 14, width: 70, height: 24)

    private func snapshot(_ id: CGWindowID, _ rect: CGRect, pid: pid_t = 665) -> OnScreenWindowSnapshot {
        OnScreenWindowSnapshot(windowID: id, pid: pid, ownerName: "System Settings", axBounds: rect)
    }

    private func measurement(x: CGFloat, y: CGFloat) throws -> TrafficLightMask {
        let buttons = [0, 23, 46].map { offset in
            CGRect(x: window.minX + x + 4 + CGFloat(offset), y: window.minY + y + 4, width: 16, height: 16)
        }
        return try #require(TrafficLightMask(windowAXFrame: window, buttonAXFrames: buttons))
    }

    @Test("A simultaneous server snapshot corrects the AX drift observed on release")
    func release() throws {
        for offset in [CGPoint(x: 9, y: 14), CGPoint(x: 19, y: 17), CGPoint(x: 23, y: 19)] {
            let row = try measurement(x: offset.x, y: offset.y)
            let live = window.offsetBy(dx: -2, dy: 0)
            let child = CGRect(x: 863, y: 149, width: 66, height: 20)
            let corrected = row.alignedToSettingsButtons(
                in: window, pid: 665, windowID: 45,
                snapshots: [snapshot(805, child), snapshot(45, live)], previous: nil
            )
            #expect(corrected.relativeRect == expected)
            #expect(corrected.frameAX == expected.offsetBy(dx: window.minX, dy: window.minY))
        }
    }

    @Test("No covering through another app, a missing owner, a lower window, or ambiguous backings")
    func rejectUnrelated() throws {
        let row = try measurement(x: 9, y: 14)
        let parent = snapshot(45, window)
        let child = CGRect(x: 865, y: 149, width: 66, height: 20)
        for list in [
            [snapshot(805, child, pid: 7), parent], [snapshot(805, child)],
            [parent, snapshot(805, child)], [snapshot(805, child), snapshot(806, child), parent],
            [snapshot(805, child.offsetBy(dx: 32, dy: 0)), parent],
            [snapshot(805, child.insetBy(dx: 1, dy: 1)), parent]
        ] {
            let result = row.alignedToSettingsButtons(
                in: window, pid: 665, windowID: 45, snapshots: list, previous: nil
            )
            #expect(result.relativeRect == row.relativeRect)
        }
    }

    @Test("A missing backing during redraw preserves only a compatible previous row")
    func fallback() throws {
        let row = try measurement(x: 19, y: 17)
        func aligned(_ previous: CGRect) -> CGRect {
            row.alignedToSettingsButtons(
                in: window, pid: 665, windowID: 45, snapshots: [], previous: previous
            ).relativeRect
        }
        #expect(aligned(expected) == expected)
        #expect(aligned(expected.insetBy(dx: 5, dy: 0)) == row.relativeRect)
        #expect(aligned(expected.offsetBy(dx: 0, dy: 25)) == row.relativeRect)
    }
}
