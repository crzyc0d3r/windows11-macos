import AppKit
import ApplicationServices
import Win11ShellCore
import Win11ShellUI

extension NSScreen {
    // Already excludes the notch. Pass zero as the remaining safe inset to
    // the layout routines so a full-width caption cannot dock into that band.
    var shellWorkFrame: CGRect {
        MenuBarEdgeGuard.workFrame(screen: frame, visible: visibleFrame, safeTop: safeAreaInsets.top)
    }
}

@MainActor
public final class WindowSnapManager {
    struct DragPreview: Equatable {
        let zone: WindowSnapZone
        let screen: NSScreen
        let windowID: CGWindowID
    }

    private let model: RunningAppsModel
    private var savedRestoreFrames: [String: CGRect] = [:]
    private var previewPanel: NonActivatingFloatingPanel?
    private var activePreview: DragPreview?

    private var dragMonitors: [Any] = []
    private var dragCandidateWindow: AXWindowInfo?
    private var dragCandidateBundleID: String = ""
    private var dragStartFrame: CGRect = .zero
    private var dragSawWindowMove = false

    public var onWindowFrameChanged: (() -> Void)?
    public var suppressGlobalDragMonitor: Bool = false
    public var currentPreviewZone: WindowSnapZone? { activePreview?.zone }

    var replacementHeight: ((CGWindowID) -> CGFloat)?

    func reservedHeight(for windowID: CGWindowID, bundleID: String) -> CGFloat {
        WindowChromeGeometry.reservedBarHeight(
            model.config.externalBarHeight(for: bundleID), replacing: replacementHeight?(windowID) ?? 0
        )
    }

    func maximizedCaptionHeight(on screen: NSScreen, bundleID: String) -> CGFloat {
        WindowChromeGeometry.maximizedCaptionHeight(
            screen: screen.frame, workFrame: screen.shellWorkFrame, safeTop: screen.safeAreaInsets.top,
            externalBarHeight: model.config.externalBarHeight(for: bundleID)
        )
    }

    private func targetAXFrame(
        for zone: WindowSnapZone, on screen: NSScreen, windowID: CGWindowID, bundleID: String = ""
    ) -> CGRect {
        WindowChromeGeometry.snapAXFrame(
            for: zone,
            screenFrameCocoa: screen.frame,
            visibleFrameCocoa: screen.shellWorkFrame,
            primaryScreenHeight: AccessibilityBridge.primaryScreenHeight(),
            barHeight: reservedHeight(for: windowID, bundleID: bundleID),
            taskbarHeight: CGFloat(model.config.taskbarHeight),
            safeAreaTopInset: 0,
            maximizedCaptionHeight: maximizedCaptionHeight(on: screen, bundleID: bundleID)
        )
    }

    public init(model: RunningAppsModel) {
        self.model = model
        startDragSnapMonitoring()
    }

    isolated deinit {
        for monitor in dragMonitors {
            NSEvent.removeMonitor(monitor)
        }
    }

    // MARK: - Public Snap Actions

    public func snapLeft() {
        applySnapZone(.leftHalf)
    }

    public func snapRight() {
        applySnapZone(.rightHalf)
    }

    private func restoreWindow(_ window: AXWindowInfo, bundleID: String, frame: CGRect, on screen: NSScreen) {
        let destination = AccessibilityBridge.screenContaining(axFrame: frame) ?? screen
        let minY = AccessibilityBridge.primaryScreenHeight() - destination.shellWorkFrame.maxY
            + reservedHeight(for: window.windowID, bundleID: bundleID)
        var restored = frame
        restored.origin.y = max(minY, frame.minY)
        AccessibilityBridge.setFrame(window.element, axFrame: restored)
    }

    // Recheck at action time. A sheet may have opened since the last
    // caption scan, and a shortcut can arrive without a visible caption.
    private func permitsMaximize(_ window: AXWindowInfo, bundleID: String) -> Bool {
        bundleID == model.config.fileExplorerBundleID ||
            AccessibilityBridge.windowChrome(for: window.element)?.capabilities.allowsMaximize == true
    }

