import AppKit
@preconcurrency import ScreenCaptureKit
import Win11ShellCore
import Win11ShellUI

/// A drag has one moving Window Server surface. The crops are short lived
/// and stay in memory. The underlying app stays live at its starting position until
/// the drop is committed, with the desktop behind it temporarily revealed.
struct WindowDragCapture {
    let front: CGImage
    let behind: [Backdrop]
    let source: CGRect
    let scale: CGFloat

    struct Request: Sendable, Equatable {
        let windowID: CGWindowID
        let owner: pid_t
        let nativeAX: CGRect
        let sourceAX: CGRect
        let overlayIDs: Set<CGWindowID>
        let displayID: CGDirectDisplayID
        let primaryHeight: CGFloat
        let captionID: CGWindowID
        let caption: CGRect
        let buttonsWidth: CGFloat

        var clipped: Bool { !CGDisplayBounds(displayID).contains(sourceAX) }
    }

    struct Backdrop: Sendable {
        let pixels: CGImage
        let frame: CGRect
    }

    private static func snapshot(_ filter: SCContentFilter, size: CGSize, scale: CGFloat,
                                 crop: CGRect? = nil, transparent: Bool) async throws -> CGImage {
        let config = SCStreamConfiguration()
        if let crop { config.sourceRect = crop }
        config.width = Int((size.width * scale).rounded())
        config.height = Int((size.height * scale).rounded())
        config.showsCursor = false
        config.includeChildWindows = false
        config.ignoreShadowsDisplay = transparent
        config.ignoreShadowsSingleWindow = true
        if transparent { config.backgroundColor = CGColor.clear }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    // A display capture loses document pixels beyond its edge. For a clipped
    // source, read the window surfaces independently, including the cover.
    private static func independentImage(_ request: Request, group: [SCWindow], scale: CGFloat) async throws -> CGImage? {
        let captures = try await withThrowingTaskGroup(of: (CGWindowID, CGImage).self) { tasks in
            for window in group {
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let id = window.windowID, size = window.frame.size
                tasks.addTask {
                    let image = try await snapshot(filter, size: size, scale: scale, transparent: true)
                    return (id, image)
                }
            }
            var images: [CGWindowID: CGImage] = [:]
            for try await (id, image) in tasks { images[id] = image }
            return images
        }
        let source = request.sourceAX
        guard !Task.isCancelled, let canvas = CGContext(
            data: nil, width: Int(source.width * scale), height: Int(source.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        canvas.scaleBy(x: scale, y: scale)
        // The native window is last in the group. Draw it under all shell panels.
        for window in group.reversed() {
            guard let image = captures[window.windowID] else { return nil }
            let frame = window.frame
            let rect = CGRect(x: frame.minX - source.minX, y: source.maxY - frame.maxY,
                              width: frame.width, height: frame.height)
            if window.windowID == request.captionID, request.caption.width < source.width {
                let bar = request.caption
                guard let strip = image.cropping(to: CGRect(
                    x: (bar.minX - frame.minX) * scale, y: (bar.minY - frame.minY) * scale,
                    width: bar.width * scale, height: bar.height * scale
                )) else { return nil }
                let y = source.maxY - bar.maxY
                let right = min(request.buttonsWidth, bar.width - 1)
                let left = bar.width - right
                // Extend only the flat fill immediately left of the controls.
                func slice(from x: CGFloat, width: CGFloat, to newX: CGFloat, length: CGFloat) {
                    guard width > 0, length > 0, let piece = strip.cropping(to: CGRect(
                        x: x * scale, y: 0, width: width * scale, height: bar.height * scale
                    )) else { return }
                    canvas.draw(piece, in: CGRect(x: newX, y: y, width: length, height: bar.height))
                }
                slice(from: 0, width: left, to: 0, length: left)
                slice(from: left - 1, width: 1, to: left, length: source.width - bar.width)
                slice(from: left, width: right, to: source.width - right, length: right)
            } else {
                canvas.draw(image, in: rect)
            }
        }
        return canvas.makeImage()
    }

    private static func backgroundTasks(_ request: Request, displays: [SCDisplay], excluding group: [SCWindow],
                                        scale: CGFloat) -> [Task<Backdrop, Error>] {
        // Native shadows extend outside the AX bounds. Cover their footprint
        // too, using a separate crop for each display the source intersects.
        return displays.compactMap { display in
            guard let region = WindowChromeGeometry.dragBackdrop(source: request.sourceAX, display: display.frame) else { return nil }
            let crop = region.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let filter = SCContentFilter(display: display, excludingWindows: group)
            filter.includeMenuBar = false
            let frame = WindowChromeGeometry.axRectToCocoa(region, primaryScreenHeight: request.primaryHeight)
            return Task {
                let image = try await snapshot(filter, size: region.size, scale: scale, crop: crop, transparent: false)
                return Backdrop(pixels: image, frame: frame)
            }
        }
    }

    static func capture(_ request: Request) async -> Self? {
        let clipped = request.clipped
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: !clipped),
              let display = content.displays.first(where: { $0.displayID == request.displayID }),
              let native = content.windows.first(where: { $0.windowID == request.windowID }),
              native.owningApplication?.processID == request.owner,
              native.frame == request.nativeAX, !Task.isCancelled else { return nil }
        let overlays = content.windows.filter { request.overlayIDs.contains($0.windowID) }
        guard !overlays.isEmpty, overlays.count == request.overlayIDs.count else { return nil }
        let group = overlays + [native]
        let front = SCContentFilter(display: display, including: group)
        front.includeMenuBar = false
        let scale = CGFloat(front.pointPixelScale)
        let size = request.sourceAX.size
        guard size.width > 0, size.height > 0, size.width * size.height * scale * scale <= 24_000_000 else { return nil }
        do {
            let behind = backgroundTasks(request, displays: content.displays, excluding: group, scale: scale)
            defer { behind.forEach { $0.cancel() } }
            let image: CGImage
            if clipped {
                guard let composed = try await independentImage(request, group: group, scale: scale) else { return nil }
                image = composed
            } else {
                let crop = request.sourceAX.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                image = try await snapshot(front, size: size, scale: scale, crop: crop, transparent: true)
            }
            var desktop: [Backdrop] = []
            for task in behind { desktop.append(try await task.value) }
            guard !Task.isCancelled, !desktop.isEmpty, image.width == Int(size.width * scale),
                  image.height == Int(size.height * scale) else { return nil }
            return Self(front: image, behind: desktop,
                        source: WindowChromeGeometry.axRectToCocoa(request.sourceAX, primaryScreenHeight: request.primaryHeight),
                        scale: scale)
        } catch { return nil }
    }
}

@MainActor
final class WindowDragPresentation {
    private let backdrops: [NonActivatingFloatingPanel]
    private let moving: NonActivatingFloatingPanel
    private let image: WindowDragCapture

    init(_ image: WindowDragCapture) {
        self.image = image
        backdrops = image.behind.map { crop in
            let panel = Self.panel(frame: crop.frame, level: .normal)
            panel.contentView = WindowDragSurface(image: crop.pixels, scale: image.scale, size: crop.frame.size)
            return panel
        }
        moving = Self.panel(frame: image.source, level: .init(rawValue: NSWindow.Level.statusBar.rawValue - 1))
    }

    private static func panel(frame: CGRect, level: NSWindow.Level) -> NonActivatingFloatingPanel {
        let panel = NonActivatingFloatingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                              backing: .buffered, defer: false)
        panel.allowsNotchAreaPlacement = true
        panel.animationBehavior = .none
        panel.isFloatingPanel = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = level
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }

    /// Clip a restored document at its original pixel density. Preserve the
    /// right-hand buttons without squeezing a maximized screenshot to fit.
    func present(windowID: CGWindowID, frame: CGRect, captionHeight: CGFloat, buttonsWidth: CGFloat,
                 hiddenTitleHeight: CGFloat, sidebarMask: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        moving.setFrame(frame, display: false)
        moving.contentView = WindowDragSurface(
            image: image.front, scale: image.scale, size: frame.size, captionHeight: captionHeight,
            buttonsWidth: buttonsWidth, hiddenTitleHeight: hiddenTitleHeight, sidebarMask: sidebarMask
        )
        moving.displayIfNeeded()
        for backdrop in backdrops {
            backdrop.displayIfNeeded()
            backdrop.order(.above, relativeTo: Int(windowID))
        }
        moving.orderFrontRegardless()
    }

    func move(to origin: CGPoint) {
        if moving.frame.origin != origin { moving.setFrameOrigin(origin) }
    }

    /// A new toolbar sample needs the live material under both the moving
    /// bitmap and any part of the source backdrop overlapping the drop.
    var captureExclusions: Set<CGWindowID> {
        Set(([moving] + backdrops).filter(\.isVisible).map { CGWindowID($0.windowNumber) })
    }

    func dismiss() {
        moving.orderOut(nil)
        for backdrop in backdrops { backdrop.orderOut(nil) }
    }
}
