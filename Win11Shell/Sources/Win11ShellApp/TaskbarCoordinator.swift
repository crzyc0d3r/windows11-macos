import AppKit
@preconcurrency import ScreenCaptureKit
import SwiftUI
import Win11ShellCore

@MainActor
public final class TaskbarCoordinator {
    private let model: RunningAppsModel
    private let system: SystemControlsBridge
    private let startMenu: StartMenuController
    private let quickSettings: QuickSettingsController
    private let calendarFlyout: CalendarFlyoutController
    private let auxFlyouts: AuxiliaryFlyoutsController
    private let hoverPreview: TaskbarHoverPreviewController
    private let showDesktop: ShowDesktopController

    private var panels: [CGDirectDisplayID: NonActivatingFloatingPanel] = [:]
    private var menuBarCovers: [CGDirectDisplayID: MenuBarCover] = [:]
    private var screenFramesAX: [CGRect] = []
    private let pointerGuard = MenuBarPointerGuard()
    let snips = SnippingTray()
    var onWindowSnapshot: (([OnScreenWindowSnapshot]) -> Void)?
    var isMaximizedCaptionAtPoint: (CGPoint) -> Bool = { _ in false }

    func titleDragEnded(at point: CGPoint) {
        pointerGuard.titleDragEnded(at: point)
    }
    private var autoHideTimer: Timer?
    private var isAutoHidden = false

    public init(
        model: RunningAppsModel,
        system: SystemControlsBridge,
        startMenu: StartMenuController,
        quickSettings: QuickSettingsController,
        calendarFlyout: CalendarFlyoutController,
        auxFlyouts: AuxiliaryFlyoutsController,
        hoverPreview: TaskbarHoverPreviewController,
        showDesktop: ShowDesktopController
    ) {
        self.model = model
        self.system = system
        self.startMenu = startMenu
        self.quickSettings = quickSettings
        self.calendarFlyout = calendarFlyout
        self.auxFlyouts = auxFlyouts
        self.hoverPreview = hoverPreview
        self.showDesktop = showDesktop

        rebuildPanels()
        NSNotificationCenterObservers()
        startAutoHideAndFullscreenLoop()
    }

