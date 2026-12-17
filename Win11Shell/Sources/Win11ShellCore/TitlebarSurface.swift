import CoreGraphics

/// The small perimeter of native toolbar material around a padded button row.
/// Coordinates are in points from the top left, including on Retina screens.
public struct TitlebarSurface: Equatable, Sendable {
    public struct RGB: Equatable, Sendable {
        public let red, green, blue: UInt8

        fileprivate func distance(to other: RGB) -> Int {
            max(abs(Int(red) - Int(other.red)), abs(Int(green) - Int(other.green)),
                abs(Int(blue) - Int(other.blue)))
        }

        fileprivate func mixed(with other: RGB, fraction: CGFloat) -> RGB {
            func blend(_ a: UInt8, _ b: UInt8) -> UInt8 {
                UInt8(clamping: Int((CGFloat(a) + (CGFloat(b) - CGFloat(a)) * fraction).rounded()))
            }
            return RGB(red: blend(red, other.red), green: blend(green, other.green), blue: blend(blue, other.blue))
        }
    }

    public let top, bottom: RGB
    private let upperStops, lowerStops: [RGB]
    /// Compare only the opaque center with the expected tint. Never feed the
    /// previous cover back into the color estimates on the perimeter.
    public let centerError: Int
    public var isUniform: Bool {
        upperStops.allSatisfy { $0 == top } && lowerStops.allSatisfy { $0 == top }
    }

    public static func sampleRect(window: CGRect, mask: CGRect) -> CGRect? {
        guard !mask.isEmpty, window.contains(mask) else { return nil }
        // Leave the window's border alone. Text and toolbar icons can begin
        // just a few points after the last button.
        let rect = mask.insetBy(dx: -6, dy: -3).intersection(window.insetBy(dx: 1, dy: 1))
        return rect.isEmpty ? nil : rect
    }

    /// A capture wholly inside the sidebar can return an opaque base color
    /// instead of the glass composited against the desktop. Include the top
    /// edge of the window and the caption, then read only the original ring.
    package static func captureRect(window: CGRect, ring: CGRect, display: CGRect?) -> CGRect {
        guard let display, display.contains(ring) else { return ring }
        let corner = CGRect(x: window.minX, y: window.minY - 34,
                            width: min(160, window.width), height: 92)
        return corner.union(ring).integral.intersection(display)
    }

    package init?(capture image: CGImage, captureRect: CGRect, ring: CGRect,
                  mask: CGRect, excluding occlusions: [CGRect] = []) {
        guard !ring.isEmpty, captureRect.contains(ring) else { return nil }
        let xScale = CGFloat(image.width) / captureRect.width
        let yScale = CGFloat(image.height) / captureRect.height
        let pixels = CGRect(x: (ring.minX - captureRect.minX) * xScale,
                            y: (ring.minY - captureRect.minY) * yScale,
                            width: ring.width * xScale, height: ring.height * yScale)
        guard let crop = image.cropping(to: pixels) else { return nil }
        self.init(image: crop, sampleRect: ring, mask: mask, excluding: occlusions)
    }

    /// System surfaces can report alpha 1 across transparent areas. Keep
    /// them out of the capture so the ring measures the app below them.
    /// Normal windows, floating panels and modal dialogs still occlude it.
    package static func isDisplayOverlay(layer: Int) -> Bool {
        layer >= Int(CGWindowLevelForKey(.dockWindow))
    }

