import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

struct DockerDriveLabel: View {
    let drive: DockerContainer
    @Environment(\.fluentTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            FluentIconView(kind: .externalDrive, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(drive.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                    .lineLimit(1)
                Text("Docker · \(drive.id.prefix(12))")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.palette.textSecondary)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Container paths stay out of the local file, thumbnail and trash handlers.
struct DockerDriveView: View {
    let store: ExplorerStore
    let location: DockerLocation
    var onFocusCanvas: () -> Void = {}

    @Environment(\.fluentTheme) private var theme
    @State private var hovered: String?
    @State private var transferStatus: String?
    @State private var request: DockerFileRequest?
    @State private var dropTargeted = false
    @State private var pendingImports: [URL] = []
    private var browser: DockerBrowser { store.docker }
    private var canTransfer: Bool {
        !store.snapshotMode && store.canRequestDocker(.importItems) && browser.directory == location
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Label(location.container?.name ?? "Docker", systemImage: "shippingbox")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if location == .root {
                    Text("Running containers").foregroundStyle(theme.palette.textSecondary)
                }
                Spacer()
                if browser.isBusy { ProgressView().controlSize(.small) }
                if let transferStatus { Text(transferStatus).lineLimit(2) }
                Button("Refresh", systemImage: "arrow.clockwise") { store.refresh() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .help("Refresh")
                    .disabled(browser.isBusy)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 16)
            .frame(height: 40)
            Divider()
            if location == .root {
                driveGrid
            } else {
                directoryListing
            }
        }
        .foregroundStyle(theme.palette.textPrimary)
        .background(theme.palette.contentCanvas)
        .onChange(of: location) {
            transferStatus = nil
            pendingImports = []
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if store.dockerCutSource != nil { store.syncClipboardFromSystem() }
        }
        .onChange(of: store.pendingDockerPaste, initial: true) { _, urls in
            guard !urls.isEmpty else { return }
            store.pendingDockerPaste = []
            if canTransfer { pendingImports = urls.filter(\.isFileURL) }
        }
        .onChange(of: browser.requestedAction, initial: true) { _, action in
            guard let action else { return }
            browser.requestedAction = nil
            guard canTransfer, request == nil, let command = DockerFileRequest(
                action, folder: location, selected: browser.selectedEntry, entries: browser.entries
            ) else { return }
            transferStatus = nil
            if action == .importItems || action == .export {
                chooseMacItems(for: command)
            } else {
                request = command
            }
        }
        .sheet(item: $request) { command in
            DockerFileDialog(store: store, request: command)
        }
        .task { if !store.snapshotMode { await browser.monitor() } }
    }

    private var driveGrid: some View {
        ScrollView {
            if let message = browser.driveMessage {
                status(message)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 235), spacing: 12)], spacing: 12) {
                    ForEach(browser.drives) { drive in
                        Button { store.navigate(to: drive.root) } label: {
                            DockerDriveLabel(drive: drive)
                                .padding(12)
                                .background(rowFill(drive.id, normal: theme.palette.cardSurface))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovered = $0 ? drive.id : nil }
                        .contextMenu {
                            Button("Open in new tab") { store.newTab(at: drive.root) }
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private var directoryListing: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        if browser.directory != location {
                            status("Loading…")
                        } else if let message = browser.directoryMessage {
                            status(message)
                        } else {
                            ForEach(browser.entries) { entry in row(entry) }
                        }
                    }
                    .padding(8)
                    .frame(minHeight: viewport.size.height, alignment: .topLeading)
                    .background {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture {
                                browser.selectedEntry = nil
                                onFocusCanvas()
                            }
                            .contextMenu {
                                if canTransfer {
                                    Button("New folder…") { store.requestDocker(.createFolder) }
                                    Button("New file…") { store.requestDocker(.createFile) }
                                    Divider()
                                    Button("Paste") { store.pasteIntoCurrentFolder() }
                                    Button("Import from Mac…") { store.requestDocker(.importItems) }
                                    Divider()
                                }
                                Button("Refresh") { store.refresh() }
                            }
                    }
                }
            }
            .id(location)
            .onChange(of: browser.selectedEntry?.name) { _, name in
                if let name { proxy.scrollTo(name) }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                guard canTransfer, !providers.isEmpty else { return false }
                let destination = location
                ExplorerDropHelper.extractFileURLs(from: providers) { urls in
                    guard store.activeTab.location == .docker(destination) else { return }
                    pendingImports = urls.filter(\.isFileURL)
                }
                return true
            }
            .overlay {
                if dropTargeted && canTransfer {
                    RoundedRectangle(cornerRadius: theme.cornerRadiusMedium)
                        .stroke(theme.palette.accentBlue, lineWidth: 2)
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
            .confirmationDialog(
                "Import \(pendingImports.count) \(pendingImports.count == 1 ? "item" : "items") into \(location.address)?",
                isPresented: Binding(get: { !pendingImports.isEmpty }, set: { if !$0 { pendingImports = [] } }),
                titleVisibility: .visible,
                presenting: pendingImports
            ) { urls in
                Button("Import") { importItems(urls, into: location) }
            } message: { urls in
                let names = urls.prefix(3).map(\.lastPathComponent).joined(separator: ", ") + (urls.count > 3 ? "…" : "")
                Text("\(names)\n\nFiles on bind mounts and shared volumes are also visible outside the container.")
            }
        }
    }

    private func status(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(theme.palette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
    }

    private func row(_ entry: DockerEntry) -> some View {
        let selected = browser.selectedEntry == entry
        let child = location.appending(entry.name)
        let fileKind = entry.fileKind(at: child)
        return HStack(spacing: 10) {
            FluentIconView(kind: entry.isDirectory ? .folder : .fileKind(fileKind), size: 18,
                           isSymlink: entry.kind == .link || entry.kind == .folderLink)
            Text(entry.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(entry.kind == .file ? fileKind.displayName : entry.typeTitle)
                .foregroundStyle(theme.palette.textSecondary)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .frame(maxWidth: 102, alignment: .leading)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 10)
        .frame(height: theme.rowHeight + 4)
        .opacity(store.dockerCutSource == child ? 0.55 : 1)
        .background(rowFill(entry.name, selected: selected))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? entry.name : nil }
        .onTapGesture {
            onFocusCanvas()
            if NSEvent.modifierFlags.contains(.command), selected {
                browser.selectedEntry = nil
                return
            }
            browser.selectedEntry = entry
            if store.settings.singleClickToOpen && !NSEvent.modifierFlags.contains(.command) {
                Self.open(entry, store: store, location: location)
            }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard !store.settings.singleClickToOpen, !NSEvent.modifierFlags.contains(.command) else { return }
            Self.open(entry, store: store, location: location)
        })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { Self.open(entry, store: store, location: location) }
        .contextMenu {
            if entry.isDirectory {
                Button("Open") { store.navigate(to: .docker(child)) }
                Button("Open in new tab") { store.newTab(at: .docker(child)) }
            }
            if entry.kind == .file {
                command("Edit text…", .edit, entry)
            }
            if entry.kind != .special {
                Button("Cut") {
                    browser.selectedEntry = entry
                    store.cutSelectedItems()
                }.disabled(!canTransfer)
                Button("Copy") {
                    browser.selectedEntry = entry
                    store.copySelectedItems()
                }.disabled(!canTransfer)
                command("Rename…", .rename, entry)
                command("Copy to…", .copy, entry)
                command("Move to…", .move, entry)
                if entry.kind == .file || entry.kind == .folder {
                    command("Copy to Mac…", .export, entry)
                }
                Divider()
            }
            Button("Copy as path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(child.address, forType: .string)
            }
            if entry.kind != .special {
                Divider()
                command("Delete…", .delete, entry)
            }
        }
    }

    private func command(_ title: String, _ action: DockerAction, _ entry: DockerEntry) -> some View {
        Button(title, role: action == .delete ? .destructive : nil) {
            browser.selectedEntry = entry
            store.requestDocker(action)
        }
        .disabled(!canTransfer)
    }

    private func rowFill(_ id: String, normal: Color = .clear, selected: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: theme.cornerRadiusMedium)
            .fill(selected ? theme.palette.selectionFill : (hovered == id ? theme.palette.hoverFill : normal))
    }