    private func NSNotificationCenterObservers() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rebuildPanels()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateVisibility(refreshWallpaper: true)
            }
        }
    }

    public func rebuildPanels() {
        for (_, p) in panels {
            p.orderOut(nil)
        }
        panels.removeAll()

        let height = CGFloat(model.config.taskbarHeight)
        for screen in NSScreen.screens {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                continue
            }
            let frame = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: height)
            let p = NonActivatingFloatingPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true

            p.contentView = NSHostingView(rootView: TaskbarView(
                width: screen.frame.width,
                snips: snips,
                model: model,
                system: system,
                onStartClick: { [weak self] in
                    self?.quickSettings.dismiss()
                    self?.calendarFlyout.dismiss()
                    self?.auxFlyouts.dismiss()
                    self?.startMenu.toggle(on: screen)
                },
                onWidgetsClick: { [weak self] in
                    self?.startMenu.dismiss()
                    self?.quickSettings.dismiss()
                    self?.calendarFlyout.dismiss()
                    self?.auxFlyouts.show(mode: .widgets, on: screen)
                },
                onStatusItemClick: { [weak self] extra in
                    self?.dismissAllFlyouts()
                    self?.model.activateTrayExtra(extra)
                },
                onTrayOverflowClick: { [weak self] in
                    self?.startMenu.dismiss()
                    self?.quickSettings.dismiss()
                    self?.calendarFlyout.dismiss()
                    self?.auxFlyouts.show(mode: .trayOverflow, on: screen)
                },
                onQuickSettingsClick: { [weak self] in
                    self?.startMenu.dismiss()
                    self?.calendarFlyout.dismiss()
                    self?.auxFlyouts.dismiss()
                    self?.quickSettings.toggle(on: screen)
                },
                onClockClick: { [weak self] in
                    self?.startMenu.dismiss()
                    self?.quickSettings.dismiss()
                    self?.auxFlyouts.dismiss()
                    self?.calendarFlyout.toggle(on: screen)
                },
                onShowDesktopClick: { [weak self] in
                    self?.dismissAllFlyouts()
                    self?.showDesktop.toggleShowDesktop()
                },
                onTaskbarSettingsClick: { [weak self] in
                    self?.startMenu.dismiss()
                    self?.quickSettings.dismiss()
                    self?.calendarFlyout.dismiss()
                    self?.auxFlyouts.show(mode: .taskbarSettings, on: screen)
                },
                onHoverAppIcon: { [weak self] item, hovering, rect in
                    self?.hoverPreview.handleHover(item: item, hovering: hovering, anchorScreenRect: rect)
                },
                onAppClicked: { [weak self] item, isMiddle in
                    self?.hoverPreview.dismissImmediately()
                    self?.dismissAllFlyouts()
                    self?.model.launchOrActivate(bundleID: item.bundleID, forceNewWindow: isMiddle)
                }
            ))
            p.orderFrontRegardless()
            panels[displayID] = p
        }
        // Screen changes can move a menu between displays.
        updateVisibility(refreshWallpaper: true)
        for id in Array(menuBarCovers.keys) where panels[id] == nil {
            menuBarCovers.removeValue(forKey: id)?.hide()
        }
        ShellLogger.log("Taskbar panels created: \(panels.count) screen(s), height=\(Int(height))pt, level=statusBar")
    }

    // Fullscreen apps keep every pixel of their content, with the same edge guard.
    func guardedMouseLocation(_ point: CGPoint, draggingWindow: Bool, deltaY: Int64) -> CGPoint? {
        guard system.topMenuBarHidden, model.config.showWindowChromeBar else { return nil }
        return pointerGuard.guardedLocation(
            for: point, screenFramesAX: screenFramesAX, draggingWindow: draggingWindow, deltaY: deltaY,
            isMaximizedCaptionAtPoint: isMaximizedCaptionAtPoint
        )
    }

    private func dismissAllFlyouts() {
        startMenu.dismiss()
        quickSettings.dismiss()
        calendarFlyout.dismiss()
        auxFlyouts.dismiss()
    }

    private func startAutoHideAndFullscreenLoop() {
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateVisibility() }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoHideTimer = timer
    }

    private func updateVisibility(refreshWallpaper: Bool = false) {
        let mouse = NSEvent.mouseLocation
        let height = CGFloat(model.config.taskbarHeight)
        let primaryH = AccessibilityBridge.primaryScreenHeight()
        var menuFrames: [(frame: CGRect, layer: Int)] = []
        let snapshots = AccessibilityBridge.onScreenNormalWindows(onMenuFrame: {
            menuFrames.append(($0, $1))
        })
        onWindowSnapshot?(snapshots)
        let windowFrames = snapshots.compactMap { snapshot -> CGRect? in
            let own = snapshot.pid == getpid()
            guard MenuBarEdgeGuard.protectsWindowContent(
                isShell: own, ignoresMouseEvents: own &&
                    NSApp.window(withWindowNumber: Int(snapshot.windowID))?.ignoresMouseEvents == true
            ) else { return nil }
            return WindowChromeGeometry.axRectToCocoa(snapshot.axBounds, primaryScreenHeight: primaryH)
        }
        screenFramesAX = NSScreen.screens.map {
            WindowChromeGeometry.cocoaRectToAX($0.frame, primaryScreenHeight: primaryH)
        }
        let protectEdge = system.topMenuBarHidden && model.config.showWindowChromeBar
        var revealedBands: [CGRect] = []

        for screen in NSScreen.screens {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let panel = panels[displayID]
            else {
                continue
            }

            let fullscreen = windowFrames.first(where: { $0.intersects(screen.frame) }).map {
                WindowChromeGeometry.isFullscreenWindow($0, on: screen.frame)
            } ?? false

            if protectEdge,
               let frame = MenuBarEdgeGuard.coverFrame(
                screenFrameCocoa: screen.frame, safeAreaTopInset: screen.safeAreaInsets.top,
                barHeight: CGFloat(model.config.windowBarHeight)
               ) {
                let band = WindowChromeGeometry.cocoaRectToAX(frame, primaryScreenHeight: primaryH)
                let menuVisible = MenuBarEdgeGuard.containsNativeMenu(
                    in: band, surfacesAX: menuFrames, statusLayer: NSWindow.Level.statusBar.rawValue
                )
                // Recovery applies even over wallpaper. A cover can conceal
                // a menu without actually dismissing it in Window Server.
                if menuVisible { revealedBands.append(band) }
                if !fullscreen && (screen.safeAreaInsets.top > 1 || MenuBarEdgeGuard.canCoverDesktop(frame, windows: windowFrames)) {
                    let cover = menuBarCovers[displayID] ?? MenuBarCover(frame: frame)
                    menuBarCovers[displayID] = cover
                    cover.update(
                        displayID: displayID, screen: screen, frame: frame, bandAX: band,
                        menuVisible: menuVisible,
                        menuBackdrop: menuFrames.contains { surface in
                            surface.layer == NSWindow.Level.mainMenu.rawValue &&
                                surface.frame.intersection(band).width > 0 &&
                                surface.frame.intersection(band).height > 2
                        },
                        refreshWallpaper: refreshWallpaper,
                        canCapture: system.hasScreenRecordingPermission
                    )
                } else {
                    // A maximized or snapped window owns these pixels. Keep its
                    // real controls usable even if the OS reveals a menu here.
                    menuBarCovers[displayID]?.hide(invalidate: refreshWallpaper || !system.hasScreenRecordingPermission)
                }
            } else {
                menuBarCovers[displayID]?.hide()
            }

            if fullscreen {
                if panel.isVisible { panel.orderOut(nil) }
                continue
            }
            guard !model.isUserInteractingWithWindow else { continue }
            if model.config.taskbarAutoHide {
                let nearBottom = screen.frame.contains(CGPoint(x: mouse.x, y: screen.frame.minY + 1))
                    && mouse.y <= screen.frame.minY + (isAutoHidden ? 4 : height + 8)
                let flyoutOpen = startMenu.isVisible || quickSettings.isVisible || calendarFlyout.isVisible || auxFlyouts.isVisible
                let shouldShow = nearBottom || flyoutOpen
                isAutoHidden = !shouldShow

                let targetY = shouldShow ? screen.frame.minY : (screen.frame.minY - height + 2)
                let targetFrame = NSRect(x: screen.frame.minX, y: targetY, width: screen.frame.width, height: height)
                if panel.frame != targetFrame {
                    panel.setFrame(targetFrame, display: true)
                }
                if !panel.isVisible {
                    panel.orderFrontRegardless()
                }
            } else {
                let targetFrame = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: height)
                if panel.frame != targetFrame {
                    panel.setFrame(targetFrame, display: true)
                }
                if !panel.isVisible {
                    panel.orderFrontRegardless()
                }
            }
        }
        pointerGuard.update(
            protectEdge && system.hasAccessibilityPermission && !snips.isSelecting ? screenFramesAX : [],
            revealedBands: revealedBands,
            interacting: model.isUserInteractingWithWindow || NSEvent.pressedMouseButtons != 0,
            isMaximizedCaptionAtPoint: isMaximizedCaptionAtPoint
        )
    }
}