    public func toggleMaximize(window: AXWindowInfo? = nil, bundleID: String? = nil) {
        guard let target = resolveTarget(window: window, bundleID: bundleID) else { return }
        let (win, bid, screen) = target
        let key = windowKey(win, bundleID: bid)

        if isWindowMaximized(win, on: screen, bundleID: bid) {
            guard permitsMaximize(win, bundleID: bid) else { return }
            if let restore = savedRestoreFrames.removeValue(forKey: key) {
                restoreWindow(win, bundleID: bid, frame: restore, on: screen)
            } else {
                let fallback = centeredRestoreAXFrame(on: screen, windowID: win.windowID, bundleID: bid)
                AccessibilityBridge.setFrame(win.element, axFrame: fallback)
            }
            onWindowFrameChanged?()
        } else {
            applySnapZone(.maximized, to: win, bundleID: bid)
        }
    }

    public func smartDownOrMinimize() {
        guard let (win, bid, screen) = resolveTarget(window: nil, bundleID: nil) else { return }
        let key = windowKey(win, bundleID: bid)

        if isWindowMaximized(win, on: screen, bundleID: bid) || (savedRestoreFrames[key] != nil && isNearAnySnapZone(win, on: screen, bundleID: bid)) {
            if let restore = savedRestoreFrames.removeValue(forKey: key) {
                restoreWindow(win, bundleID: bid, frame: restore, on: screen)
            } else {
                AccessibilityBridge.setFrame(win.element, axFrame: centeredRestoreAXFrame(on: screen, windowID: win.windowID, bundleID: bid))
            }
            onWindowFrameChanged?()
        } else {
            savedRestoreFrames.removeValue(forKey: key)
            AccessibilityBridge.setMinimized(win.element, minimized: true)
            onWindowFrameChanged?()
        }
    }

    public func minimizeFrontWindow() {
        guard let (win, bid, _) = resolveTarget(window: nil, bundleID: nil) else { return }
        savedRestoreFrames.removeValue(forKey: windowKey(win, bundleID: bid))
        AccessibilityBridge.setMinimized(win.element, minimized: true)
        onWindowFrameChanged?()
    }

    @discardableResult
    public func applySnapZone(
        _ zone: WindowSnapZone,
        to window: AXWindowInfo? = nil,
        bundleID: String? = nil,
        screen overrideScreen: NSScreen? = nil,
        currentFrame: CGRect? = nil
    ) -> CGRect? {
        guard let target = resolveTarget(window: window, bundleID: bundleID, overrideScreen: overrideScreen) else {
            return nil
        }
        let (win, bid, screen) = target
        guard zone != .maximized || permitsMaximize(win, bundleID: bid) else {
            cancelDragPreview()
            return nil
        }
        let key = windowKey(win, bundleID: bid)
        if savedRestoreFrames[key] == nil && shouldSaveRestoreFrame(win, on: screen, bundleID: bid) {
            savedRestoreFrames[key] = win.axFrame
        }

        let targetAX = targetAXFrame(for: zone, on: screen, windowID: win.windowID, bundleID: bid)
        AccessibilityBridge.applyWindowChange(win.withFrame(currentFrame ?? win.axFrame), to: targetAX)
        cancelDragPreview()
        onWindowFrameChanged?()
        return targetAX
    }

    private func matchesMaximizedWidth(_ frame: CGRect, target: CGRect) -> Bool {
        abs(frame.minX - target.minX) < 12 && abs(frame.maxX - target.maxX) < 12
    }

    public func isWindowMaximized(_ win: AXWindowInfo, on screen: NSScreen, bundleID: String = "") -> Bool {
        let maxAX = targetAXFrame(for: .maximized, on: screen, windowID: win.windowID, bundleID: bundleID)
        return matchesMaximizedWidth(win.axFrame, target: maxAX)
            && abs(win.axFrame.height - maxAX.height) < 24
            && abs(win.axFrame.minY - maxAX.minY) < 12
    }

    public func shouldRestoreSizeOnDrag(_ win: AXWindowInfo, on screen: NSScreen) -> Bool {
        let maxAX = targetAXFrame(for: .maximized, on: screen, windowID: win.windowID)
        return matchesMaximizedWidth(win.axFrame, target: maxAX)
            && win.axFrame.height >= maxAX.height - 40
    }

    private func shouldSaveRestoreFrame(_ win: AXWindowInfo, on screen: NSScreen, bundleID: String) -> Bool {
        let maxAX = targetAXFrame(for: .maximized, on: screen, windowID: win.windowID, bundleID: bundleID)
        return !(matchesMaximizedWidth(win.axFrame, target: maxAX) && win.axFrame.height >= maxAX.height - 20)
    }

