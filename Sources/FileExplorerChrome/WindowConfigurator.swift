import AppKit
import Combine
import FileExplorerCore
import SwiftUI
import Win11ShellCore

/// Explorer owns only the Dock and menu bar flags while the shell is running.
@MainActor
struct ExplorerMenuPresentation {
    typealias Options = NSApplication.PresentationOptions
    private static let managed: Options = [.hideDock, .hideMenuBar, .autoHideDock, .autoHideMenuBar]
    private static let hidden: Options = [.hideDock, .hideMenuBar]
    private static let autoHidden: Options = [.autoHideDock, .autoHideMenuBar]
    private var previous: Options?
    private var applied: Options?

    static func refreshEvents(in center: NotificationCenter = .default) -> Publishers.MergeMany<NotificationCenter.Publisher> {
        Publishers.MergeMany([
            NSApplication.didBecomeActiveNotification, NSApplication.didChangeScreenParametersNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.willMiniaturizeNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification
        ].map { center.publisher(for: $0) })
    }

    mutating func nextOptions(
        _ current: Options, hide: Bool, fullScreenWindow: Bool, needsMinimizeSupport: Bool = false
    ) -> Options? {
        guard !fullScreenWindow, !current.contains(.fullScreen) else { return nil }
        let flags = current.intersection(Self.managed)
        if hide {
            let desired = needsMinimizeSupport ? Self.autoHidden : Self.hidden
            guard flags != desired else { return nil }
            if previous == nil { previous = flags }
            applied = desired
            // AppKit requires replacing the conflicting flags together.
            return current.subtracting(Self.managed).union(desired)
        }
        defer { previous = nil; applied = nil }
        guard let previous, flags == applied else { return nil }
        return current.subtracting(Self.managed).union(previous)
    }
}

/// AppKit disables both minimize and restore when the Dock is hidden. Keep
/// auto-hide in effect until the last minimized Explorer window returns.
@MainActor
final class ExplorerWindowPresentation {
    private var policy = ExplorerMenuPresentation()
    private let shouldHide: () -> Bool
    private var observer: AnyCancellable?
    private let minimized = NSHashTable<NSWindow>.weakObjects()
    private var pending: [ObjectIdentifier: UUID] = [:]

    init(shouldHide: @escaping () -> Bool) {
        self.shouldHide = shouldHide
        for window in NSApp?.windows ?? [] where window.isMiniaturized {
            minimized.add(window)
        }
        // isMiniaturized can remain false throughout the animation. Keep
        // restore available until AppKit confirms the window is back.
        observer = ExplorerMenuPresentation.refreshEvents()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self else { return }
                if let window = event.object as? NSWindow {
                    switch event.name {
                    case NSWindow.willMiniaturizeNotification, NSWindow.didMiniaturizeNotification:
                        self.pending.removeValue(forKey: ObjectIdentifier(window))
                        self.minimized.add(window)
                    case NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification:
                        self.pending.removeValue(forKey: ObjectIdentifier(window))
                        self.minimized.remove(window)
                    default: break
                    }
                }
                self.update()
            }
    }

    func update() {
        guard let app = NSApp else { return }
        if let options = policy.nextOptions(
            app.presentationOptions, hide: shouldHide(),
            fullScreenWindow: (app.keyWindow ?? app.mainWindow)?.styleMask.contains(.fullScreen) == true,
            needsMinimizeSupport: !pending.isEmpty || !minimized.allObjects.isEmpty
        ) {
            app.presentationOptions = options
        }
    }

    func minimize(_ window: NSWindow) {
        guard window.attachedSheet == nil, !window.isMiniaturized,
              window.styleMask.contains(.miniaturizable), !window.styleMask.contains(.fullScreen) else { return }
        guard shouldHide() else {
            window.miniaturize(nil)
            return
        }
        // AppKit can post screen-change notifications before willMiniaturize.
        // They must not disable the Dock mid-animation.
        let id = ObjectIdentifier(window)
        let request = UUID()
        pending[id] = request
        update()
        if NSApp.presentationOptions.contains(.autoHideDock) {
            // AppKit caches the disabled button on windows created under
            // hideDock. Refresh that capability on this window alone.
            window.styleMask.remove(.miniaturizable)
            window.styleMask.insert(.miniaturizable)
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        }
        window.miniaturize(nil)
        // A declined request sends no notification. Expire only that request
        // so a later minimize of the same window retains its own protection.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.pending[id] == request else { return }
            self.pending.removeValue(forKey: id)
            self.update()
        }
    }
}

