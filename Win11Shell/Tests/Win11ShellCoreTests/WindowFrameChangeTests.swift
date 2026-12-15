import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Window drag release")
struct WindowFrameChangeTests {
    let start = CGRect(x: 100, y: 160, width: 1100, height: 700)

    @Test("Releasing at the starting frame sends no writes and a move never resizes")
    func move() {
        #expect(WindowChromeGeometry.frameChanges(from: start, to: start).isEmpty)
        #expect(WindowChromeGeometry.frameChanges(from: start, to: start.offsetBy(dx: -20, dy: 80)) == [.position])
    }

    @Test("Resizing from the bottom right changes only size")
    func bottomRight() {
        var frame = start
        frame.size.width += 200
        frame.size.height -= 50
        #expect(WindowChromeGeometry.frameChanges(from: start, to: frame) == [.size])
    }

    @Test("Top-left changes respect the opposite corner and write each attribute once")
    func topLeft() {
        let smaller = CGRect(x: 200, y: 210, width: 1000, height: 650)
        #expect(WindowChromeGeometry.frameChanges(from: start, to: smaller) == [.size, .position])
        #expect(WindowChromeGeometry.frameChanges(from: smaller, to: start) == [.position, .size])
    }

    @Test("A narrower and taller top-left resize makes room above before growing")
    func mixedDirections() {
        let target = CGRect(x: 220, y: 80, width: 980, height: 780)
        #expect(WindowChromeGeometry.frameChanges(from: start, to: target, resizeEdge: .topLeft)
            == [.position, .size])
        #expect(WindowChromeGeometry.frameChanges(from: target, to: start, resizeEdge: .topLeft)
            == [.size, .position])
        // A snap or restore continues to use its original ordering.
        #expect(WindowChromeGeometry.frameChanges(from: start, to: target) == [.size, .position])
    }

    @Test("App-enforced minimums keep the opposite bottom corner pinned")
    func nativeMinimum() {
        let accepted = CGSize(width: 960, height: 620)
        let left = WindowChromeGeometry.anchoredResizeOrigin(from: start, acceptedSize: accepted, edge: .topLeft)
        let right = WindowChromeGeometry.anchoredResizeOrigin(from: start, acceptedSize: accepted, edge: .topRight)
        #expect(left == CGPoint(x: 240, y: 240))
        #expect(right == CGPoint(x: 100, y: 240))
        #expect(WindowChromeGeometry.anchoredResizeOrigin(from: start, acceptedSize: start.size, edge: .topLeft)
            == start.origin)
    }

    @Test("Accepted dimensions respect left and top anchors on the other edges")
    func otherEdges() {
        let accepted = CGSize(width: 1210, height: 722)
        for edge in [WindowChromeGeometry.WindowResizeEdge.left, .bottomLeft] {
            #expect(WindowChromeGeometry.anchoredResizeOrigin(from: start, acceptedSize: accepted, edge: edge)
                == CGPoint(x: -10, y: 160))
        }
        #expect(WindowChromeGeometry.anchoredResizeOrigin(from: start, acceptedSize: accepted, edge: .top)
            == CGPoint(x: 100, y: 138))
        for edge in [WindowChromeGeometry.WindowResizeEdge.right, .bottomRight, .bottom] {
            #expect(WindowChromeGeometry.anchoredResizeOrigin(from: start, acceptedSize: accepted, edge: edge)
                == start.origin)
        }
    }
}