    private static func open(_ entry: DockerEntry, store: ExplorerStore, location: DockerLocation) {
        if entry.isDirectory {
            store.navigate(to: .docker(location.appending(entry.name)))
        } else if entry.kind == .file {
            store.docker.selectedEntry = entry
            store.requestDocker(.edit)
        }
    }

    static func handleKeyPress(_ press: KeyPress, store: ExplorerStore, location: DockerLocation) -> KeyPress.Result {
        let browser = store.docker
        let command = press.modifiers.contains(.command)
        if (command && press.key == .upArrow) || (!command && press.key == .delete) {
            store.goUp()
            return .handled
        }
        if press.key == .escape {
            browser.selectedEntry = nil
            return .handled
        }
        let entries = browser.entries
        guard location.container != nil, browser.directory == location, !entries.isEmpty else { return .ignored }
        if press.key == .upArrow || press.key == .downArrow {
            let down = press.key == .downArrow
            let index = browser.selectedEntry.flatMap { entries.firstIndex(of: $0) } ?? (down ? -1 : entries.count)
            browser.selectedEntry = entries[min(max(index + (down ? 1 : -1), 0), entries.count - 1)]
            return .handled
        }
        guard let selected = browser.selectedEntry else { return .ignored }
        if press.key == .return {
            open(selected, store: store, location: location)
        } else if press.key == .deleteForward || (command && press.key == .delete) {
            store.requestDocker(.delete)
        } else if press.characters == String(UnicodeScalar(NSF2FunctionKey)!) {
            store.requestDocker(.rename)
        } else {
            return .ignored
        }
        return .handled
    }