/// Above the native menu and status items, below the shell's window controls.
@MainActor
private final class MenuBarCover {
    private let panel: NonActivatingFloatingPanel
    private let imageView = NSImageView()
    private var bandAX: CGRect?
    private var wallpaperURL: URL?
    private var refresh: Task<Void, Never>?
    private var nextWallpaperCheck: TimeInterval = 0
    private var captureEnabled = false
    private var matchesDesktop = false
    private var didVerifyDesktop = false

    init(frame: CGRect) {
        panel = NonActivatingFloatingPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.allowsNotchAreaPlacement = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.backgroundColor = .black
        panel.isOpaque = true
        panel.hasShadow = false
        // A caption or Explorer tab can move under the cover between polls.
        panel.ignoresMouseEvents = true
        imageView.imageScaling = .scaleAxesIndependently
        panel.contentView = imageView
    }

    func hide(invalidate: Bool = true) {
        // Retain the verified strip across temporary overlap. A recording
        // border or a caption may prevent a second clean sample for minutes.
        if invalidate {
            bandAX = nil
            imageView.image = nil
            matchesDesktop = false
        }
        refresh?.cancel()
        refresh = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    func update(
        displayID: CGDirectDisplayID, screen: NSScreen, frame: CGRect, bandAX: CGRect,
        menuVisible: Bool, menuBackdrop: Bool, refreshWallpaper: Bool, canCapture: Bool
    ) {
        let changed = self.bandAX != bandAX || panel.frame != frame
        self.bandAX = bandAX
        if panel.frame != frame { panel.setFrame(frame, display: true) }

        let notched = screen.safeAreaInsets.top > 1
        let enabled = !notched && canCapture
        let now = ProcessInfo.processInfo.systemUptime
        if changed || refreshWallpaper || enabled != captureEnabled || now >= nextWallpaperCheck {
            nextWallpaperCheck = now + 10
            let url = enabled ? NSWorkspace.shared.desktopImageURL(for: screen) : nil
            if changed || refreshWallpaper || enabled != captureEnabled || url != wallpaperURL ||
                imageView.image == nil {
                refresh?.cancel()
                captureEnabled = enabled
                if changed || refreshWallpaper || url != wallpaperURL || !enabled {
                    imageView.image = nil
                    matchesDesktop = false
                }
                wallpaperURL = url
                if enabled && !menuVisible && !menuBackdrop {
                    refresh = Task { [weak self] in
                        let image = await Self.unobstructedDesktop(in: bandAX, displayID: displayID)
                        guard !Task.isCancelled, let self else { return }
                        guard let image else {
                            self.nextWallpaperCheck = ProcessInfo.processInfo.systemUptime + 1
                            return
                        }
                        self.matchesDesktop = true
                        self.imageView.image = NSImage(cgImage: image, size: frame.size)
                        if !self.didVerifyDesktop {
                            self.didVerifyDesktop = true
                            ShellLogger.log("Verified unobstructed top edge for display \(displayID) at \(image.width)x\(image.height)")
                        }
                    }
                } else if enabled {
                    nextWallpaperCheck = now + 1
                }
            }
        }

        let needed = MenuBarEdgeGuard.shouldShowCover(
            notched: notched, hasImage: imageView.image != nil,
            matchesDesktop: matchesDesktop, menuVisible: menuVisible
        )
        if needed && !panel.isVisible { panel.orderFrontRegardless() }
        if !needed && panel.isVisible { panel.orderOut(nil) }
    }

    /// Capture the actual composited pixels, including the wallpaper's top
    /// gradient. Reject any menu, dimmer, app or panel before AND after capture.
    private static func unobstructedDesktop(in band: CGRect, displayID: CGDirectDisplayID) async -> CGImage? {
        func clear() -> Bool {
            guard let rows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]] else { return false }
            return !rows.contains { row in
                guard let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
                      let layer = row[kCGWindowLayer as String] as? Int,
                      layer >= 0, layer < Int(CGWindowLevelForKey(.cursorWindow)),
                      let bounds = row[kCGWindowBounds as String] as? [String: Any],
                      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
                else { return false }
                let overlap = frame.intersection(band)
                return overlap.width > 0 && overlap.height > 0
            }
        }
        guard clear() else { return nil }
        let image: CGImage?
        if #available(macOS 26, *) {
            let config = SCScreenshotConfiguration()
            config.showsCursor = false
            config.displayIntent = .local
            config.dynamicRange = .sdr
            image = try? await SCScreenshotManager.captureScreenshot(rect: band, configuration: config).sdrImage
        } else if #available(macOS 15.2, *) {
            image = try? await SCScreenshotManager.captureImage(in: band)
        } else {
            image = await desktopStrip(displayID: displayID, bandAX: band)
        }
        guard !Task.isCancelled, clear() else { return nil }
        return image
    }

    /// macOS 15.0–15.1 need a display filter for the same unobstructed crop.
    private static func desktopStrip(displayID: CGDirectDisplayID, bandAX: CGRect) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              !Task.isCancelled,
              let display = content.displays.first(where: { $0.displayID == displayID }),
              display.frame.contains(bandAX) else { return nil }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.sourceRect = bandAX.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int((bandAX.width * scale).rounded())
        config.height = Int((bandAX.height * scale).rounded())
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              !Task.isCancelled else { return nil }
        return image
    }
}