    public func restoreSizeForDrag(window: AXWindowInfo, bundleID: String, on screen: NSScreen) -> CGSize {
        let key = windowKey(window, bundleID: bundleID)
        return (savedRestoreFrames[key] ?? centeredRestoreAXFrame(on: screen, windowID: window.windowID, bundleID: bundleID)).size
    }

    public func clearSavedRestoreFrame(for window: AXWindowInfo, bundleID: String) {
        savedRestoreFrames.removeValue(forKey: windowKey(window, bundleID: bundleID))
    }

    public func restoreFrameForDrag(window: AXWindowInfo, bundleID: String, cursorAX: CGPoint) -> CGRect? {
        guard let screen = AccessibilityBridge.screenContaining(axFrame: window.axFrame) else {
            return nil
        }
        let key = windowKey(window, bundleID: bundleID)
        let baseFrame = savedRestoreFrames.removeValue(forKey: key) ?? centeredRestoreAXFrame(on: screen, windowID: window.windowID, bundleID: bundleID)
        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let barH = reservedHeight(for: window.windowID, bundleID: bundleID)
        let screenTopAX = primaryH - screen.shellWorkFrame.maxY
        let minTopAX = screenTopAX + barH

        let desiredX = cursorAX.x - (baseFrame.width / 2)
        let clampedX = max(screen.frame.minX, min(desiredX, screen.frame.maxX - baseFrame.width))
        let clampedY = max(minTopAX, cursorAX.y + barH / 2)

        let restored = CGRect(
            x: clampedX.rounded(),
            y: clampedY.rounded(),
            width: baseFrame.width.rounded(),
            height: baseFrame.height.rounded()
        )
        AccessibilityBridge.setFrame(window.element, axFrame: restored)
        return restored
    }

    // MARK: - Launch Normalization

    @discardableResult
    public func normalizeVisibleWindows() -> Int {
        guard AccessibilityBridge.hasAccessibilityPermission(prompt: false) else {
            ShellLogger.log("Window normalization skipped: Accessibility permission missing")
            return 0
        }

        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let tbH = CGFloat(model.config.taskbarHeight)
        var adjusted = 0

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  !app.isHidden,
                  let bundleID = app.bundleIdentifier,
                  bundleID != "com.hackedple.win11shell",
                  bundleID != "com.apple.finder"
            else {
                continue
            }

            let windows = AccessibilityBridge.standardWindows(for: app.processIdentifier)
            for win in windows where !win.isMinimized && !win.isFullScreen {
                guard let screen = AccessibilityBridge.screenContaining(axFrame: win.axFrame) else {
                    continue
                }
                var reservation = reservedHeight(for: win.windowID, bundleID: bundleID)
                // At launch the caption cache may still be cold. Measure only
                // windows which could otherwise be pushed down needlessly.
                if reservation > 0 && win.axFrame.minY < primaryH - screen.shellWorkFrame.maxY + reservation,
                   let chrome = AccessibilityBridge.windowChrome(for: win.element) {
                    reservation = WindowChromeGeometry.reservedBarHeight(
                        model.config.externalBarHeight(for: bundleID), replacing: chrome.replaceableTitleHeight
                    )
                }
                if let normalized = WindowChromeGeometry.normalizedAXFrame(
                    forAXWindowFrame: win.axFrame,
                    screenFrameCocoa: screen.frame,
                    visibleFrameCocoa: screen.shellWorkFrame,
                    primaryScreenHeight: primaryH,
                    barHeight: reservation,
                    taskbarHeight: tbH,
                    safeAreaTopInset: 0,
                    maximizedCaptionHeight: maximizedCaptionHeight(on: screen, bundleID: bundleID)
                ) {
                    AccessibilityBridge.setFrame(win.element, axFrame: normalized)
                    adjusted += 1
                }
            }
        }

