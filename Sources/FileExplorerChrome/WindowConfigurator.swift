import AppKit
import Combine
import FileExplorerCore
import SwiftUI
import Win11ShellCore

/// Win11Shell is an LSUIElement agent. Observe the workspace's full list of
/// running apps once so existing Explorer windows also follow shell restarts.
@MainActor
package final class ShellPresence: ObservableObject {
    static let shared = ShellPresence()
    @Published private(set) var isRunning: Bool {
        didSet { updatePresentation() }
    }
    private var activationObserver: AnyCancellable?
    private var ownsPresentation = false

    package static var quitsWithLastWindow: Bool {
        guard shared.isRunning, let bundleID = Bundle.main.bundleIdentifier else { return false }
        return !Win11ConfigStore().load().keepAliveBundleIDs.contains(bundleID)
    }

    private init() {
        let workspace = NSWorkspace.shared
        let isShell: (NSRunningApplication) -> Bool = { $0.bundleIdentifier == "com.hackedple.win11shell" }
        isRunning = workspace.runningApplications.contains(where: isShell)
        workspace.publisher(for: \.runningApplications, options: [.new])
            .map { $0.contains(where: isShell) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .assign(to: &$isRunning)
        activationObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.updatePresentation() }
        updatePresentation()
    }

    /// Only Explorer can set presentation options for its own windows. Prevent
    /// AppKit from revealing the menu at the top of a maximized tab strip.
    /// Leave standalone launches, other apps and native fullscreen alone.
    private func updatePresentation() {
        guard Bundle.main.bundleIdentifier == Win11Config.default.fileExplorerBundleID,
              let app = NSApp, !app.presentationOptions.contains(.fullScreen) else { return }
        let hide = isRunning && UserDefaults.standard.bool(forKey: "_HIHideMenuBar")
        let options: NSApplication.PresentationOptions = [.hideDock, .hideMenuBar]
        if hide && app.presentationOptions.isEmpty {
            app.presentationOptions = options
            ownsPresentation = true
        } else if !hide && ownsPresentation {
            if app.presentationOptions == options { app.presentationOptions = [] }
            ownsPresentation = false
        }
    }
}

/// Per-window state prevents a click in a background tab strip from operating
/// on the key window of a different Explorer session.
@MainActor
final class ExplorerWindowControls: ObservableObject {
    weak var window: NSWindow?
    @Published private(set) var isMaximized = false
    private var restoreFrame: NSRect?
    private var notifications: AnyCancellable?
    private var taskbarHeight: CGFloat = 0
    var shellRunning: Bool { taskbarHeight > 0 }

    func attach(_ window: NSWindow?, shellRunning: Bool) {
        guard self.window !== window || shellRunning != (taskbarHeight > 0) else { return }
        if self.window !== window {
            self.window = window
            restoreFrame = nil
            notifications = nil
            guard let window else { return }
            notifications = Publishers.MergeMany([
                NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification
            ].map { NotificationCenter.default.publisher(for: $0, object: window) })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncState() }
        }
        if shellRunning != (taskbarHeight > 0) {
            let height = shellRunning ? Win11ConfigStore().load().taskbarHeight : 0
            taskbarHeight = shellRunning ? CGFloat(height > 0 ? height : Win11Config.default.taskbarHeight) : 0
        }
        DispatchQueue.main.async { [weak self] in self?.syncState() }
    }

    private var workArea: CGRect? {
        window?.screen.flatMap { workArea(on: $0) }
    }

    private func workArea(on screen: NSScreen) -> CGRect? {
        ExplorerWindowDrag.workArea(
            screen: screen.frame, visible: screen.visibleFrame,
            safeTop: screen.safeAreaInsets.top, taskbar: taskbarHeight
        )
    }

    private func syncState() {
        guard let window, let area = workArea else { return }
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
            let destination = restoreFrame.flatMap { area.intersects($0) ? $0 : nil } ?? fallback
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
    func minimize() { window?.miniaturize(nil) }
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
