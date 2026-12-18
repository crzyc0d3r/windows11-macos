import AppKit
import Combine
import FileExplorerChrome
import FileExplorerCore
import FileExplorerDesign
import Observation
import SwiftUI

// MARK: - Window Session Coordinator

@MainActor
@Observable
final class ExplorerWindowCoordinator {
    static let shared = ExplorerWindowCoordinator()

    var windows: [WindowSession] = []
    var activeWindowID: UUID?

    struct WindowSession: Identifiable {
        let id: UUID
        let workspace: ExplorerWorkspace
        @MainActor var store: ExplorerStore { workspace.focused }
    }

    var activeStore: ExplorerStore? {
        if let activeWindowID,
           let match = windows.first(where: { $0.id == activeWindowID && !$0.workspace.isEmpty }) {
            return match.store
        }
        return windows.first { !$0.workspace.isEmpty }?.store
    }

    func activate(_ workspace: ExplorerWorkspace) {
        guard !workspace.isEmpty else { return }
        if let existing = windows.first(where: { $0.workspace === workspace }) {
            activeWindowID = existing.id
            return
        }
        let session = WindowSession(id: UUID(), workspace: workspace)
        windows.append(session)
        activeWindowID = session.id
    }

    @discardableResult
    func createWindow(initialLocation: ExplorerLocation? = nil, detachedTab: ExplorerTab? = nil) -> WindowSession {
        let tab = detachedTab ?? ExplorerTab(location: initialLocation ?? .home)
        let store = ExplorerStore(newWindowTab: tab)
        let session = WindowSession(id: UUID(), workspace: ExplorerWorkspace(store: store))
        windows.append(session)
        activeWindowID = session.id
        return session
    }

    func openFolderURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let store = activeStore {
            for (index, url) in urls.enumerated() {
                if index == 0 {
                    store.navigate(to: .folder(url))
                } else {
                    store.newTab(at: .folder(url), activate: true)
                }
            }
        } else {
            _ = createWindow(initialLocation: .folder(urls[0]))
        }
    }

    func closeSession(for workspace: ExplorerWorkspace) {
        guard let index = windows.firstIndex(where: { $0.workspace === workspace }) else { return }
        let session = windows.remove(at: index)
        if activeWindowID == session.id {
            activeWindowID = windows.first { !$0.workspace.isEmpty }?.id
        }
    }
}

final class ExplorerAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        ShellPresence.quitsWithLastWindow
            && !ExplorerWindowCoordinator.shared.windows.contains { $0.workspace.hasPendingOperations }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let folderURLs = urls.map { url in
            url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        }
        Task { @MainActor in
            ExplorerWindowCoordinator.shared.openFolderURLs(folderURLs)
        }
    }
}

// MARK: - App Entry Point

@main
struct FileExplorerApp: App {
    @NSApplicationDelegateAdaptor(ExplorerAppDelegate.self) private var appDelegate
    @State private var primaryWorkspace: ExplorerWorkspace
    @State private var coordinator = ExplorerWindowCoordinator.shared
    @Environment(\.openWindow) private var openWindow

    init() {
        Self.handleCLIIfRequested()
        // A shell update can reopen the tabs without changing the user's startup preference.
        _primaryWorkspace = State(initialValue: ExplorerWorkspace(store: ExplorerStore(
            restoreSessionOnce: CommandLine.arguments.contains("--restore-session")
        )))
    }