    public init?(image: CGImage, sampleRect: CGRect, mask: CGRect, excluding occlusions: [CGRect] = []) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, !sampleRect.isEmpty, sampleRect.intersects(mask),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ), let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }

        // The display profile, byte order and alpha layout of a snapshot can
        // differ across displays. Work with explicit sRGB, premultiplied RGBA.
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var upper = [RGB](), lower = [RGB]()
        var left = [RGB](), right = [RGB]()
        let intervals = 4
        var upperBins = Array(repeating: [RGB](), count: intervals + 1)
        var lowerBins = upperBins
        var center = [RGB]()
        let stepX = sampleRect.width / CGFloat(width)
        let stepY = sampleRect.height / CGFloat(height)
        for row in 0..<height {
            let y = sampleRect.minY + (CGFloat(row) + 0.5) * stepY
            for column in 0..<width {
                let x = sampleRect.minX + (CGFloat(column) + 0.5) * stepX
                // Never read the buttons, their shadows or the previous cover.
                // Skip the curved native corner and any adjacent separator.
                let horizontal = x >= mask.minX + 2 && x < mask.maxX - 2
                    && (y < mask.minY || y >= mask.maxY)
                let side = (x < mask.minX || x >= mask.maxX)
                    && y >= mask.minY + 3 && y < mask.maxY - 3
                let atCenter = abs(x - mask.midX) < 2 && abs(y - mask.midY) < 2
                guard horizontal || side || atCenter,
                      !occlusions.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) else { continue }
                let pixel = bytes + row * context.bytesPerRow + column * 4
                guard pixel[3] >= 250 else { continue }
                let rgb = RGB(red: pixel[0], green: pixel[1], blue: pixel[2])
                if atCenter { center.append(rgb); continue }
                if side {
                    if x < mask.minX { left.append(rgb) } else { right.append(rgb) }
                }
                let position = (x - mask.minX) / mask.width
                let bin = max(0, min(intervals, Int((position * CGFloat(intervals)).rounded())))
                if y < mask.midY {
                    upper.append(rgb)
                    if horizontal { upperBins[bin].append(rgb) }
                } else {
                    lower.append(rgb)
                    if horizontal { lowerBins[bin].append(rgb) }
                }
            }
        }
        guard !upper.isEmpty || !lower.isEmpty else { return nil }
        // A glyph or divider on one scan line must not become a stripe across
        // the entire cover. Estimate each end from the whole surrounding band.
        func median(_ samples: [RGB]) -> RGB {
            let mid = samples.count / 2
            return RGB(red: samples.map(\.red).sorted()[mid], green: samples.map(\.green).sorted()[mid],
                       blue: samples.map(\.blue).sorted()[mid])
        }
        let above = median(upper.isEmpty ? lower : upper)
        let below = lower.isEmpty ? above : median(lower)
        // A compact toolbar can put both horizontal sample strips outside
        // its material. The sides are at the same height as the buttons.
        // Require agreement so an adjacent glyph or rounded corner alone
        // cannot change a light toolbar into a dark rectangle.
        func sideTint(_ pixels: [RGB]) -> RGB? {
            guard pixels.count >= 6 else { return nil }
            let tint = median(pixels)
            return pixels.filter { $0.distance(to: tint) <= 16 }.count * 3 >= pixels.count * 2 ? tint : nil
        }
        let a = sideTint(left), b = sideTint(right)
        if let a, let b, a.distance(to: b) <= 16 {
            let tint = a.mixed(with: b, fraction: 0.5)
            top = above.distance(to: tint) > 32 ? tint : above
            bottom = below.distance(to: tint) > 32 ? tint : below
        } else if above.distance(to: below) > 48 {
            // A single exposed side can disambiguate a hard boundary. If
            // neither edge has support, keep the last known material.
            let sides = [a, b].compactMap { $0 }
            let matchesTop = sides.contains { $0.distance(to: above) <= 16 }
            let matchesBottom = sides.contains { $0.distance(to: below) <= 16 }
            guard matchesTop != matchesBottom else { return nil }
            top = matchesTop ? above : below
            bottom = top
        } else {
            top = above
            bottom = below
        }
        // Glass varies in two directions. Resolve five positions across each
        // edge, rejecting lettering, border highlights and the curved corner.
        func stops(_ bins: [[RGB]], baseline: RGB) -> [RGB] {
            bins.map { samples in
                let local = samples.filter { $0.distance(to: baseline) <= 16 }
                return local.isEmpty ? baseline : median(local)
            }
        }
        upperStops = stops(upperBins, baseline: top)
        lowerStops = stops(lowerBins, baseline: bottom)
        let expected = upperStops[2].mixed(with: lowerStops[2], fraction: 0.5)
        centerError = center.isEmpty ? 0 : median(center).distance(to: expected)
    }

    public func color(x: CGFloat, y: CGFloat) -> RGB {
        let index = min(1, max(0, x)) * CGFloat(upperStops.count - 1)
        let i = min(Int(index), upperStops.count - 2)
        let fraction = index - CGFloat(i)
        let upper = upperStops[i].mixed(with: upperStops[i + 1], fraction: fraction)
        let lower = lowerStops[i].mixed(with: lowerStops[i + 1], fraction: fraction)
        return upper.mixed(with: lower, fraction: min(1, max(0, y)))
    }

    public func makeImage(size: CGSize) -> CGImage? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ), let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for row in 0..<height {
            for col in 0..<width {
                let c = color(x: (CGFloat(col) + 0.5) / CGFloat(width), y: (CGFloat(row) + 0.5) / CGFloat(height))
                let out = pixels + row * context.bytesPerRow + 4 * col
                out[0] = c.red
                out[1] = c.green
                out[2] = c.blue
                out[3] = 255
            }
        }
        return context.makeImage()
    }
}
