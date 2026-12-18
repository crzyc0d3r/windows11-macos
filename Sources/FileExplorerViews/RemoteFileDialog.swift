import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

struct RemoteLoginForm: View {
    let peer: TailscalePeer
    let browser: TailscaleBrowser
    let guest: RemoteGuest?
    let connect: (TailscalePeer, String, Int) -> Void
    let back: () -> Void

    @State private var guestPeer: TailscalePeer?
    @State private var user = ""
    @State private var port = "22"
    private var isWSL: Bool { guest == nil && peer.os.lowercased().contains("windows") }
    private var target: TailscalePeer? { guest == nil ? peer : guestPeer }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let guest {
                Label(guest.name, systemImage: "desktopcomputer").font(.title2.bold())
                Text("Choose this guest’s enrolled Tailscale machine. The guest needs its own Explorer helper and SSH account.")
                Picker("Guest machine", selection: $guestPeer) {
                    Text("Choose machine…").tag(Optional<TailscalePeer>.none)
                    ForEach(browser.peers.filter { browser.isCurrent($0) && $0.id != peer.id }) { candidate in
                        Text("\(candidate.name) · \(candidate.ip)").tag(Optional(candidate))
                    }
                }
            } else {
                Label(peer.name, systemImage: "externaldrive.connected.to.line.below").font(.title2.bold())
                Text("\(peer.os) · \(peer.ip)").textSelection(.enabled)
                Text("Connect with your SSH key to a machine running the explorer-files subsystem. Verify its host key in Terminal before connecting here.")
                if isWSL {
                    Text("For WSL 2, use the Linux account and the port forwarded to that distribution on Windows.")
                }
            }
            HStack {
                TextField(isWSL ? "WSL 2 user" : "SSH user", text: $user)
                Text("Port")
                TextField("Port", text: $port).frame(width: 72)
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            HStack {
                if guest != nil { Button("Back") { back() } }
                Spacer()
                Button("Connect") {
                    if let target, let port = Int(port) { connect(target, user, port) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((target.map { !browser.isCurrent($0) } ?? true)
                          || !RemoteFileClient.validUser(user) || !(1...65535).contains(Int(port) ?? 0))
            }
        }
        .frame(width: 405)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if isWSL { port = "2222" } }
    }
}

enum RemoteDialog: Identifiable {
    case file, folder, rename(RemoteEntry), delete(RemoteEntry), text(RemoteEntry, String)

    var id: String {
        switch self {
        case .file: "New file"
        case .folder: "New folder"
        case .rename: "Rename"
        case .delete: "Delete permanently"
        case .text(let item, _): item.name
        }
    }

    var initialValue: String {
        switch self {
        case .rename(let item): item.name
        case .text(_, let original): original
        default: ""
        }
    }

    var isEditor: Bool { if case .text = self { true } else { false } }
    var deleting: Bool { if case .delete = self { true } else { false } }
}

struct RemoteFileDialog: View {
    let request: RemoteDialog
    let writable: Bool
    let disconnected: Bool
    let submit: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.fluentTheme) private var theme
    @State private var value: String
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var discard = false

    init(request: RemoteDialog, writable: Bool, disconnected: Bool, submit: @escaping (String) async throws -> Void) {
        self.request = request
        self.writable = writable
        self.disconnected = disconnected
        self.submit = submit
        _value = State(initialValue: request.initialValue)
    }

    private var changed: Bool { !request.initialValue.utf8.elementsEqual(value.utf8) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.id).font(.title3.bold()).lineLimit(2)
            switch request {
            case .delete(let item):
                Text(item.kind == "folder"
                     ? "Permanently delete “\(item.name)” and everything in it? This cannot be undone."
                     : "Permanently delete “\(item.name)”? This cannot be undone.")
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            case .text:
                DockerTextEditor(text: $value)
                    .disabled(!writable || task != nil)
                    .frame(height: 300)
                    .border(theme.palette.borderSubtle)
                if disconnected {
                    HStack {
                        Text("Disconnected. Copy your draft before closing.").foregroundStyle(theme.palette.dangerRed)
                        Button("Copy text") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(value, forType: .string)
                        }
                    }
                } else {
                    Text(writable ? "UTF-8 text · 4 MiB maximum" : "Read only").foregroundStyle(.secondary)
                }
            default:
                TextField("Name", text: $value).textFieldStyle(.roundedBorder).disabled(task != nil)
            }
            if let error { Text(error).foregroundStyle(theme.palette.dangerRed) }
            HStack {
                if task != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(writable ? "Cancel" : "Close") {
                    if request.isEditor && changed { discard = true } else { dismiss() }
                }.keyboardShortcut(.cancelAction).disabled(task != nil)
                if request.deleting {
                    Button("Delete permanently", role: .destructive, action: save)
                        .disabled(!writable || task != nil)
                } else if writable {
                    Button(request.isEditor ? "Save" : "OK", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!changed || task != nil || (!request.isEditor && !RemoteRequest.validPart(value)))
                }
            }
        }
        .padding(20).frame(width: request.isEditor ? 630 : 410)
        .interactiveDismissDisabled(task != nil || (request.isEditor && changed))
        .confirmationDialog("Discard your edits?", isPresented: $discard) {
            Button("Discard changes", role: .destructive) { dismiss() }
        }
        .onDisappear { task?.cancel() }
        .onChange(of: disconnected) { _, offline in
            if offline { task?.cancel() }
        }
    }

    private func save() {
        guard writable, task == nil else { return }
        error = nil
        task = Task {
            defer { task = nil }
            do { try await submit(value) }
            catch { self.error = error.localizedDescription }
        }
    }
}
