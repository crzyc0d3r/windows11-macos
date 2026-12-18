import AppKit
@testable import FileExplorerApp
@testable import FileExplorerChrome
import FileExplorerCore
@testable import FileExplorerViews
import SwiftUI
import Testing

// Exercise AppKit dispatch, including selector resolution and the weak target
// on NSMenuItem. Calling the store directly cannot catch a broken popup.
@MainActor
private func choose(_ title: String, in menu: NSMenu) throws {
    let index = try #require(menu.items.firstIndex { $0.title == title })
    try #require(menu.items[index].isEnabled)
    menu.performActionForItem(at: index)
}

extension ExplorerTitleGestureTests {
    @Test("Docker New and More dispatch container commands without exposing local file operations")
    func dockerCommands() throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.showDockerPreview()
        let bar = CommandBarView(store: store)
        for (title, action) in [("Folder…", DockerAction.createFolder), ("File…", .createFile)] {
            try choose(title, in: bar.buildNewNSMenu())
            #expect(store.docker.requestedAction == action)
            store.docker.requestedAction = nil
        }
        for (title, action) in [
            ("Edit text…", DockerAction.edit), ("Rename…", .rename), ("Copy to…", .copy),
            ("Move to…", .move), ("Delete…", .delete), ("Import from Mac…", .importItems),
            ("Copy to Mac…", .export)
        ] {
            try choose(title, in: bar.buildMoreNSMenu())
            #expect(store.docker.requestedAction == action)
            #expect(store.selectedItems.isEmpty)
            store.docker.requestedAction = nil
        }
        store.docker.selectedEntry = store.docker.entries.first { $0.kind == .folder }
        #expect(!store.canRequestDocker(.edit))
        #expect(store.canRequestDocker(.export))
        store.docker.selectedEntry = nil
        #expect(!store.canRequestDocker(.delete))
        #expect(store.canRequestDocker(.importItems))
        store.navigate(to: .docker(.root))
        #expect(!store.canRequestDocker(.createFolder))
        store.navigate(to: .tailscale)
        let more = bar.buildMoreNSMenu()
        #expect(more.item(withTitle: "Compress to") == nil)
        #expect(more.item(withTitle: "Delete…") == nil)
        #expect(more.item(withTitle: "Options") != nil)
    }

    private final class CanvasPanel: NSPanel {
        override var isKeyWindow: Bool { true }
    }

    @Test("Select All targets the focused field and returns to files when editing ends")
    func selectAllInTextField() throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.navigate(to: .folder(URL(fileURLWithPath: "/")))
        let first = try #require(store.currentItems.first?.url)
        store.selectItem(url: first)
        let commands = ExplorerMenuCommands(coordinator: ExplorerWindowCoordinator(), primaryStore: store)
        let window = CanvasPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 60),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        let field = NSTextField(string: "Design notes")
        window.contentView = field
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        commands.selectAll(in: window)
        #expect(editor.selectedRange() == NSRange(location: 0, length: field.stringValue.utf16.count))
        #expect(store.activeTab.selectedURLs == [first])

        try #require(window.makeFirstResponder(nil))
        commands.selectAll(in: window)
        #expect(store.activeTab.selectedURLs == Set(store.currentItems.map(\.url)))
    }

    @Test("The View menu changes the rendered file layout and retains selection")
    func viewCommands() async throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.navigate(to: .folder(URL(fileURLWithPath: "/")))
        let first = store.currentItems[0].url
        let second = store.currentItems[1].url
        store.selectItem(url: first)
        let bar = CommandBarView(store: store)
        var frames: [URL: CGRect] = [:]
        let host = NSHostingView(rootView: ContentAreaView(store: store)
            .onPreferenceChange(ItemFramePreferenceKey.self) { frames = $0 })
        host.sizingOptions = []
        let window = CanvasPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: 920, height: 580),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func render() async throws {
            host.layoutSubtreeIfNeeded()
            window.display()
            try await Task.sleep(for: .milliseconds(60))
        }

        var sizes: [ViewMode: CGFloat] = [:]
        let order: [ViewMode] = [.details, .largeIcons, .tiles, .smallIcons, .mediumIcons, .extraLargeIcons, .content, .details, .list]
        for mode in order {
            try choose(mode.displayTitle, in: bar.buildViewNSMenu())
            #expect(store.activeTab.viewMode == mode)
            #expect(store.activeTab.selectedURLs == [first])
            #expect(bar.buildViewNSMenu().item(withTitle: mode.displayTitle)?.state == .on)
            try await render()
            let a = try #require(frames[first])
            let b = try #require(frames[second])
            switch mode {
            case .content, .details:
                #expect(a.width > 850)
                #expect(a.minY < b.minY)
                if mode == .details { #expect(a.minY >= 32 && a.height == 32) }
                else { #expect(a.minY < 32 && a.height >= 48) }
            case .list:
                #expect(a.width < 300 && a.minX == b.minX)
                #expect(a.maxY == b.minY)
            case .tiles:
                #expect(a.width >= 240 && a.height >= 48 && a.height < 90)
                #expect(a.minX < b.minX && a.minY == b.minY, "\(mode) frames \(a), \(b)")
            case .smallIcons, .mediumIcons, .largeIcons, .extraLargeIcons:
                #expect(a.minX < b.minX && a.minY == b.minY, "\(mode) frames \(a), \(b)")
                sizes[mode] = a.height
            }
        }
        let heights = try [ViewMode.smallIcons, .mediumIcons, .largeIcons, .extraLargeIcons].map { try #require(sizes[$0]) }
        #expect(heights[0] <= 28)
        #expect(heights[0] < heights[1] && heights[1] < heights[2] && heights[2] < heights[3])

        // With a shorter viewport, List must continue in a second column.
        window.setContentSize(NSSize(width: 920, height: 160))
        try await render()
        let lastURL = try #require(store.currentItems.last?.url)
        let last = try #require(frames[lastURL])
        #expect(last.minX > (frames[first]?.minX ?? 0))
        #expect(last.maxY <= 160)

        // Return to Macintosh HD in Details. The existing canvas marquee
        // should still work after switching to every other layout.
        window.setContentSize(NSSize(width: 920, height: 580))
        try choose("Details", in: bar.buildViewNSMenu())
        try await render()
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) async throws {
            let point = host.convert(CGPoint(x: x, y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            window.sendEvent(event)
            try await render()
        }
        let top = try #require(frames[first])
        let bottom = try #require(frames[lastURL])
        try await send(.leftMouseDown, 10, bottom.maxY + 30)
        try await send(.leftMouseDragged, 240, top.midY)
        #expect(store.activeTab.selectedURLs == Set(store.currentItems.map(\.url)))
        try await send(.leftMouseDragged, 110, bottom.midY)
        #expect(store.activeTab.selectedURLs == [lastURL])
        try await send(.leftMouseUp, 110, bottom.midY)
        #expect(store.activeTab.selectedURLs == [lastURL])
    }

    @Test("Details and Preview are mutually exclusive and Show reflects each switch")
    func paneAndShowCommands() throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        let bar = CommandBarView(store: store)
        try choose("Details pane", in: bar.buildViewNSMenu())
        #expect(store.settings.rightPaneMode == .details)
        try choose("Preview pane", in: bar.buildViewNSMenu())
        #expect(store.settings.rightPaneMode == .preview)
        #expect(bar.buildViewNSMenu().item(withTitle: "Details pane")?.state == .off)
        try choose("Preview pane", in: bar.buildViewNSMenu())
        #expect(store.settings.rightPaneMode == .none)
        let switches: [(String, KeyPath<ExplorerSettings, Bool>)] = [
            ("Navigation pane", \.showNavigationPane), ("Compact view", \.compactView),
            ("Item check boxes", \.showCheckboxes), ("File name extensions", \.showFileExtensions),
            ("Hidden items", \.showHiddenFiles)
        ]
        for (title, key) in switches {
            let old = store.settings[keyPath: key]
            let menu = try #require(bar.buildViewNSMenu().item(withTitle: "Show")?.submenu)
            try choose(title, in: menu)
            #expect(store.settings[keyPath: key] == !old)
            let updated = bar.buildViewNSMenu().item(withTitle: "Show")?.submenu
            #expect(updated?.item(withTitle: title)?.state == (old ? .off : .on))
        }
        let file = FileItem(url: URL(fileURLWithPath: "/tmp/file.PDF"), displayName: "file", kind: .pdf, isDirectory: false)
        #expect(ExplorerViewFormatting.displayName(for: file, showExtensions: true) == "file.PDF")
        #expect(ExplorerViewFormatting.displayName(for: file, showExtensions: false) == "file")
    }

    @Test("A live folder retains its layout when Show reloads the listing and tabs change")
    func liveFolderCommands() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data().write(to: folder.appendingPathComponent("Document.txt"))
        try Data().write(to: folder.appendingPathComponent(".hidden.txt"))
        let store = ExplorerStore(persistenceDirectory: root, pasteboard: .withUniqueName())
        let bar = CommandBarView(store: store)
        store.navigate(to: .folder(folder))
        await store.refreshAsync()
        let tab = store.activeTabID
        #expect(store.currentItems.map(\.name) == ["Document.txt"])
        try choose("Large icons", in: bar.buildViewNSMenu())
        let show = try #require(bar.buildViewNSMenu().item(withTitle: "Show")?.submenu)
        try choose("Hidden items", in: show)
        for _ in 0..<100 where store.currentItems.count != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(Set(store.currentItems.map(\.name)) == ["Document.txt", ".hidden.txt"])
        #expect(store.activeTab.viewMode == .largeIcons)
        store.newTab(at: .folder(folder))
        try choose("Tiles", in: bar.buildViewNSMenu())
        await store.refreshAsync()
        #expect(store.activeTab.viewMode == .tiles)
        store.selectTab(id: tab)
        #expect(store.activeTab.viewMode == .largeIcons)
    }

    @Test("Home Filter, selection and the shared Options command work with no directory listing")
    func homeCommands() throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.currentItems = []
        let bar = CommandBarView(store: store)
        #expect(bar.buildViewNSMenu().item(withTitle: "Large icons") == nil)
        try choose("PDF", in: bar.buildFilterNSMenu())
        #expect(store.homeFilter == .pdf)
        #expect(bar.buildFilterNSMenu().item(withTitle: "PDF")?.state == .on)
        try choose("Select all", in: bar.buildMoreNSMenu())
        #expect(store.activeTab.selectedURLs == Set(store.pinnedFolders.map(\.url) + store.homeRecents.map(\.url)))
        try choose("Invert selection", in: bar.buildMoreNSMenu())
        #expect(store.selectedItems.isEmpty)
        try choose(HomeFileTypeFilter.all.displayTitle, in: bar.buildFilterNSMenu())
        #expect(store.homeFilter == .all)
        for location in [ExplorerLocation.home, .folder(URL(fileURLWithPath: "/"))] {
            store.navigate(to: location)
            try choose("Options", in: bar.buildMoreNSMenu())
            #expect(store.isSettingsOpen)
            store.closeSettings()
        }
    }

    @Test("More offers all archive choices for the selected files")
    func compressionCommands() throws {
        _ = NSApplication.shared
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.navigate(to: .folder(URL(fileURLWithPath: "/tmp")))
        let bar = CommandBarView(store: store)
        #expect(bar.buildMoreNSMenu().item(withTitle: "Compress to")?.isEnabled == false)
        let urls = store.currentItems.prefix(2).map(\.url)
        store.setSelection(Set(urls))
        let parent = try #require(bar.buildMoreNSMenu().item(withTitle: "Compress to"))
        #expect(parent.isEnabled)
        let formats = try #require(parent.submenu)
        for (title, ext) in [("ZIP file", "zip"), ("7z file", "7z"), ("TAR file", "tar")] {
            try choose(title, in: formats)
            #expect(store.currentItems.contains { $0.name == "Archive.\(ext)" && $0.kind == .archive })
        }
        try choose("Additional options…", in: formats)
        #expect(store.compressionRequest?.urls == urls)
    }
}