/// Win11Shell is an LSUIElement agent. Observe the workspace's full list of
/// running apps once so existing Explorer windows also follow shell restarts.
@MainActor
package final class ShellPresence: ObservableObject {
    static let shared = ShellPresence()
    @Published private(set) var isRunning: Bool
    private var observers = Set<AnyCancellable>()
    private(set) lazy var presentation = ExplorerWindowPresentation { [weak self] in
        guard self?.isRunning == true,
              Bundle.main.bundleIdentifier == Win11Config.default.fileExplorerBundleID else { return false }
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        return global?["_HIHideMenuBar"] as? Bool == true
    }

    package static var quitsWithLastWindow: Bool {
        guard shared.isRunning, let bundleID = Bundle.main.bundleIdentifier else { return false }
        return !Win11ConfigStore().load().keepAliveBundleIDs.contains(bundleID)
    }

    private init() {
        let workspace = NSWorkspace.shared
        let isShell: (NSRunningApplication) -> Bool = { $0.bundleIdentifier == "com.hackedple.win11shell" }
        isRunning = workspace.runningApplications.contains(where: isShell)
        workspace.publisher(for: \.runningApplications, options: [.initial, .new])
            .map { $0.contains(where: isShell) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] running in
                guard let self, self.isRunning != running else { return }
                self.isRunning = running
                self.presentation.update()
            }
            .store(in: &observers)
        presentation.update()
    }
}

/// Per-window state prevents a click in a background tab strip from operating
/// on the key window of a different Explorer session.
@MainActor
final class ExplorerWindowControls: ObservableObject {
    weak var window: NSWindow?
    private let presentation: ExplorerWindowPresentation
    @Published private(set) var isMaximized = false
    private var restoreFrame: NSRect?
    private var rejectedCorrection: (actual: CGRect, target: CGRect)?
    private var notifications: AnyCancellable?
    private var taskbarHeight: CGFloat = 0
    private(set) var shellRunning = false

    init(presentation: ExplorerWindowPresentation = ShellPresence.shared.presentation) {
        self.presentation = presentation
    }

