import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

/// Separate from local navigation. No SSH request is sent until Connect.
struct RemoteFilesSheet: View {
    let peer: TailscalePeer
    let browser: TailscaleBrowser

    private struct Connection {
        let peer: TailscalePeer
        let session: RemoteSession
        let inventory: RemoteResponse
        let login: String
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.fluentTheme) private var theme
    @State private var connection: Connection?
    @State private var guest: RemoteGuest?
    @State private var directory: RemoteDirectory?
    @State private var selection: String?
    @State private var clipboard: RemoteClipboardItem?
    @State private var dialog: RemoteDialog?
    @State private var task: Task<Void, Never>?
    @State private var status = ""
    @State private var error: String?

    private var selected: RemoteEntry? {
        guard let selection else { return nil }
        return directory?.entries.first { $0.id == selection }
    }
    private var isOnline: Bool { browser.isCurrent(connection?.peer ?? peer) }
    private var canWrite: Bool { connection?.inventory.writable == true }
    private var busy: Bool { task != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Remote files", systemImage: "network").font(.title3.bold())
                if let connection {
                    Text(connection.login).lineLimit(1).textSelection(.enabled)
                    Spacer()
                    Label(canWrite ? "Write enabled" : "Read only", systemImage: canWrite ? "pencil" : "lock")
                        .foregroundStyle(theme.palette.textSecondary)
                    Button("Disconnect") { reset() }.disabled(busy)
                }
                Spacer().frame(minWidth: 0)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            Group {
                if let connection, guest == nil {
                    HStack(spacing: 0) {
                        inventory(connection.inventory)
                        Divider()
                        if let directory {
                            files(directory)
                        } else {
                            ContentUnavailableView("Select a file system", systemImage: "externaldrive")
                        }
                    }
                } else {
                    RemoteLoginForm(peer: peer, browser: browser, guest: guest, connect: connect) {
                        guest = nil
                        error = nil
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(busy)
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                if let error {
                    Text(error).foregroundStyle(theme.palette.dangerRed).textSelection(.enabled)
                } else {
                    Text(status).foregroundStyle(theme.palette.textSecondary).lineLimit(2)
                }
                Spacer()
                if busy { Button("Cancel") { task?.cancel() } }
            }
            .padding(.horizontal, 16).frame(minHeight: 42)
        }
        .frame(width: 840, height: 520)
        .background(theme.palette.contentCanvas)
        .sheet(item: $dialog) { request in
            RemoteFileDialog(request: request, writable: canWrite, disconnected: connection == nil) { value in
                try await submit(request, value: value)
            }
        }
        .onChange(of: isOnline) { _, online in
            if !online {
                task?.cancel()
                // Preserve an open draft for copying even if status discovery
                // fails temporarily. Never reconnect it to another peer.
                reset(keepEditor: true)
                error = "The machine went offline or changed its Tailscale address."
            }
        }
        .onDisappear { task?.cancel() }
    }

    private func inventory(_ inventory: RemoteResponse) -> some View {
        List {
            Button(action: refreshInventory) {
                Label("Refresh file systems", systemImage: "arrow.clockwise")
            }.buttonStyle(.plain)
            Section("File systems") {
                ForEach(inventory.roots) { root in
                    Button {
                        browse(root, [])
                    } label: {
                        Label(root.name, systemImage: root.kind == "docker" ? "shippingbox" : "externaldrive")
                            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(directory?.root == root ? theme.palette.selectionFill : Color.clear)
                    .help(root.name)
                }
            }
            if !inventory.guests.isEmpty {
                Section("Guests") {
                    ForEach(inventory.guests) { vm in
                        Button {
                            guest = vm
                            status = ""
                            error = nil
                        } label: {
                            VStack(alignment: .leading) {
                                Label(vm.name, systemImage: "desktopcomputer").lineLimit(1)
                                Text("\(vm.kind) · \(vm.state)").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Choose the Tailscale machine for \(vm.name)")
                    }
                }
            }
            ForEach(inventory.warnings, id: \.self) { warning in
                Text(warning).font(.caption).foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 210)
    }

    private func files(_ folder: RemoteDirectory) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { browse(folder.root, Array(folder.path.dropLast())) } label: {
                    Label("Up", systemImage: "arrow.up")
                }
                .disabled(folder.path.isEmpty)
                Button { browse(folder.root, folder.path) } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                Text(folder.address).font(.system(.body, design: .monospaced))
                    .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(folder.entries.count) items").foregroundStyle(.secondary)
            }
            .labelStyle(.iconOnly).padding(10)
            Divider()
            HStack(spacing: 8) {
                Menu("New") {
                    Button("Folder…") { dialog = .folder }
                    Button("File…") { dialog = .file }
                }.fixedSize().disabled(!canWrite)
                Button("Upload…") { transfer(nil, folder: folder) }.disabled(!canWrite)
                Button("Download…") {
                    if let selected { transfer(selected, folder: folder) }
                }.disabled(!supported(selected))
                Button(selected?.kind == "folder" ? "Open" : "Open as text") {
                    if let selected { open(selected, in: folder) }
                }.disabled(!supported(selected))
                Menu("Manage") { actions(folder, selected) }.fixedSize().disabled(!canWrite)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            if let clipboard {
                HStack {
                    Text("\(clipboard.move ? "Moving" : "Copying") \(clipboard.item.name)")
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Paste here") { paste(clipboard, in: folder) }
                        .disabled((try? clipboard.request(in: folder)) == nil)
                    Button("Clear") { self.clipboard = nil }
                }
                .padding(.horizontal, 10).padding(.bottom, 8)
            }
            Divider()
            Table(folder.entries, selection: $selection) {
                TableColumn("Name") { item in
                    Label(item.name, systemImage: item.kind == "folder" ? "folder.fill" : item.kind == "link" ? "link" : "doc")
                        .lineLimit(1).truncationMode(.middle)
                }
                TableColumn("Kind") { item in Text(item.kind.capitalized) }.width(78)
                TableColumn("Size") { item in
                    Text(item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
                }.width(92)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                let item = folder.entries.first { ids.contains($0.id) }
                if let item, supported(item) {
                    Button(item.kind == "folder" ? "Open" : "Open as text") { open(item, in: folder) }
                    Button("Download…") { transfer(item, folder: folder) }
                    Divider()
                }
                if canWrite { actions(folder, item) }
            } primaryAction: { ids in
                if let item = folder.entries.first(where: { ids.contains($0.id) }) { open(item, in: folder) }
            }
            .overlay {
                if folder.entries.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder
    private func actions(_ folder: RemoteDirectory, _ item: RemoteEntry?) -> some View {
        if let item, supported(item) {
            Button("Cut") { clipboard = try? folder.transfer(item, move: true) }
            Button("Copy") { clipboard = try? folder.transfer(item, move: false) }
            Button("Rename…") { dialog = .rename(item) }
            Divider()
            Button("Delete permanently…", role: .destructive) { dialog = .delete(item) }
        } else {
            Button("Select a file or folder") {}.disabled(true)
        }
    }

    private func supported(_ entry: RemoteEntry?) -> Bool {
        entry?.kind == "file" || entry?.kind == "folder"
    }

    private func reset(keepEditor: Bool = false) {
        connection = nil
        directory = nil
        selection = nil
        clipboard = nil
        if !keepEditor || dialog?.isEditor != true { dialog = nil }
        guest = nil
        status = ""
        error = nil
    }

    private func run(_ message: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        error = nil
        status = message
        task = Task {
            defer { task = nil }
            do {
                try await work()
                status = ""
            } catch {
                status = ""
                if Task.isCancelled {
                    self.error = "Cancelled. Refresh to check for completed changes."
                } else {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func connect(_ target: TailscalePeer, user: String, port: Int) {
        run("Connecting to \(target.name)…") {
            let session = try RemoteSession(peer: target, browser: browser, user: user, port: port)
            let inventory = try await session.call(RemoteRequest(op: "roots"))
            guard let host = inventory.roots.first(where: { $0.id == "host" }) else {
                throw RemoteFileError.protocolError
            }
            try Task.checkCancellation()
            reset()
            connection = Connection(peer: target, session: session, inventory: inventory,
                                    login: "\(target.name) · \(user)@\(target.ip) · \(port)")
            try await load(host, [], session)
        }
    }

    private func browse(_ root: RemoteRoot, _ path: [String]) {
        guard let session = connection?.session else { return }
        run("Loading…") { try await load(root, path, session) }
    }

    private func refreshInventory() {
        guard let previous = connection else { return }
        run("Checking file systems…") {
            let inventory = try await previous.session.call(RemoteRequest(op: "roots"))
            guard let host = inventory.roots.first(where: { $0.id == "host" }) else {
                throw RemoteFileError.protocolError
            }
            try Task.checkCancellation()
            connection = Connection(peer: previous.peer, session: previous.session,
                                    inventory: inventory, login: previous.login)
            clipboard = nil
            let retained = directory.flatMap { inventory.roots.contains($0.root) ? $0 : nil }
            directory = retained
            try await load(retained?.root ?? host, retained?.path ?? [], previous.session)
        }
    }

    private func load(_ root: RemoteRoot, _ path: [String], _ session: RemoteSession) async throws {
        let updated = try await RemoteDirectory.load(root, path: path, using: session)
        try Task.checkCancellation()
        selection = nil
        directory = updated
    }

    private func open(_ item: RemoteEntry, in folder: RemoteDirectory) {
        guard let session = connection?.session else { return }
        let path = folder.path + [item.name]
        if item.kind == "folder" {
            browse(folder.root, path)
        } else if item.kind == "file" {
            run("Reading \(item.name)…") {
                guard item.size ?? 0 <= RemoteSession.textLimit else { throw RemoteFileError.tooLarge }
                let original = try await session.text(root: folder.root.id, path: path)
                try Task.checkCancellation()
                dialog = .text(item, original)
            }
        }
    }

    private func paste(_ item: RemoteClipboardItem, in folder: RemoteDirectory) {
        guard canWrite, let session = connection?.session else { return }
        run(item.move ? "Moving…" : "Copying…") {
            try await session.call(item.request(in: folder))
            clipboard = nil
            try await load(folder.root, folder.path, session)
        }
    }

    // Keep the editor open with the user's draft if a save fails.
    private func submit(_ action: RemoteDialog, value: String) async throws {
        guard canWrite, let session = connection?.session, let folder = directory else {
            throw RemoteFileError.denied
        }
        switch action {
        case .folder:
            try await session.call(folder.create(name: value, folder: true))
        case .file:
            try await session.call(folder.create(name: value, folder: false))
        case .rename(let item):
            try await session.call(folder.transfer(item, move: true).request(in: folder, name: value))
        case .delete(let item):
            try await session.call(folder.delete(item))
        case .text(let item, let original):
            try await session.save(value, original: original, root: folder.root.id, path: folder.path + [item.name])
        }
        dialog = nil
        clipboard = nil
        browse(folder.root, folder.path)
    }

    private func transfer(_ item: RemoteEntry?, folder: RemoteDirectory) {
        guard let connection, item != nil || canWrite else { return }
        let upload = item == nil
        let panel = NSOpenPanel()
        panel.prompt = upload ? "Upload" : "Download here"
        panel.message = upload
            ? "Upload to \(connection.peer.name) · \(folder.root.name) · \(folder.address). Existing items will not be replaced."
            : "Choose a destination on your Mac for \(item?.name ?? "")."
        panel.canChooseFiles = upload
        panel.canChooseDirectories = true
        panel.canCreateDirectories = !upload
        panel.allowsMultipleSelection = upload
        panel.resolvesAliases = false
        run("Choosing files…") {
            guard await panel.begin() == .OK, let first = panel.urls.first else { return }
            try Task.checkCancellation()
            if let item {
                status = "Downloading \(item.name)…"
                try await connection.session.download(item, root: folder.root.id, from: folder.path, into: first)
            } else {
                do {
                    for url in panel.urls {
                        status = "Uploading \(url.lastPathComponent)…"
                        try await connection.session.upload(url, root: folder.root.id, into: folder.path)
                    }
                } catch {
                    try? await load(folder.root, folder.path, connection.session)
                    if Task.isCancelled { throw CancellationError() }
                    self.error = "\(error.localizedDescription) Completed uploads may remain on the machine."
                    return
                }
                try await load(folder.root, folder.path, connection.session)
            }
        }
    }
}
