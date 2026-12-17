import AppKit

/// The maximize target can span a whole display. Keep the desktop and the
/// window being dragged visible through the outline.
package final class SnapPreviewView: NSView {
    package override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError() }

    package override var isOpaque: Bool { false }

    package override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        outline.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        outline.stroke()
    }
}
