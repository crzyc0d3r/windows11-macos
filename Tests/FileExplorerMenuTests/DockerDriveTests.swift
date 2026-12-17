import AppKit
@testable import FileExplorerCore
@testable import FileExplorerViews
import SwiftUI
import Testing

extension ExplorerGestureTests {
    @Test("Docker text editing preserves code punctuation and Enter inserts a newline")
    func dockerTextEditor() throws {
        _ = NSApplication.shared
        var text = "flag = \"--literal\""
        let host = NSHostingView(rootView: DockerTextEditor(text: Binding(get: { text }, set: { text = $0 })))
        let window = TestPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: 420, height: 220),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.alphaValue = 0
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        window.display()
        func findEditor(in view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView { return editor }
            for child in view.subviews {
                if let editor = findEditor(in: child) { return editor }
            }
            return nil
        }
        let editor = try #require(findEditor(in: host))
        #expect(!editor.isAutomaticQuoteSubstitutionEnabled)
        #expect(!editor.isAutomaticDashSubstitutionEnabled)
        #expect(!editor.isRichText)
        editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        editor.insertNewline(nil)
        editor.insertText("  --test", replacementRange: editor.selectedRange())
        #expect(text == "flag = \"--literal\"\n  --test")
    }

    @Test("Docker item actions target the visible entry, never its parent, a special file or another drive")
    func dockerActions() throws {
        let drive = DockerContainer(id: String(repeating: "a", count: 64), name: "demo")
        let folder = DockerLocation.directory(drive, ["srv"])
        let item = DockerEntry(kind: .folder, name: "work")
        let file = DockerEntry(kind: .file, name: "config")
        let link = DockerEntry(kind: .folderLink, name: "current")
        let special = DockerEntry(kind: .special, name: "pipe")
        let entries = [item, file, link, special]
        func request(_ action: DockerAction, _ entry: DockerEntry?) -> DockerFileRequest? {
            DockerFileRequest(action, folder: folder, selected: entry, entries: entries)
        }
        #expect(request(.createFile, item)?.target == folder)
        #expect(request(.createFolder, nil)?.target == folder)
        #expect(request(.importItems, file)?.target == folder)
        #expect(request(.export, item)?.target == folder.appending(item.name))
        #expect(request(.export, link) == nil)
        #expect(request(.edit, file)?.target == folder.appending(file.name))
        #expect(request(.edit, item) == nil)
        #expect(request(.rename, link)?.target == folder.appending(link.name))
        #expect(request(.delete, special) == nil)
        #expect(request(.delete, nil) == nil)
        #expect(request(.delete, DockerEntry(kind: .file, name: "missing")) == nil)
        #expect(request(.delete, item)?.target == folder.appending(item.name))
        let other = DockerContainer(id: String(repeating: "b", count: 64), name: "other")
        for action in [DockerAction.move, .copy] {
            let transfer = try #require(request(action, item))
            #expect(transfer.allowsDestination(folder.appending("backup")))
            #expect(!transfer.allowsDestination(folder))
            #expect(!transfer.allowsDestination(transfer.target))
            #expect(!transfer.allowsDestination(transfer.target.appending("nested")))
            #expect(!transfer.allowsDestination(.directory(other, [])))
        }
    }

    @Test("Docker rows select on a single click, clear on blank space and open folders on double-click")
    func dockerSelection() async throws {
        _ = NSApplication.shared
        let drive = DockerContainer(id: String(repeating: "d", count: 64), name: "demo")
        let location = DockerLocation.directory(drive, [])
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.docker = DockerBrowser(client: DockerClient { args in
            if args.first == "ps" { return Data("\(drive.id)\t\(drive.name)\n".utf8) }
            #expect(args.contains(DockerClient.listingScript))
            return Data("dwork\0fconfig\0".utf8)
        })
        store.navigate(to: .docker(location))
        await store.docker.refresh(location, showHidden: true)
        let host = NSHostingView(rootView: DockerDriveView(store: store, location: location))
        host.sizingOptions = []
        let window = TestPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 380),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func click(_ y: CGFloat, count: Int = 1) async throws {
            host.layoutSubtreeIfNeeded()
            window.display()
            let point = host.convert(CGPoint(x: 76, y: y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count, pressure: 1
                ))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(40))
        }

        try await click(63)
        #expect(store.docker.selectedEntry?.name == "work")
        #expect(store.activeTab.location == .docker(location))
        #expect(store.selectedItems.isEmpty)
        try await click(92)
        #expect(store.docker.selectedEntry?.name == "config")
        // A snapshot consumes the paste request without opening a transfer
        // panel or contacting a real container.
        store.pendingDockerPaste = [URL(fileURLWithPath: "/tmp/sample")]
        try await click(185)
        #expect(store.pendingDockerPaste.isEmpty)
        #expect(store.docker.selectedEntry == nil)
        try await click(63)
        try await click(63, count: 2)
        #expect(store.activeTab.location == .docker(location.appending("work")))
    }
}