private struct TaskbarView: View {
    private static let spotlightURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Spotlight")
    let width: CGFloat
    let snips: SnippingTray
    let model: RunningAppsModel
    let system: SystemControlsBridge
    let onStartClick: () -> Void
    let onWidgetsClick: () -> Void
    let onStatusItemClick: (TrayExtraItem) -> Void
    let onTrayOverflowClick: () -> Void
    let onQuickSettingsClick: () -> Void
    let onClockClick: () -> Void
    let onShowDesktopClick: () -> Void
    let onTaskbarSettingsClick: () -> Void
    let onHoverAppIcon: (TaskbarAppItem, Bool, NSRect) -> Void
    let onAppClicked: (TaskbarAppItem, Bool) -> Void

    var body: some View {
        let permissionsMissing = !system.hasAccessibilityPermission || !system.hasInputMonitoringPermission
        let spotlight = model.trayExtras.first { $0.systemSymbol == "magnifyingglass" }
        let inline = model.trayExtras.filter(\.showsInline)
        let layout = TaskbarLayout(
            width: width, alignment: model.config.taskbarAlignment,
            appCount: model.taskbarItems.count, extraCount: inline.count,
            showsWidgets: model.config.showWidgetsButton, showsPermissionWarning: permissionsMissing,
            showsSpotlightShortcut: spotlight != nil || Self.spotlightURL != nil,
            showsSnip: snips.isVisible
        )
        let extras = inline.suffix(layout.visibleExtras)
        ZStack(alignment: .leading) {
            AcrylicBackground(material: .hudWindow)
                .overlay(
                    Rectangle()
                        .frame(height: 0.75)
                        .foregroundStyle(Color.white.opacity(0.16)),
                    alignment: .top
                )

            HStack(spacing: 6) {
                if model.config.taskbarAlignment == .center && model.config.showWidgetsButton {
                    WidgetsChipButton(system: system, action: onWidgetsClick)
                        .padding(.leading, 8)
                }
                Spacer(minLength: 0)

                // Right System Tray + Clock + Show Desktop Sliver
                HStack(spacing: 4) {
                    if snips.isVisible { SnippingTrayButton(tray: snips) }
                    if permissionsMissing {
                        Button(action: onQuickSettingsClick) {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                Text("Permissions")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.yellow.opacity(0.9)))
                        }
                        .buttonStyle(.plain)
                        .help("Accessibility or Input Monitoring permission missing — click to open Quick Settings")
                    }

                    TaskbarTrayButton(symbol: "chevron.up", action: onTrayOverflowClick)
                        .help("Show all status items")

                    if layout.visibleExtras > 0 {
                        HStack(spacing: 0) {
                            ForEach(extras) { item in
                                TrayExtraButton(item: item) { onStatusItemClick(item) }
                            }
                        }
                    }

                    if spotlight != nil || Self.spotlightURL != nil {
                        TaskbarTrayButton(symbol: "magnifyingglass") {
                            if let spotlight {
                                onStatusItemClick(spotlight)
                            } else if let url = Self.spotlightURL {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .help("Spotlight Search")
                        .accessibilityLabel("Spotlight Search")
                    }

                    Button(action: onQuickSettingsClick) {
                        HStack(spacing: 7) {
                            Image(systemName: system.wifiOn ? "wifi" : "wifi.slash")
                                .font(.system(size: 12))
                            Image(systemName: system.isMuted || system.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 12))
                            if system.battery.present {
                                Image(systemName: system.battery.isCharging ? "battery.100.bolt" : "battery.100")
                                    .font(.system(size: 12))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.001)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Quick Settings (Win+A)")

                    ClockButtonView(action: onClockClick)

                    ShowDesktopSliver(action: onShowDesktopClick)
                }
                .padding(.trailing, 2)
            }

            Group {
                if layout.scrollApps {
                    ScrollView(.horizontal, showsIndicators: false) { centerCluster }
                        .frame(height: 38)
                } else {
                    centerCluster
                }
            }
            .frame(width: layout.appWidth, alignment: .leading)
            .padding(.leading, layout.appOrigin)
        }
        .frame(width: width, height: CGFloat(model.config.taskbarHeight))
        .contextMenu {
            Button("Taskbar settings", action: onTaskbarSettingsClick)
            Button("Task Manager") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            Divider()
            Button("Show Desktop", action: onShowDesktopClick)
        }
    }

    private var centerCluster: some View {
        HStack(spacing: 4) {
            // Start Button
            TaskbarGlyphButton(action: onStartClick) {
                Win11LogoGlyph(size: 19)
            }
            .help("Start (Win)")

            ForEach(model.taskbarItems) { item in
                TaskbarAppIconButton(
                    item: item,
                    model: model,
                    onClick: { isMiddle in
                        onAppClicked(item, isMiddle)
                    },
                    onHoverWithRect: { hovering, rect in
                        onHoverAppIcon(item, hovering, rect)
                    }
                )
            }
        }
        .padding(.horizontal, 8)
    }
}

private struct TaskbarGlyphButton<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content()
                .frame(width: 40, height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovered ? Color.primary.opacity(0.11) : .clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct TaskbarAppIconButton: View {
    let item: TaskbarAppItem
    let model: RunningAppsModel
    let onClick: (Bool) -> Void
    let onHoverWithRect: (Bool, NSRect) -> Void

    @State private var hovered = false
    @State private var hostView: NSView?

    var body: some View {
        Button {
            onClick(false)
        } label: {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(item.isActive ? Color.primary.opacity(0.13) : (hovered ? Color.primary.opacity(0.09) : .clear))
                    .frame(width: 40, height: 38)

                Image(nsImage: item.icon)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .padding(.bottom, 7)

                if item.isRunning {
                    Capsule()
                        .fill(item.isActive ? Color.accentColor : Color.secondary)
                        .frame(width: item.isActive ? 16 : 6, height: 3)
                        .padding(.bottom, 2)
                }
            }
        }
        .buttonStyle(.plain)
        .background(TaskbarAnchorFinder(viewRef: $hostView, onMiddleClick: { onClick(true) }))
        .onHover { isHovering in
            hovered = isHovering
            if let hostView, let win = hostView.window {
                let rectInWin = hostView.convert(hostView.bounds, to: nil)
                let screenRect = win.convertToScreen(rectInWin)
                onHoverWithRect(isHovering, screenRect)
            }
        }
        .help(item.name)
        .contextMenu {
            Button(item.isRunning ? "New window" : "Open") {
                model.launchOrActivate(bundleID: item.bundleID, forceNewWindow: item.isRunning)
            }
            if let pid = item.pid {
                let wins = AccessibilityBridge.standardWindows(for: pid)
                if !wins.isEmpty {
                    Divider()
                    ForEach(Array(wins.prefix(6).enumerated()), id: \.offset) { _, w in
                        Button(w.title.isEmpty ? item.name : w.title) {
                            AccessibilityBridge.focusWindow(w)
                        }
                    }
                }
            }
            Divider()
            Button(item.isPinned ? "Unpin from taskbar" : "Pin to taskbar") {
                model.togglePin(bundleID: item.bundleID)
            }
            if item.isRunning, let pid = item.pid, let app = NSRunningApplication(processIdentifier: pid) {
                Divider()
                Button("Close all windows / Quit") {
                    app.terminate()
                }
            }
        }
    }
}

private struct TaskbarAnchorFinder: NSViewRepresentable {
    @Binding var viewRef: NSView?
    let onMiddleClick: () -> Void