        ShellLogger.log("Normalized \(adjusted) visible window(s) into Win11 work area (top=\(Int(Win11Config.default.windowBarHeight))pt, bottom=\(Int(tbH))pt)")
        return adjusted
    }

    // MARK: - Drag-to-Edge/Corner Snap & Preview Overlay

    private func dragPreview(at mouseLocationCocoa: NSPoint, windowID: CGWindowID) -> DragPreview? {
        guard let screen = screenForMouse(mouseLocationCocoa),
              let zone = WindowChromeGeometry.dragSnapZone(
                forMouseCocoa: mouseLocationCocoa,
                screenFrameCocoa: screen.frame,
                visibleFrameCocoa: screen.shellWorkFrame
              )
        else { return nil }
        return DragPreview(zone: zone, screen: screen, windowID: windowID)
    }

    func updateDragPreview(mouseLocationCocoa: NSPoint, windowID: CGWindowID, bundleID: String) {
        guard let preview = dragPreview(at: mouseLocationCocoa, windowID: windowID) else {
            cancelDragPreview()
            return
        }
        guard activePreview != preview else { return }
        activePreview = preview
        showPreviewOverlay(for: preview, bundleID: bundleID)
    }

    // Dismiss synchronously on mouse-up, before any queued cross-process window changes.
    func takeDragPreview(at point: NSPoint, windowID: CGWindowID) -> DragPreview? {
        defer { cancelDragPreview() }
        guard let activePreview, activePreview == dragPreview(at: point, windowID: windowID) else { return nil }
        return activePreview
    }

    public func cancelDragPreview() {
        guard activePreview != nil else { return }
        activePreview = nil
        previewPanel?.orderOut(nil)
    }

    private var movingSurfaceVisible = false

    func setMovingSurfaceVisible(_ visible: Bool) {
        guard movingSurfaceVisible != visible else { return }
        movingSurfaceVisible = visible
        if let previewPanel, previewPanel.isVisible, visible {
            previewPanel.level = .init(rawValue: NSWindow.Level.normal.rawValue + 1)
            previewPanel.orderFrontRegardless()
        }
    }

    private func showPreviewOverlay(for preview: DragPreview, bundleID: String) {
        let screen = preview.screen
        let target = targetAXFrame(for: preview.zone, on: screen, windowID: preview.windowID, bundleID: bundleID)
        let insetRect = WindowChromeGeometry.snapOutlineFrame(
            forAXWindowFrame: target, primaryScreenHeight: AccessibilityBridge.primaryScreenHeight(),
            screenFrameCocoa: screen.frame, visibleFrameCocoa: screen.shellWorkFrame,
            safeAreaTopInset: 0,
            barHeight: reservedHeight(for: preview.windowID, bundleID: bundleID),
            taskbarHeight: CGFloat(model.config.taskbarHeight),
            maximizedCaptionHeight: maximizedCaptionHeight(on: screen, bundleID: bundleID)
        )

        if previewPanel == nil {
            let p = NonActivatingFloatingPanel(
                contentRect: insetRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = false
            p.level = .normal
            p.animationBehavior = .none
            p.allowsNotchAreaPlacement = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.contentView = SnapPreviewView(frame: CGRect(origin: .zero, size: insetRect.size))
            previewPanel = p
        }

        guard let previewPanel else { return }
        previewPanel.setFrame(insetRect, display: true, animate: false)
        // Keep the app and its separately drawn caption together above the outline.
        // With no window number, .below relative to zero orders behind the whole level.
        if movingSurfaceVisible {
            previewPanel.level = .init(rawValue: NSWindow.Level.normal.rawValue + 1)
            previewPanel.orderFrontRegardless()
        } else {
            previewPanel.level = .normal
            previewPanel.order(.below, relativeTo: Int(preview.windowID))
        }
    }

    private func startDragSnapMonitoring() {
        let downMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseDown()
            }
        }
        let dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseDragged()
            }
        }
        let upMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseUp()
            }
        }

        dragMonitors = [downMonitor, dragMonitor, upMonitor].compactMap { $0 }
    }

    private func handleGlobalMouseDown() {
        guard !suppressGlobalDragMonitor else { return }
        dragCandidateWindow = nil
        dragCandidateBundleID = ""
        dragStartFrame = .zero
        dragSawWindowMove = false
        cancelDragPreview()

        guard let front = NSWorkspace.shared.frontmostApplication,
              let bundleID = front.bundleIdentifier, !model.config.usesExternalBar(for: bundleID),
              // Explorer previews and commits its own caption drags. A second
              // snap on mouse-up would overwrite its restore frame.
              bundleID != Win11Config.default.fileExplorerBundleID,
              AccessibilityBridge.hasAccessibilityPermission(prompt: false),
              bundleID != "com.hackedple.win11shell",
              bundleID != "com.apple.finder",
              let win = AccessibilityBridge.focusedWindow(for: front.processIdentifier),
              !win.isMinimized,
              !win.isFullScreen
        else {
            return
        }

        dragCandidateWindow = win
        dragCandidateBundleID = bundleID
        dragStartFrame = win.axFrame
    }

    private func handleGlobalMouseDragged() {
        guard !suppressGlobalDragMonitor, let candidate = dragCandidateWindow else { return }

        if !dragSawWindowMove {
            guard let live = AccessibilityBridge.windowInfo(for: candidate.element, pid: candidate.pid) else {
                dragCandidateWindow = nil
                return
            }
            let sameSize = abs(live.axFrame.width - dragStartFrame.width) < 2
                && abs(live.axFrame.height - dragStartFrame.height) < 2
            let movedOrigin = abs(live.axFrame.origin.x - dragStartFrame.origin.x) > 3
                || abs(live.axFrame.origin.y - dragStartFrame.origin.y) > 3
            if sameSize && movedOrigin {
                dragSawWindowMove = true
                dragCandidateWindow = live
            } else {
                return
            }
        }

        updateDragPreview(mouseLocationCocoa: NSEvent.mouseLocation,
                          windowID: candidate.windowID, bundleID: dragCandidateBundleID)
    }

    private func handleGlobalMouseUp() {
        guard !suppressGlobalDragMonitor, dragCandidateWindow != nil else { return }
        defer {
            dragCandidateWindow = nil
            dragCandidateBundleID = ""
            dragStartFrame = .zero
            dragSawWindowMove = false
        }

        if dragSawWindowMove, let win = dragCandidateWindow,
           let preview = takeDragPreview(at: NSEvent.mouseLocation, windowID: win.windowID) {
            applySnapZone(preview.zone, to: win, bundleID: dragCandidateBundleID, screen: preview.screen)
        } else {
            cancelDragPreview()
        }
    }

    // MARK: - Helpers

    private func resolveTarget(
        window: AXWindowInfo?,
        bundleID: String?,
        overrideScreen: NSScreen? = nil
    ) -> (AXWindowInfo, String, NSScreen)? {
        if let window {
            let bid = bundleID
                ?? NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
                ?? ""
            guard !window.isMinimized, !window.isFullScreen,
                  let screen = overrideScreen ?? AccessibilityBridge.screenContaining(axFrame: window.axFrame)
            else {
                return nil
            }
            return (window, bid, screen)
        }

        guard let front = NSWorkspace.shared.frontmostApplication,
              let bid = front.bundleIdentifier,
              bid != "com.hackedple.win11shell",
              bid != "com.apple.finder",
              let win = AccessibilityBridge.focusedWindow(for: front.processIdentifier),
              !win.isMinimized,
              !win.isFullScreen,
              let screen = overrideScreen ?? AccessibilityBridge.screenContaining(axFrame: win.axFrame)
        else {
            return nil
        }
        return (win, bid, screen)
    }

    private func windowKey(_ win: AXWindowInfo, bundleID: String) -> String {
        "\(win.pid)-\(win.windowID)-\(bundleID)"
    }

    private func centeredRestoreAXFrame(on screen: NSScreen, windowID: CGWindowID, bundleID: String) -> CGRect {
        let maxAX = targetAXFrame(for: .maximized, on: screen, windowID: windowID, bundleID: bundleID)
        let w = (maxAX.width * 0.75).rounded()
        let h = (maxAX.height * 0.75).rounded()
        return CGRect(
            x: (maxAX.minX + (maxAX.width - w) / 2).rounded(),
            y: (maxAX.minY + (maxAX.height - h) / 2).rounded(),
            width: w,
            height: h
        )
    }

    private func isNearAnySnapZone(_ win: AXWindowInfo, on screen: NSScreen, bundleID: String) -> Bool {
        WindowSnapZone.allCases.contains { zone in
            let expected = targetAXFrame(for: zone, on: screen, windowID: win.windowID, bundleID: bundleID)
            return abs(win.axFrame.origin.x - expected.origin.x) < 12
                && abs(win.axFrame.origin.y - expected.origin.y) < 12
                && abs(win.axFrame.width - expected.width) < 12
                && abs(win.axFrame.height - expected.height) < 12
        }
    }

    func screenForMouse(_ point: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) })
            ?? NSScreen.screens.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(point) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
