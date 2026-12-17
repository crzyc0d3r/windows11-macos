import AppKit
import Testing
import Win11ShellUI

@MainActor
@Suite("Moving caption and document")
struct WindowDragSurfaceTests {
    private func context(_ w: Int, _ h: Int, scale: Int) throws -> CGContext {
        let ctx = try #require(CGContext(
            data: nil, width: w * scale, height: h * scale, bitsPerComponent: 8, bytesPerRow: w * scale * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        return ctx
    }

    @Test("Settings preview blends the cover into its own sidebar even when restoring", arguments: [1, 2])
    func settingsCover(scale: Int) throws {
        _ = NSApplication.shared
        let source = try context(160, 92, scale: scale)
        let mask = CGRect(x: 14, y: 48, width: 70, height: 24)
        source.setFillColor(gray: 0.16, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: 160, height: 58))
        source.setFillColor(gray: 0.26, alpha: 1)
        source.fill(CGRect(x: mask.minX, y: 92 - mask.maxY, width: mask.width, height: mask.height))
        source.setFillColor(gray: 0.04, alpha: 1)
        source.fill(CGRect(x: 0, y: 58, width: 160, height: 34))
        let image = try #require(source.makeImage())
        for skip in [0, 18] {
            for settings in [false, true] {
                let view = WindowDragSurface(
                    image: image, scale: CGFloat(scale), size: CGSize(width: 160, height: 92 - skip),
                    captionHeight: 34, hiddenTitleHeight: CGFloat(skip), sidebarMask: settings ? mask : nil
                )
                let output = try context(160, 92 - skip, scale: scale)
                let layer = try #require(view.layer)
                layer.render(in: output)
                let pixels = try #require(output.data).assumingMemoryBound(to: UInt8.self)
                func red(_ x: Int, _ y: Int) -> Int {
                    Int(pixels[y * scale * output.bytesPerRow + x * scale * 4])
                }
                #expect(red(49, 33) == red(96, 33))
                let difference = red(49, 60 - skip) - red(96, 60 - skip)
                #expect(settings ? abs(difference) <= 1 : difference > 10)
                #expect(red(49, 71 - skip) == red(49, 60 - skip))
            }
        }
    }

    @Test("Movement and restore retain corner, button and document pixels", arguments: [1, 2])
    func pixelAlignment(scale: Int) throws {
        _ = NSApplication.shared
        let source = try context(300, 200, scale: scale)
        source.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: 300, height: 158))
        source.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        source.fill(CGRect(x: 0, y: 158, width: 300, height: 8))
        source.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        source.fill(CGRect(x: 0, y: 166, width: 300, height: 34))
        source.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        source.fill(CGRect(x: 290, y: 180, width: 3, height: 3))
        let image = try #require(source.makeImage())
        for restore in [false, true] {
            let width = restore ? 210 : 300, height = restore ? 120 : 200
            let view = WindowDragSurface(image: image, scale: CGFloat(scale), size: CGSize(width: width, height: height),
                                         captionHeight: 34, buttonsWidth: 46, hiddenTitleHeight: restore ? 8 : 0)
            let layer = try #require(view.layer)
            let output = try context(width, height, scale: scale)
            layer.render(in: output)
            let pixels = try #require(output.data).assumingMemoryBound(to: UInt8.self)
            func pixel(_ x: Int, _ y: Int, _ channel: Int) -> UInt8 {
                pixels[((y * scale) * width * scale + x * scale) * 4 + channel]
            }
            #expect(pixel(10, 30, 2) == 255)
            #expect(pixel(10, 35, 0) == (restore ? 0 : 255))
            #expect(pixel(width - 9, 18, 0) == 255)
            #expect(pixel(width - 11, 18, 0) == 0)
            #expect(pixel(10, 45, 1) == 255)
        }
    }
}
