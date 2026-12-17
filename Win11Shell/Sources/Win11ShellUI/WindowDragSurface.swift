import AppKit
import Win11ShellCore

/// One layer tree travels with the pointer. Keep the bitmaps in sublayers
/// so AppKit's first display of the backing view can't clear their contents.
@MainActor
package final class WindowDragSurface: NSView {
    package init(image: CGImage, scale: CGFloat, size: CGSize, captionHeight: CGFloat = 0,
                 buttonsWidth: CGFloat = 0, hiddenTitleHeight: CGFloat = 0, sidebarMask: CGRect? = nil) {
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        guard let layer else { return }
        layer.masksToBounds = true
        let source = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        func place(_ pixels: CGImage, x: CGFloat, y: CGFloat) {
            let surface = CALayer()
            surface.contents = pixels
            surface.frame = CGRect(x: x, y: y, width: CGFloat(pixels.width) / scale,
                                   height: CGFloat(pixels.height) / scale)
            layer.addSublayer(surface)
        }
        // On restore the shell caption can replace a native title that was
        // below it while maximized. Clip under the caption, never stretch.
        let skip = max(0, hiddenTitleHeight)
        place(image, x: 0, y: size.height - source.height + skip)
        let cap = min(captionHeight, size.height)
        // The isolated drag image can flatten Settings' translucent sidebar.
        // Match its own surrounding pixels once, beneath the restored caption.
        let body = CGRect(x: 0, y: cap, width: source.width, height: source.height - cap)
        if let mask = sidebarMask, let ring = TitlebarSurface.sampleRect(window: body, mask: mask),
           let tint = TitlebarSurface(capture: image, captureRect: CGRect(origin: .zero, size: source),
                                      ring: ring, mask: mask),
           tint.centerError > 2,
           let cover = tint.makeImage(size: CGSize(width: mask.width * scale, height: mask.height * scale)) {
            place(cover, x: mask.minX, y: size.height - mask.maxY + skip)
        }
        if skip > 0, let title = image.cropping(to: CGRect(
            x: 0, y: 0, width: CGFloat(image.width), height: cap * scale
        )) {
            place(title, x: 0, y: size.height - cap)
        }
        let width = min(buttonsWidth, size.width)
        if width > 0, cap > 0, size.width < source.width, let buttons = image.cropping(to: CGRect(
            x: CGFloat(image.width) - width * scale, y: 0, width: width * scale, height: cap * scale
        )) {
            place(buttons, x: size.width - width, y: size.height - cap)
        }
    }

    required init?(coder: NSCoder) { nil }
}
