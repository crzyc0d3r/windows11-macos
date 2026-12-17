import AppKit
import Testing
import Win11ShellUI

@MainActor
@Suite("Edge snap preview")
struct SnapPreviewTests {
    @Test("Only the two-point outline covers pixels while dragging", arguments: [1, 2])
    func transparentInterior(scale: Int) throws {
        _ = NSApplication.shared
        let view = SnapPreviewView(frame: CGRect(x: 0, y: 0, width: 320, height: 132))
        let width = Int(view.bounds.width) * scale
        let height = Int(view.bounds.height) * scale
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        context.fill(view.bounds) // Simulate reusing the panel after a change in snap target.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        view.draw(view.bounds)

        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * width + x) * 4 + 3] }
        let edge = 2 * scale
        #expect(!view.isOpaque)
        #expect(alpha(0, 0) == 0)
        #expect((0..<edge).allSatisfy { alpha($0, height / 2) > 0 && alpha(width / 2, $0) > 0 })
        #expect((edge..<(width - edge)).allSatisfy { alpha($0, height / 2) == 0 })
        #expect((edge..<(height - edge)).allSatisfy { alpha(width / 2, $0) == 0 })
    }
}