    var body: some Scene {
        WindowGroup(id: "main-explorer") {
            explorerWindow(primaryWorkspace)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            ExplorerMenuCommands(coordinator: coordinator, primaryStore: primaryWorkspace.focused)
        }

        WindowGroup(id: "detached-explorer", for: UUID.self) { $sessionID in
            if let sessionID,
               let session = coordinator.windows.first(where: { $0.id == sessionID }) {
                explorerWindow(session.workspace)
            } else {
                Text("Window closed")
                    .frame(width: 320, height: 180)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
    }

    private func explorerWindow(_ workspace: ExplorerWorkspace) -> some View {
        MainExplorerWindowView(workspace: workspace) { tab in
            detachTabToNewWindow(tab, from: workspace)
        }
        .onAppear { coordinator.activate(workspace) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow,
                  window === ExplorerDockHost.window(for: workspace) else { return }
            coordinator.activate(workspace)
        }
        .onDisappear {
            // The app delegate checks the primary session for running file
            // operations before allowing the last window to terminate the app.
            if workspace === primaryWorkspace && workspace.hasPendingOperations { return }
            coordinator.closeSession(for: workspace)
            // The primary scene can reopen after donating its entire tree.
            // Reusing its old focus would display another window's panes.
            if workspace === primaryWorkspace && workspace.isEmpty {
                primaryWorkspace = ExplorerWorkspace(store: ExplorerStore(newWindowTab: ExplorerTab(location: .home)))
            }
        }
    }

    private func detachTabToNewWindow(_ tab: ExplorerTab, from workspace: ExplorerWorkspace) {
        guard workspace.containsTab(tab.id), !workspace.hasPendingOperations,
              workspace.closeTab(tab.id) else { return }
        let session = coordinator.createWindow(detachedTab: tab)
        openWindow(id: "detached-explorer", value: session.id)
    }
}

// MARK: - macOS Menu Bar Commands

struct ExplorerMenuCommands: Commands {
    let coordinator: ExplorerWindowCoordinator
    let primaryStore: ExplorerStore
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(ExplorerStore.self) private var focusedStore

    private var activeStore: ExplorerStore {
        focusedStore ?? coordinator.activeStore ?? primaryStore
    }

    private var remoteLocation: Bool {
        activeStore.activeTab.location.dockerLocation != nil || activeStore.activeTab.location == .tailscale
    }

    private var textEditor: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    func selectAll(in window: NSWindow?) {
        if let editor = window?.firstResponder as? NSTextView {
            editor.selectAll(nil)
        } else if !remoteLocation {
            activeStore.selectAll()
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") {
                activeStore.newTab(at: .home, activate: true)
            }
            .keyboardShortcut("t", modifiers: .command)

            Button("New Window") {
                let session = coordinator.createWindow(initialLocation: .home)
                openWindow(id: "detached-explorer", value: session.id)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Folder") {
                if activeStore.activeTab.location.dockerLocation != nil {
                    activeStore.requestDocker(.createFolder)
                } else {
                    activeStore.newFolder()
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(activeStore.activeTab.location.urlIfFolder == nil && !activeStore.canRequestDocker(.createFolder))

            if activeStore.tabs.count > 1 || activeStore.workspace?.isSplit == true {
                Divider()
                Button("Close Tab") {
                    if let workspace = activeStore.workspace {
                        workspace.closeTab(activeStore.activeTabID)
                    } else {
                        activeStore.closeTab(id: activeStore.activeTabID)
                    }
                }
                .keyboardShortcut("w", modifiers: .command)
            }

            Divider()

            Button("Properties") {
                if let url = activeStore.propertiesURL {
                    activeStore.showProperties(for: url)
                } else if (!activeStore.selectedThisPCItems.isEmpty || remoteLocation) && activeStore.settings.rightPaneMode != .details {
                    activeStore.setRightPaneMode(.details)
                }
            }
            .keyboardShortcut("i", modifiers: .command)

            Button("Reveal in Finder") {
                if let url = activeStore.primarySelectedItem?.url ?? activeStore.activeTab.location.urlIfFolder {
                    activeStore.revealInFinder(url)
                }
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button("Folder Options & Appearance...") {
                activeStore.openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .undoRedo) {
            Button(remoteLocation ? "Undo" : (activeStore.undoDescription.map { "Undo \($0)" } ?? "Undo")) {
                if remoteLocation { textEditor?.undoManager?.undo() } else { activeStore.undo() }
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!remoteLocation && !activeStore.canUndo)

            Button(remoteLocation ? "Redo" : (activeStore.redoDescription.map { "Redo \($0)" } ?? "Redo")) {
                if remoteLocation { textEditor?.undoManager?.redo() } else { activeStore.redo() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!remoteLocation && !activeStore.canRedo)
        }

        CommandGroup(replacing: .pasteboard) {
            Button("Cut") {
                if remoteLocation, let textEditor { textEditor.cut(nil) } else { activeStore.cutSelectedItems() }
            }
            .keyboardShortcut("x", modifiers: .command)
            .disabled(!remoteLocation && !activeStore.canModifySelection)

            Button("Copy") {
                if remoteLocation, let textEditor {
                    textEditor.copy(nil)
                } else if let peer = activeStore.selectedPeer {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(peer.ip, forType: .string)
                } else {
                    activeStore.copySelectedItems()
                }
            }
            .keyboardShortcut("c", modifiers: .command)
            .disabled(!remoteLocation && activeStore.selectedItems.isEmpty)

            Button("Paste") {
                if remoteLocation, let textEditor { textEditor.paste(nil) } else { activeStore.pasteIntoCurrentFolder() }
            }
            .keyboardShortcut("v", modifiers: .command)
            .disabled(!remoteLocation && (activeStore.clipboardPayload == nil || activeStore.activeTab.location.urlIfFolder == nil))

            Button("Duplicate") {
                activeStore.duplicateSelectedItems()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(!activeStore.canModifySelection)

            Button("Select All") {
                selectAll(in: NSApp.keyWindow)
            }
            .keyboardShortcut("a", modifiers: .command)

            Divider()

            Button(activeStore.activeTab.location.dockerLocation == nil ? "Move to Trash" : "Delete permanently…") {
                if activeStore.activeTab.location.dockerLocation != nil {
                    if textEditor == nil { activeStore.requestDocker(.delete) }
                } else {
                    activeStore.deleteSelectedItems()
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(!activeStore.canModifySelection && !activeStore.canRequestDocker(.delete))
        }

        // Add Explorer actions to the system View menu alongside its standard commands.
        CommandGroup(before: .toolbar) {
            ForEach(ViewMode.allCases, id: \.self) { mode in
                Button(mode.displayTitle) {
                    activeStore.setViewMode(mode)
                }
                .disabled(!activeStore.activeTab.location.supportsFolderLayout)
            }

            Divider()

            Button("Toggle Navigation Pane") {
                activeStore.toggleNavigationPane()
            }

            Button("Toggle Details Pane") {
                activeStore.setRightPaneMode(.details)
            }
            .keyboardShortcut("p", modifiers: [.option, .shift])

            Button("Toggle Preview Pane") {
                activeStore.setRightPaneMode(.preview)
            }
            .keyboardShortcut("p", modifiers: .option)

            Divider()

            Button("Compact View") {
                activeStore.toggleCompactView()
            }

            Button("Item Check Boxes") {
                activeStore.toggleCheckboxes()
            }

            Button("File Name Extensions") {
                activeStore.toggleFileExtensions()
            }

            Button("Show Hidden Files") {
                activeStore.toggleHiddenFiles()
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])

            Button("Refresh") {
                activeStore.refresh()
            }
            .keyboardShortcut("r", modifiers: .command)
        }

        CommandMenu("Go") {
            Button("Back") {
                activeStore.goBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!activeStore.activeTab.canGoBack)

            Button("Forward") {
                activeStore.goForward()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!activeStore.activeTab.canGoForward)

            Button("Enclosing Folder") {
                activeStore.goUp()
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(!activeStore.activeTab.canGoUp)

            Button("Edit Location") {
                activeStore.beginEditingPath()
            }
            .keyboardShortcut("l", modifiers: .command)

            Divider()

            Button("Home") {
                activeStore.navigate(to: .home)
            }

            Button(ExplorerLocation.thisPC.displayTitle) {
                activeStore.navigate(to: .thisPC)
            }

            Button("Docker") { activeStore.navigate(to: .docker(.root)) }
            Button("Tailscale") { activeStore.navigate(to: .tailscale) }

            Button("Gallery") {
                activeStore.navigate(to: .gallery)
            }

            Button("Trash") {
                activeStore.navigate(to: .recycleBin)
            }
        }
    }
}

// MARK: - CLI Modes

extension FileExplorerApp {
    private static func handleCLIIfRequested() {
        let args = Array(CommandLine.arguments.dropFirst())

        if let idx = args.firstIndex(of: "--snapshot-dir") {
            let path = args.indices.contains(idx + 1) ? args[idx + 1] : "./snapshots"
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            do {
                try MainActor.assumeIsolated {
                    try SnapshotRunner.run(outputDirectory: url)
                }
                print("Snapshots generated in \(url.path)")
                exit(0)
            } catch {
                fputs("Snapshot error: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }

        if let idx = args.firstIndex(of: "--generate-icon") {
            guard args.indices.contains(idx + 1) else {
                fputs("Usage: --generate-icon <png-path>\n", stderr)
                exit(1)
            }
            let url = URL(fileURLWithPath: (args[idx + 1] as NSString).expandingTildeInPath)
            do {
                try AppIconRenderer.renderAppIconPNG(to: url, size: 1024)
                print("Generated app icon at \(url.path)")
                exit(0)
            } catch {
                fputs("Icon generation error: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }

        if args.contains("--smoke-test") {
            do {
                try MainActor.assumeIsolated {
                    try runSmokeTest()
                }
                print("Smoke test passed.")
                exit(0)
            } catch {
                fputs("Smoke test failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
    }

    @MainActor
    private static func runSmokeTest() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileExplorerSmoke-\(UUID().uuidString)", isDirectory: true)
        let workspace = tempDir.appendingPathComponent("Workspace", isDirectory: true)
        let persistence = tempDir.appendingPathComponent("Persistence", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: persistence, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ExplorerStore(persistenceDirectory: persistence, settings: .default)
        store.navigate(to: .folder(workspace))
        store.newFolder(named: "SmokeFolder")
        let iconURL = tempDir.appendingPathComponent("icon.png")
        try AppIconRenderer.renderAppIconPNG(to: iconURL, size: 256)
        guard FileManager.default.fileExists(atPath: iconURL.path) else {
            throw NSError(domain: "SmokeTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Icon PNG missing"])
        }
    }
}