    func attach(_ window: NSWindow?, shellRunning: Bool) {
        guard self.window !== window || shellRunning != self.shellRunning else { return }
        rejectedCorrection = nil
        if self.window !== window {
            self.window = window
            restoreFrame = nil
            notifications = nil
            guard let window else { return }
            notifications = Publishers.MergeMany([
                NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                NSWindow.didEndLiveResizeNotification, NSWindow.didDeminiaturizeNotification
            ].map { NotificationCenter.default.publisher(for: $0, object: window) })
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncState() }
        }
        if shellRunning != self.shellRunning {
            self.shellRunning = shellRunning
            let config = shellRunning ? Win11ConfigStore().load() : .default
            let height = config.taskbarHeight > 0 ? config.taskbarHeight : Win11Config.default.taskbarHeight
            taskbarHeight = shellRunning && !config.taskbarAutoHide ? CGFloat(height) : 0
        }
        DispatchQueue.main.async { [weak self] in self?.syncState() }
    }

    private var workArea: CGRect? {
        window?.screen.flatMap { workArea(on: $0) }
    }

    private func workArea(on screen: NSScreen) -> CGRect? {
        ExplorerWindowDrag.workArea(
            screen: screen.frame, visible: screen.visibleFrame,
            safeTop: screen.safeAreaInsets.top, taskbar: taskbarHeight,
            menuHeight: shellRunning ? CGFloat(Win11Config.default.windowBarHeight) : 0
        )
    }

    private func syncState() {
        guard let window, let area = workArea else { return }
        // A custom title drag already uses the pointer's display. AppKit's
        // window.screen can still be the previous display at a seam.
        if shellRunning, window.isMovable, !window.isMiniaturized,
           !window.styleMask.contains(.fullScreen), window.attachedSheet == nil {
            let corrected = ExplorerWindowDrag.belowMenu(
                window.frame, in: area, minimumHeight: window.minSize.height, resizing: window.inLiveResize
            )
            // Native frame constraints may reject the correction and still
            // post a resize notification. Wait for a different frame then.
            if corrected == window.frame {
                rejectedCorrection = nil
            } else if rejectedCorrection?.actual != window.frame || rejectedCorrection?.target != corrected {
                window.setFrame(corrected, display: true, animate: false)
                rejectedCorrection = window.frame == corrected ? nil : (window.frame, corrected)
            }
        }
        let frame = window.frame
        let fillsArea = abs(frame.minX - area.minX) < 2 && abs(frame.minY - area.minY) < 2
            && abs(frame.maxX - area.maxX) < 2 && abs(frame.maxY - area.maxY) < 2
        let maximized = fillsArea || window.styleMask.contains(.fullScreen)
        if maximized != isMaximized { isMaximized = maximized }
        if !maximized && !window.inLiveResize { restoreFrame = frame }
    }

    func toggleMaximize() {
        guard let window, window.attachedSheet == nil, window.styleMask.contains(.resizable),
              let area = workArea else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }
        syncState()
        if isMaximized {
            let fallback = area.insetBy(dx: area.width / 8, dy: area.height / 8)
            let saved = restoreFrame.flatMap { area.intersects($0) ? $0 : nil } ?? fallback
            let destination = ExplorerWindowDrag.belowMenu(
                saved, in: area, minimumHeight: window.minSize.height, resizing: false
            )
            window.setFrame(destination, display: true, animate: false)
        } else {
            window.setFrame(area, display: true, animate: false)
        }
        syncState()
    }

    func snap(to zone: WindowSnapZone) {
        guard let window, window.attachedSheet == nil, window.styleMask.contains(.resizable),
              !window.styleMask.contains(.fullScreen), let area = workArea else { return }
        syncState()
        let frame = ExplorerWindowDrag.snap(zone, in: area, minimum: window.minSize)
        window.setFrame(frame, display: true, animate: false)
        syncState()
    }

    func beginDrag(at point: CGPoint) -> ExplorerWindowDrag? {
        guard let window, window.attachedSheet == nil, !window.styleMask.contains(.fullScreen),
              let area = workArea else { return nil }
        syncState()
        let fallback = area.insetBy(dx: area.width / 8, dy: area.height / 8)
        return ExplorerWindowDrag(
            start: point, frame: window.frame, minimum: window.minSize,
            restoreSize: isMaximized ? (restoreFrame ?? fallback).size : nil
        )
    }

    func dragPlacement(_ drag: ExplorerWindowDrag, at point: CGPoint) -> ExplorerWindowDrag.Placement? {
        let screens = NSScreen.screens
        // A point exactly at the outer top or right edge can fall outside
        // CGRect.contains. Prefer an exact match first on a shared edge.
        guard let screen = screens.first(where: { $0.frame.contains(point) })
                ?? screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }),
              let area = workArea(on: screen) else { return nil }
        return drag.placement(at: point, screen: screen.frame, area: area)
    }

    func move(to destination: CGRect) {
        guard let window, window.attachedSheet == nil, !window.styleMask.contains(.fullScreen),
              window.frame != destination else { return }
        if window.frame.size == destination.size {
            window.setFrameOrigin(destination.origin)
        } else {
            // Restore a maximized window once or apply the final edge snap.
            window.setFrame(destination, display: true, animate: false)
        }
    }

    func finishDrag(_ placement: ExplorerWindowDrag.Placement) {
        move(to: placement.snapFrame ?? placement.movingFrame)
        syncState()
    }

    func close() { window?.performClose(nil) }
    func minimize() {
        if let window { presentation.minimize(window) }
    }
}

/// Only main Explorer windows receive the integrated caption.
public struct WindowConfigurator: NSViewRepresentable {
    public let store: ExplorerStore
    @ObservedObject private var shell = ShellPresence.shared
    private let controls: ExplorerWindowControls?

    public init(store: ExplorerStore) {
        self.store = store
        self.controls = nil
    }

    init(store: ExplorerStore, controls: ExplorerWindowControls) {
        self.store = store
        self.controls = controls
    }

    public func makeNSView(context: Context) -> WindowConfiguratorNSView {
        let view = WindowConfiguratorNSView()
        view.theme = store.settings.theme
        view.controls = controls
        view.shellRunning = shell.isRunning
        return view
    }

    public func updateNSView(_ nsView: WindowConfiguratorNSView, context: Context) {
        nsView.theme = store.settings.theme
        nsView.shellRunning = shell.isRunning
        nsView.applyWindowConfiguration()
    }
}

public final class WindowConfiguratorNSView: NSView {
    weak var controls: ExplorerWindowControls?
    var shellRunning = false
    var theme: AppTheme = .system

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyWindowConfiguration()
    }

    func applyWindowConfiguration() {
        controls?.attach(window, shellRunning: shellRunning)
        guard let window else { return }
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 920, height: 580)

        for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(buttonType)?.isHidden = controls != nil
        }

        let targetAppearance: NSAppearance?
        switch theme {
        case .system:
            targetAppearance = nil
        case .light:
            targetAppearance = NSAppearance(named: .aqua)
        case .dark:
            targetAppearance = NSAppearance(named: .darkAqua)
        }
        if window.appearance != targetAppearance {
            window.appearance = targetAppearance
        }
    }
}
