import AppKit
import ApplicationServices
import Foundation
import Observation
import Win11ShellCore

public struct TaskbarAppItem: Identifiable, @unchecked Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public let name: String
    public let icon: NSImage
    public let isPinned: Bool
    public let isRunning: Bool
    public let isActive: Bool
    public let pid: pid_t?
    public let windowCount: Int
    public let appURL: URL?
}

public struct RecentFileItem: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let name: String
    public let folderName: String
    public let url: URL
    public let modifiedAt: Date
}

@MainActor
@Observable
public final class RunningAppsModel {
    public var taskbarItems: [TaskbarAppItem] = []
    public var installedApps: [InstalledAppEntry] = []
    public var recentFiles: [RecentFileItem] = []
    public var trayExtras: [TrayExtraItem] = []
    public var frontmostBundleID: String?
    public var frontmostPID: pid_t?
    public var isUserInteractingWithWindow: Bool = false
    public var onLaunchSnippingTool: (@MainActor () -> Void)?
    public var onWindowsMutated: (@MainActor () -> Void)?

    private let configStore: Win11ConfigStore
    @ObservationIgnored private var lastTrayExtrasRefreshAt: TimeInterval = 0
    @ObservationIgnored private var refreshingTrayExtras = false
    @ObservationIgnored private var refreshingRecentFiles = false
    @ObservationIgnored private var refreshingCatalog = false
    public var config: Win11Config {
        didSet {
            try? configStore.save(config)
            refreshTaskbarItems()
        }
    }

    private var observers: [NSObjectProtocol] = []
    private var refreshTimer: Timer?

    public init(configStore: Win11ConfigStore) {
        self.configStore = configStore
        self.config = configStore.load()
        refreshInstalledApps()
        refreshAll()
        startObserving()
    }

