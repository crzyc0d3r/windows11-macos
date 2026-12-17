import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Toolbar material surrounding the window buttons")
struct TitlebarSurfaceTests {
    private let window = CGRect(x: -1200, y: 80, width: 1024, height: 768)
    private let mask = CGRect(x: -1196, y: 83, width: 70, height: 22)

    @Test("A composited Settings corner uses only the perimeter, including on a Retina display")
    func glassCorner() throws {
        let buttons = CGRect(x: window.minX + 14, y: window.minY + 14, width: 70, height: 24)
        let screen = CGRect(x: -1800, y: 0, width: 1800, height: 1100)
        let ring = try #require(TitlebarSurface.sampleRect(window: window, mask: buttons))
        let capture = TitlebarSurface.captureRect(window: window, ring: ring, display: screen)
        #expect(capture.minY < window.minY)
        #expect(capture.contains(ring))
        for scale in [1, 2] {
            let width = Int(capture.width) * scale, height = Int(capture.height) * scale
            let ctx = try #require(CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            let bytes = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let point = CGPoint(x: capture.minX + CGFloat(x) / CGFloat(scale),
                                        y: capture.minY + CGFloat(y) / CGFloat(scale))
                    let color: (UInt8, UInt8, UInt8)
                    if buttons.contains(point) { color = (43, 43, 43) }
                    else if ring.contains(point) { color = point.y < buttons.midY ? (52, 60, 63) : (49, 54, 56) }
                    else { color = (255, 0, 0) }
                    let pixel = bytes + y * ctx.bytesPerRow + x * 4
                    (pixel[0], pixel[1], pixel[2], pixel[3]) = (color.0, color.1, color.2, 255)
                }
            }
            let image = try #require(ctx.makeImage())
            let surface = try #require(TitlebarSurface(capture: image, captureRect: capture, ring: ring, mask: buttons))
            #expect(surface.top == .init(red: 52, green: 60, blue: 63))
            #expect(surface.bottom == .init(red: 49, green: 54, blue: 56))
            #expect(surface.centerError == 17)
            #expect(TitlebarSurface(capture: image, captureRect: capture, ring: ring, mask: buttons,
                                    excluding: [ring]) == nil)
        }
    }

    @Test("The capture stays on one screen even when the caption touches its top edge")
    func clippedCorner() throws {
        let screen = CGRect(x: -1800, y: 72, width: 1800, height: 1100)
        let ring = try #require(TitlebarSurface.sampleRect(window: window, mask: mask))
        let capture = TitlebarSurface.captureRect(window: window, ring: ring, display: screen)
        #expect(capture.minY == screen.minY)
        #expect(screen.contains(capture))
        #expect(capture.contains(ring))
        #expect(TitlebarSurface.captureRect(window: window, ring: ring, display: nil) == ring)
    }

    @Test("System overlays include the full-display notification surface and smaller annotation panels")
    func displayOverlay() {
        // The live test had Notification Center at 23 and a full-screen
        // annotation surface at 102 with two top-center panels at 104.
        for level in [23, 102, 104, 106] {
            #expect(TitlebarSurface.isDisplayOverlay(layer: level))
        }
    }

    @Test("An app, a floating panel or a modal dialog still hides the material below it")
    func ordinaryWindowsBlockSampling() {
        for level: CGWindowLevelKey in [.normalWindow, .floatingWindow, .modalPanelWindow] {
            #expect(!TitlebarSurface.isDisplayOverlay(layer: Int(CGWindowLevelForKey(level))))
        }
    }

    /// Construct a little-endian BGRA snapshot with the same top-left origin as
    /// the menu and AX window bounds. Use a different color inside the buttons.
    private func surface(
        scale: Int = 1, excluding: [CGRect] = [], pixel: (CGPoint) -> (UInt8, UInt8, UInt8, UInt8)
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
        return TitlebarSurface(image: try #require(context.makeImage()), sampleRect: rect, mask: mask,
                               excluding: excluding)
    }

    @Test("Outlook's dark button row stays dark between a bright highlight and white content")
    func darkButtons() throws {
        for scale in [1, 2] {
            let material = try #require(surface(scale: scale) { point in
                if mask.contains(point) { return (236, 236, 236, 255) }
                if point.y < mask.minY || point.y >= mask.maxY { return (255, 255, 255, 255) }
                return (13, 14, 17, 255)
            })
            let dark = TitlebarSurface.RGB(red: 13, green: 14, blue: 17)
            #expect(material.isUniform)
            #expect(material.top == dark)
            #expect(material.bottom == dark)
            #expect(material.centerError > 200)
        }
    }

    @Test("A dark toolbar replaces a near-black patch and hover glyphs stay underneath opaque paint")
    func darkHover() throws {
        for scale in [1, 2] {
            for hover in [false, true] {
                let material = try #require(surface(scale: scale) { point in
                    if mask.contains(point) { return hover ? (255, 80, 30, 255) : (21, 21, 21, 255) }
                    return (45, 45, 47, 255)
                })
                #expect(material.isUniform)
                #expect(material.top == TitlebarSurface.RGB(red: 45, green: 45, blue: 47))
                #expect(material.centerError >= 26)
                let image = try #require(material.makeImage(size: mask.size))
                let data = try #require(image.dataProvider?.data)
                let bytes = try #require(CFDataGetBytePtr(data))
                #expect((0..<image.height).allSatisfy { row in
                    (0..<image.width).allSatisfy { column in
                        bytes[row * image.bytesPerRow + column * 4 + 3] == 255
                    }
                })
            }
        }
    }

    @Test("Rider's project tint continues across the button row")
    func riderGradient() throws {
        for scale in [1, 2] {
            let material = try #require(surface(scale: scale) { point in
                if mask.contains(point) { return (32, 32, 32, 255) }
                let x = min(1, max(0, (point.x - mask.minX) / mask.width))
                let red = 40 + Int((10 * x).rounded()) - (point.y < mask.midY ? 0 : 1)
                return (UInt8(red), UInt8(42 + Int((4 * x).rounded())), 45, 255)
            })
            #expect(!material.isUniform)
            for position in 0...8 {
                let x = CGFloat(position) / 8
                let upper = material.color(x: x, y: 0)
                let lower = material.color(x: x, y: 1)
                #expect(abs(Int(upper.red) - (40 + Int((10 * x).rounded()))) <= 2)
                #expect(abs(Int(upper.green) - (42 + Int((4 * x).rounded()))) <= 1)
                #expect(Int(upper.red) == Int(lower.red) + 1)
            }
        }
    }

    @Test("A light row keeps its tint when a dark caption intrudes above it")
    func lightButtons() throws {
        let material = try #require(surface { point in
            if mask.contains(point) || point.y < mask.minY { return (9, 9, 9, 255) }
            return (230, 235, 238, 255)
        })
        #expect(material.isUniform)
        #expect(material.top == TitlebarSurface.RGB(red: 230, green: 235, blue: 238))
    }

    @Test("A visible side resolves a toolbar boundary and two covered sides reject the sample")
    func partiallyCovered() throws {
        let left = CGRect(x: mask.minX - 8, y: mask.minY, width: 8, height: mask.height)
        let right = CGRect(x: mask.maxX, y: mask.minY, width: 8, height: mask.height)
        func sample(_ covered: [CGRect]) throws -> TitlebarSurface? {
            try surface(excluding: covered) { point in
                if mask.contains(point) || right.contains(point) || point.y >= mask.maxY {
                    return (250, 250, 250, 255)
                }
                return (16, 16, 16, 255)
            }
        }
        let result = try sample([right])
        let material = try #require(result)
        #expect(material.isUniform)
        #expect(material.top.red == 16)
        let obscured = try sample([left, right])
        #expect(obscured == nil)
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
