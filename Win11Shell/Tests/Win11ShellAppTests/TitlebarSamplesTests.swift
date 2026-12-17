import AppKit
import Testing
import Win11ShellCore
@testable import Win11ShellApp

@MainActor
@Suite("Button cover at the end of a drag", .serialized)
struct TitlebarSamplesTests {
    private let origin = CGRect(x: -12000, y: 80, width: 740, height: 810)
    private let buttons = CGRect(x: 14, y: 14, width: 70, height: 24)

    private func bitmap(_ size: CGSize) throws -> CGContext {
        try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
    }

    private func sidebar(_ tint: UInt8) throws -> TitlebarSurface {
        let rect = buttons.insetBy(dx: -6, dy: -3)
        let ctx = try bitmap(rect.size)
        ctx.setFillColor(gray: CGFloat(tint) / 255, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: rect.size))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(buttons.offsetBy(dx: -rect.minX, dy: -rect.minY))
        let image = try #require(ctx.makeImage())
        return try #require(TitlebarSurface(image: image, sampleRect: rect, mask: buttons))
    }

    private func center(_ view: TrafficLightMaskNSView) throws -> UInt8 {
        let ctx = try bitmap(view.bounds.size)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        view.draw(view.bounds)
        let bytes = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        let i = ctx.height / 2 * ctx.bytesPerRow + ctx.width / 2 * 4
        #expect(bytes[i + 3] == 255)
        return bytes[i]
    }

    private func update(_ samples: TitlebarSamples, _ view: TrafficLightMaskNSView, dx: CGFloat = 0,
                        active: Bool = true, moving: Bool = false, sidebar: SettingsSidebarTint? = nil,
                        windowID: CGWindowID = 42, excluding: Set<CGWindowID> = []) {
        let window = origin.offsetBy(dx: dx, dy: 0)
        samples.update(view: view, windowID: windowID, window: window, bar: nil, notch: false,
                       mask: buttons.offsetBy(dx: window.minX, dy: window.minY),
                       active: active, title: "System Settings", moving: moving, sidebar: sidebar, excluding: excluding)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        try #require(condition())
    }

    @Test("A lost ScreenCaptureKit callback does not leave Settings painted with the black caption")
    func stalledCapture() async throws {
        _ = NSApplication.shared
        let view = TrafficLightMaskNSView(frame: buttons)
        view.appearance = NSAppearance(named: .darkAqua)
        let sidebarTint = SettingsSidebarTint()
        let stale = try sidebar(16), live = try sidebar(106)
        var reply: (@Sendable (TitlebarSurface?) -> Void)?
        var timedOut = false
        var reads = 0
        let samples = TitlebarSamples { _, _, _, _ in
            reads += 1
            if timedOut { return live }
            let result: TitlebarSurface? = await AccessibilityBridge.titlebarRead(timeout: .milliseconds(15)) {
                reply = $0
            }
            timedOut = true
            return result
        }
        update(samples, view, sidebar: sidebarTint)
        try await waitFor { timedOut }
        var fallback: UInt8?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            fallback = try? center(view)
        }
        #expect(try #require(fallback) > 25)
        // Duplicate notifications in the same frame must not exhaust the
        // retry budget. The next normal sync can use the visible image.
        for _ in 0..<6 { update(samples, view, sidebar: sidebarTint) }
        await Task.yield()
        #expect(reads == 1)
        try await Task.sleep(for: .milliseconds(115))
        update(samples, view, sidebar: sidebarTint)
        try await waitFor { sidebarTint.recent(active: true, dark: true) != nil }
        #expect(reads == 2)
        reply?(stale)
        await Task.yield()
        #expect(try center(view) == live.top.red)
    }

    @Test("A reopened Settings window starts with its recent sidebar tint and samples at the new location")
    func reopenSettings() async throws {
        _ = NSApplication.shared
        let view = TrafficLightMaskNSView(frame: buttons)
        view.appearance = NSAppearance(named: .darkAqua)
        let sidebarTint = SettingsSidebarTint()
        let old = try sidebar(65), new = try sidebar(142)
        let original = TitlebarSamples { _, _, _, _ in old }
        update(original, view, sidebar: sidebarTint)
        try await waitFor { sidebarTint.recent(active: true, dark: true) == old }
        #expect(sidebarTint.recent(active: false, dark: true) == nil)
        #expect(sidebarTint.recent(active: true, dark: false) == nil)
        let reopened = TitlebarSamples { _, _, _, _ in new }
        let freshView = TrafficLightMaskNSView(frame: buttons)
        freshView.appearance = view.appearance
        update(reopened, freshView, dx: 300, moving: true, sidebar: sidebarTint, windowID: 43)
        #expect(try center(freshView) == old.top.red)
        update(reopened, freshView, dx: 300, sidebar: sidebarTint, windowID: 43)
        try await waitFor { sidebarTint.recent(active: true, dark: true) == new }
        #expect(try center(freshView) == new.top.red)
    }

    @Test("The new tint is painted before the preview retires, without sampling the preview or backdrop")
    func release() async throws {
        _ = NSApplication.shared
        let old = try sidebar(32), new = try sidebar(172)
        let view = TrafficLightMaskNSView(frame: buttons)
        var reads: [Set<CGWindowID>] = []
        let samples = TitlebarSamples { _, frame, _, excluded in
            reads.append(excluded)
            return frame == origin ? old : new
        }
        update(samples, view)
        try await waitFor { reads.count == 1 }
        #expect(try center(view) == old.top.red)
        update(samples, view, dx: 50, moving: true)
        await Task.yield()
        #expect(reads == [[]])
        update(samples, view, dx: 50, moving: true, excluding: [11, 12, 13])
        #expect(samples.isSamplingDrop)
        try await waitFor { !samples.isSamplingDrop }
        #expect(reads == [[], [11, 12, 13]])
        #expect(try center(view) == new.top.red)
    }

    @Test("A failed preview read keeps the previous tint and retries on the first live frame")
    func retryOnDismissal() async throws {
        _ = NSApplication.shared
        let old = try sidebar(56), new = try sidebar(148)
        let view = TrafficLightMaskNSView(frame: buttons)
        var reads = 0
        let samples = TitlebarSamples { _, frame, _, excluded in
            reads += 1
            guard excluded.isEmpty else { return nil }
            return frame == origin ? old : new
        }
        update(samples, view)
        try await waitFor { reads == 1 }
        update(samples, view, dx: 200, moving: true, excluding: [7, 8])
        try await waitFor { !samples.isSamplingDrop }
        #expect(try center(view) == old.top.red)
        update(samples, view, dx: 200)
        try await waitFor { reads == 3 }
        #expect(try center(view) == new.top.red)
    }

    @Test("A cancelled capture finishing after a drop at the same location cannot overwrite the live tint")
    func lateCapture() async throws {
        _ = NSApplication.shared
        let stale = try sidebar(20), live = try sidebar(165)
        let view = TrafficLightMaskNSView(frame: buttons)
        var suspended: CheckedContinuation<Void, Never>?
        var resumed = false
        var reads = 0
        let samples = TitlebarSamples { _, _, _, _ in
            reads += 1
            if reads == 1 {
                await withCheckedContinuation { suspended = $0 }
                resumed = true
                return stale
            }
            return live
        }
        update(samples, view, moving: true, excluding: [10, 11])
        defer { suspended?.resume() }
        try await waitFor { suspended != nil }
        samples.interruptCapture()
        update(samples, view)
        try await waitFor { reads == 2 }
        suspended?.resume()
        suspended = nil
        try await waitFor { resumed }
        #expect(try center(view) == live.top.red)
    }

    @Test("A newly exposed background mask is primed with its own window tint, then sampled on release")
    func backgroundMask() async throws {
        _ = NSApplication.shared
        let focused = try sidebar(160), unfocused = try sidebar(110)
        var reads = 0
        let samples = TitlebarSamples { _, _, _, _ in
            reads += 1
            return reads == 1 ? focused : unfocused
        }
        let front = TrafficLightMaskNSView(frame: buttons)
        update(samples, front)
        try await waitFor { reads == 1 }
        let back = TrafficLightMaskNSView(frame: buttons)
        update(samples, back, active: false, moving: true)
        #expect(try center(back) == focused.top.red)
        update(samples, back, dx: 100, active: false)
        try await waitFor { reads == 2 }
        #expect(try center(back) == unfocused.top.red)
    }
}