    private func startObserving() {
        let nc = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification
        ]
        for name in names {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshAll(forceTrayExtras: name == NSWorkspace.didLaunchApplicationNotification
                        || name == NSWorkspace.didTerminateApplicationNotification)
                }
            }
            observers.append(obs)
        }

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAll()
            }
        }
    }

    public func refreshAll(forceTrayExtras: Bool = false) {
        guard !isUserInteractingWithWindow else { return }
        refreshTaskbarItems()
        refreshTrayExtras(force: forceTrayExtras)
    }

    private func refreshTrayExtras(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !refreshingTrayExtras,
              force || lastTrayExtrasRefreshAt == 0 || now - lastTrayExtrasRefreshAt >= 5 else { return }
        lastTrayExtrasRefreshAt = now
        refreshingTrayExtras = true
        Task { [weak self] in
            let extras = await AccessibilityBridge.readTrayExtras()
            self?.refreshingTrayExtras = false
            if self?.trayExtras.isEmpty == true, !extras.isEmpty {
                let systemCount = extras.filter { $0.bundleID.lowercased().hasPrefix("com.apple.") }.count
                ShellLogger.log("Taskbar status items ready (system=\(systemCount), apps=\(extras.count - systemCount))")
            }
            self?.trayExtras = extras
        }
    }

    public func activateTrayExtra(_ extra: TrayExtraItem) {
        Task { [weak self] in
            if !(await AccessibilityBridge.activateTrayExtra(extra)) {
                self?.refreshTrayExtras(force: true)
            }
        }
    }

    public func refreshInstalledApps() {
        guard !refreshingCatalog else { return }
        refreshingCatalog = true
        Task { [weak self] in
            let apps = await Task.detached(priority: .utility) { Self.readInstalledApps() }.value
            self?.installedApps = apps
            self?.refreshingCatalog = false
        }
    }

    private nonisolated static func readInstalledApps() -> [InstalledAppEntry] {
        var apps = AppCatalog.scanInstalledApps()
        let snipID = "com.hackedple.win11shell.snippingtool"
        if !apps.contains(where: { $0.bundleID == snipID }) {
            apps.append(InstalledAppEntry(
                bundleID: snipID,
                name: "Snipping Tool",
                url: Bundle.main.bundleURL
            ))
            apps = AppCatalog.filterApps(apps, query: "", hideFinder: true)
        }
        return apps
    }

    public func refreshRecentFiles() {
        // Start requests recents when opened. A folder access dialog or a slow
        // volume must never stall window controls or the mouse event tap.
        guard !refreshingRecentFiles else { return }
        refreshingRecentFiles = true
        Task { [weak self] in
            let items = await Task.detached(priority: .utility) { Self.readRecentFiles() }.value
            self?.recentFiles = items
            self?.refreshingRecentFiles = false
        }
    }

    private nonisolated static func readRecentFiles() -> [RecentFileItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let dirs = [
            home.appendingPathComponent("Desktop", isDirectory: true),
            home.appendingPathComponent("Downloads", isDirectory: true),
            home.appendingPathComponent("Documents", isDirectory: true)
        ]

        var collected: [RecentFileItem] = []
        for dir in dirs {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for url in urls.prefix(20) {
                let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                if vals?.isRegularFile == true {
                    collected.append(RecentFileItem(
                        name: url.lastPathComponent,
                        folderName: dir.lastPathComponent,
                        url: url,
                        modifiedAt: vals?.contentModificationDate ?? .distantPast
                    ))
                }
            }
        }
        return Array(collected.sorted { $0.modifiedAt > $1.modifiedAt }.prefix(8))
    }

    public func refreshTaskbarItems() {
        guard !isUserInteractingWithWindow else { return }
        let front = NSWorkspace.shared.frontmostApplication
        frontmostBundleID = front?.bundleIdentifier
        frontmostPID = front?.processIdentifier

        let running = NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy == .regular
                && app.bundleIdentifier != "com.apple.finder"
                && app.bundleIdentifier != "com.hackedple.win11shell"
        }

        var runningByBundle: [String: NSRunningApplication] = [:]
        for app in running {
            if let bid = app.bundleIdentifier, runningByBundle[bid] == nil {
                runningByBundle[bid] = app
            }
        }

        var windowCountsByPID: [pid_t: Int] = [:]
        for snap in AccessibilityBridge.onScreenNormalWindows() {
            windowCountsByPID[snap.pid, default: 0] += 1
        }

        var items: [TaskbarAppItem] = []
        var seen: Set<String> = []

        // 1. Pinned apps first in order
        for bid in config.pinnedBundleIDs {
            guard bid != "com.apple.finder", bid != "com.hackedple.win11shell" else { continue }
            guard seen.insert(bid).inserted else { continue }

            let app = runningByBundle[bid]
            let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
            let name = app?.localizedName
                ?? installedApps.first(where: { $0.bundleID == bid })?.name
                ?? url?.deletingPathExtension().lastPathComponent
                ?? bid
            let winCount = app.map { windowCountsByPID[$0.processIdentifier] ?? 0 } ?? 0

            // Skip pinned apps that aren't installed or running (except FileExplorer)
            if app == nil && url == nil && bid != config.fileExplorerBundleID {
                continue
            }

            items.append(TaskbarAppItem(
                bundleID: bid,
                name: name,
                icon: AppIconCache.icon(forBundleID: bid, url: url, size: 28),
                isPinned: true,
                isRunning: app != nil,
                isActive: bid == frontmostBundleID,
                pid: app?.processIdentifier,
                windowCount: winCount,
                appURL: url
            ))
        }

        // 2. Remaining running apps
        for app in running {
            guard let bid = app.bundleIdentifier, seen.insert(bid).inserted else { continue }
            let winCount = windowCountsByPID[app.processIdentifier] ?? 0
            items.append(TaskbarAppItem(
                bundleID: bid,
                name: app.localizedName ?? bid,
                icon: AppIconCache.icon(forBundleID: bid, url: app.bundleURL, size: 28),
                isPinned: false,
                isRunning: true,
                isActive: bid == frontmostBundleID,
                pid: app.processIdentifier,
                windowCount: winCount,
                appURL: app.bundleURL
            ))
        }

        taskbarItems = items
    }

    public func togglePin(bundleID: String) {
        if let idx = config.pinnedBundleIDs.firstIndex(of: bundleID) {
            config.pinnedBundleIDs.remove(at: idx)
        } else {
            config.pinnedBundleIDs.append(bundleID)
        }
    }

    public func isPinned(_ bundleID: String) -> Bool {
        config.pinnedBundleIDs.contains(bundleID)
    }

    public func launchOrActivate(bundleID: String, forceNewWindow: Bool = false) {
        if bundleID == "com.hackedple.win11shell.snippingtool" {
            onLaunchSnippingTool?()
            return
        }
        if bundleID == "com.apple.finder" {
            launchOrActivate(bundleID: config.fileExplorerBundleID, forceNewWindow: forceNewWindow)
            return
        }

        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) {
            if forceNewWindow {
                running.activate(options: [.activateAllWindows])
                sendCmdN()
                return
            }

            let pid = running.processIdentifier
            let allWindows = AccessibilityBridge.standardWindows(for: pid)
            let visibleWindows = allWindows.filter { !$0.isMinimized }
            let minimizedWindows = allWindows.filter { $0.isMinimized }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.25)

            if running.isHidden {
                running.unhide()
                AXUIElementSetAttributeValue(appEl, kAXHiddenAttribute as CFString, kCFBooleanFalse)
                AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                running.activate(options: [.activateAllWindows])
                if visibleWindows.isEmpty, let firstMin = minimizedWindows.first {
                    AccessibilityBridge.setMinimized(firstMin.element, minimized: false)
                    AccessibilityBridge.focusWindow(firstMin)
                    scheduleUnminimizeRetry(for: firstMin)
                } else if let firstVis = visibleWindows.first {
                    AccessibilityBridge.focusWindow(firstVis)
                }
                onWindowsMutated?()
            } else if visibleWindows.isEmpty && !minimizedWindows.isEmpty {
                let firstMin = minimizedWindows[0]
                AccessibilityBridge.setMinimized(firstMin.element, minimized: false)
                AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                running.activate(options: [.activateAllWindows])
                AccessibilityBridge.focusWindow(firstMin)
                onWindowsMutated?()
                scheduleUnminimizeRetry(for: firstMin)
            } else if visibleWindows.isEmpty && minimizedWindows.isEmpty {
                AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                running.activate(options: [.activateAllWindows])
                if let url = running.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    let openCfg = NSWorkspace.OpenConfiguration()
                    openCfg.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: openCfg)
                }
                onWindowsMutated?()
            } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                // Focus can change between the periodic taskbar refresh and
                // this click. A missing AX focus must not hide every window.
                if let fw = AccessibilityBridge.focusedWindow(for: pid, fallbackToFirstVisible: false),
                   !fw.isMinimized, !fw.isFullScreen {
                    AccessibilityBridge.setMinimized(fw.element, minimized: true)
                }
                onWindowsMutated?()
            } else {
                AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                running.activate(options: [.activateAllWindows])
                AccessibilityBridge.focusWindow(visibleWindows[0])
                onWindowsMutated?()
            }
            return
        }

        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let openCfg = NSWorkspace.OpenConfiguration()
            openCfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: openCfg)
        }
    }

    public func launchApp(entry: InstalledAppEntry) {
        if entry.bundleID == "com.hackedple.win11shell.snippingtool" {
            onLaunchSnippingTool?()
            return
        }
        let openCfg = NSWorkspace.OpenConfiguration()
        openCfg.activates = true
        NSWorkspace.shared.openApplication(at: entry.url, configuration: openCfg)
    }

    private func scheduleUnminimizeRetry(for win: AXWindowInfo) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            AXUIElementSetMessagingTimeout(win.element, 0.25)
            var minRef: CFTypeRef?
            let isStillMinimized: Bool
            if AXUIElementCopyAttributeValue(win.element, kAXMinimizedAttribute as CFString, &minRef) == .success,
               let minimizedBool = minRef as? Bool {
                isStillMinimized = minimizedBool
            } else {
                isStillMinimized = false
            }
            if isStillMinimized {
                AccessibilityBridge.setMinimized(win.element, minimized: false)
                AccessibilityBridge.focusWindow(win)
            }
            self.onWindowsMutated?()
        }
    }

    private func sendCmdN() {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: 45, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: 45, keyDown: false) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }
}