    func makeNSView(context: Context) -> MiddleClickCaptureView {
        let v = MiddleClickCaptureView()
        v.onMiddleClick = onMiddleClick
        DispatchQueue.main.async { viewRef = v }
        return v
    }

    func updateNSView(_ nsView: MiddleClickCaptureView, context: Context) {
        nsView.onMiddleClick = onMiddleClick
    }
}

private final class MiddleClickCaptureView: NSView {
    var onMiddleClick: (() -> Void)?

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            onMiddleClick?()
        } else {
            super.otherMouseDown(with: event)
        }
    }
}

private struct WidgetsChipButton: View {
    let system: SystemControlsBridge
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text("CPU \(system.stats.cpuPercent)%")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(String(format: "%.0f GB", system.stats.memoryUsedGB))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovered ? Color.primary.opacity(0.10) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct TrayExtraIcon: View {
    let item: TrayExtraItem
    let size: CGFloat

    var body: some View {
        Group {
            if let symbol = item.systemSymbol {
                Image(systemName: symbol).resizable().scaledToFit().padding(1)
            } else if let icon = item.icon {
                Image(nsImage: icon).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
    }
}

private struct TrayExtraButton: View {
    let item: TrayExtraItem
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            TrayExtraIcon(item: item, size: 17)
                .frame(width: TaskbarLayout.statusItemWidth, height: 34)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovered ? Color.primary.opacity(0.12) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label)
        .help(item.label)
        .onHover { hovered = $0 }
    }
}

private struct TaskbarTrayButton: View {
    let symbol: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 34)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovered ? Color.primary.opacity(0.10) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct ClockButtonView: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            Button(action: action) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11.5, weight: .medium))
                    Text(context.date.formatted(date: .numeric, time: .omitted))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovered ? Color.primary.opacity(0.10) : .clear))
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .help("Date and Time (Win+N)")
        }
    }
}

private struct ShowDesktopSliver: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(Color.primary.opacity(hovered ? 0.45 : 0.18))
                    .frame(width: 1, height: 18)
                Color.clear.frame(width: 7, height: 38)
            }
            .background(hovered ? Color.primary.opacity(0.10) : .clear)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Show Desktop (Win+D)")
    }
}
