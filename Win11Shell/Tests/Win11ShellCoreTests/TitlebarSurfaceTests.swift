import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Toolbar material surrounding the window buttons")
struct TitlebarSurfaceTests {
    private let window = CGRect(x: -1200, y: 80, width: 1024, height: 768)
    private let mask = CGRect(x: -1196, y: 83, width: 70, height: 22)

    /// Construct a little-endian BGRA snapshot with the same top-left origin as
    /// the menu and AX window bounds. Use a different color inside the buttons.
    private func surface(
        scale: Int = 1, pixel: (CGPoint) -> (UInt8, UInt8, UInt8, UInt8)
    ) throws -> TitlebarSurface? {
        let rect = try #require(TitlebarSurface.sampleRect(window: window, mask: mask))
        let width = Int(rect.width) * scale
        let height = Int(rect.height) * scale
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let point = CGPoint(x: rect.minX + (CGFloat(x) + 0.5) / CGFloat(scale),
                                    y: rect.minY + (CGFloat(y) + 0.5) / CGFloat(scale))
                let sample = pixel(point)
                let offset = y * context.bytesPerRow + x * 4
                data[offset] = sample.2
                data[offset + 1] = sample.1
                data[offset + 2] = sample.0
                data[offset + 3] = sample.3
            }
        }
        return TitlebarSurface(image: try #require(context.makeImage()), sampleRect: rect, mask: mask)
    }

    @Test("Chrome's gray label cannot be stretched into a stripe")
    func adjacentLabel() throws {
        let rect = try #require(TitlebarSurface.sampleRect(window: window, mask: mask))
        #expect(rect.maxX == mask.maxX + 6)
        #expect(rect.minX > window.minX && rect.minY > window.minY)
        let result = try surface { point in
            if mask.contains(point) { return (255, 0, 0, 255) }
            if point.x >= mask.maxX || point.y >= mask.maxY + 2 { return (190, 190, 190, 255) }
            return (255, 255, 255, 255)
        }
        let white = TitlebarSurface.RGB(red: 255, green: 255, blue: 255)
        #expect(result?.top == white)
        #expect(result?.bottom == white)
    }

    @Test("Teams uses the surrounding tint, ignoring the previous gray cover and isolated dark glyphs")
    func tintedToolbar() throws {
        for scale in [1, 2] {
            let result = try surface(scale: scale) { point in
                if mask.contains(point) { return (224, 224, 224, 255) }
                if point.x > mask.maxX && abs(point.y - mask.midY) < 5 { return (15, 15, 15, 255) }
                return point.y < mask.midY ? (213, 218, 218, 255) : (214, 217, 218, 255)
            }
            #expect(result?.top == TitlebarSurface.RGB(red: 213, green: 218, blue: 218))
            #expect(result?.bottom == TitlebarSurface.RGB(red: 214, green: 217, blue: 218))
        }
    }

    @Test("A dark previous cover is replaced by the two-dimensional System Settings tint")
    func darkSidebar() throws {
        for scale in [1, 2] {
            let result = try #require(surface(scale: scale) { point in
                if mask.contains(point) { return (38, 39, 39, 255) }
                let dx = Int(min(1, max(0, (point.x - mask.minX) / mask.width)) * 6)
                let dy = point.y < mask.midY ? 0 : 7
                return (UInt8(60 - dx - dy), UInt8(69 - dx - dy), UInt8(73 - dx - dy), 255)
            })
            #expect(result.centerError >= 25)
            #expect(result.color(x: 0, y: 0).blue > result.color(x: 1, y: 0).blue)
            #expect(result.color(x: 0, y: 0).blue > result.color(x: 0, y: 1).blue)
            let image = try #require(result.makeImage(size: mask.size))
            let bytes = try #require(image.dataProvider?.data)
            let rgba = try #require(CFDataGetBytePtr(bytes))
            #expect(rgba[3] == 255)
            #expect(rgba[2] > rgba[(image.height - 1) * image.bytesPerRow + 2])
        }
    }

    @Test("Transparent corners and an invalid window never supply black paint")
    func missingMaterial() throws {
        let result = try surface { point in
            if mask.contains(point) { return (30, 30, 30, 255) }
            return (0, 0, 0, 0)
        }
        #expect(result == nil)
        #expect(TitlebarSurface.sampleRect(window: window, mask: .zero) == nil)
        #expect(TitlebarSurface.sampleRect(window: window, mask: mask.offsetBy(dx: -8, dy: 0)) == nil)
    }
}