    private func chooseMacItems(for command: DockerFileRequest) {
        let importing = command.action == .importItems
        let panel = NSOpenPanel()
        panel.message = importing
            ? "Import into \(command.folder.address). Files on bind mounts and shared volumes are also visible outside the container."
            : "Copy \(command.target.address) to this Mac"
        panel.prompt = importing ? "Import" : "Copy"
        panel.canChooseFiles = importing
        panel.canChooseDirectories = true
        panel.canCreateDirectories = !importing
        panel.allowsMultipleSelection = importing
        Task {
            guard await panel.begin() == .OK, let url = panel.urls.first,
                  store.activeTab.location == .docker(command.folder) else { return }
            if importing {
                importItems(panel.urls, into: command.folder)
            } else {
                do {
                    try await browser.exportItem(command.target, to: url)
                    transferStatus = "Copied \(command.target.title) to \(url.lastPathComponent)"
                } catch {
                    store.lastErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func importItems(_ urls: [URL], into folder: DockerLocation) {
        guard canTransfer, !urls.isEmpty else { return }
        Task {
            defer {
                if store.activeTab.location == .docker(folder) { store.refresh() }
            }
            for (index, url) in urls.enumerated() {
                transferStatus = "Importing \(index + 1) of \(urls.count)"
                do {
                    try await browser.importItem(url, to: folder)
                } catch {
                    store.lastErrorMessage = "Couldn’t import \(url.lastPathComponent). \(error.localizedDescription)"
                    transferStatus = "Imported \(index) of \(urls.count)"
                    return
                }
            }
            transferStatus = "Imported \(urls.count) \(urls.count == 1 ? "item" : "items")"
        }
    }
}

extension DockerEntry {
    var isDirectory: Bool { kind == .folder || kind == .folderLink }

    func fileKind(at location: DockerLocation) -> FileKind {
        guard kind == .file, let remote = URL(string: location.address) else { return .other }
        return FileSystemService.classifyKind(
            url: remote, fileExtension: (name as NSString).pathExtension,
            isDirectory: false, isPackage: false, isSymlink: false
        )
    }

    var typeTitle: String {
        switch kind {
        case .folder: "File folder"
        case .folderLink: "Folder link"
        case .file: "File"
        case .link: "Symbolic link"
        case .special: "Special file"
        }
    }
}
