import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

/// Capture the exact drive and item at invocation, independent of later selection changes.
struct DockerFileRequest: Identifiable {
    let id = UUID()
    let action: DockerAction
    let folder: DockerLocation
    let target: DockerLocation
    let entry: DockerEntry?

    init?(_ action: DockerAction, folder: DockerLocation, selected: DockerEntry?, entries: [DockerEntry]) {
        guard folder.container != nil else { return nil }
        self.action = action
        self.folder = folder
        switch action {
        case .createFile, .createFolder, .importItems:
            entry = nil
            target = folder
        default:
            guard let selected, selected.kind != .special, entries.contains(selected),
                  DockerLocation.validName(selected.name) else { return nil }
            if action == .edit && selected.kind != .file { return nil }
            if action == .export && selected.kind != .file && selected.kind != .folder { return nil }
            entry = selected
            target = folder.appending(selected.name)
        }
    }

    func allowsDestination(_ destination: DockerLocation) -> Bool {
        guard destination.container == folder.container, destination != folder,
              case .directory(_, let parts) = destination,
              case .directory(_, let source) = target else { return false }
        return !parts.starts(with: source)
    }

    var title: String {
        switch action {
        case .createFile: "New file"
        case .createFolder: "New folder"
        case .rename: "Rename"
        case .move: "Move to"
        case .copy: "Copy to"
        case .edit: "Edit as text"
        case .delete: "Delete permanently?"
        case .export: "Copy to Mac"
        case .importItems: "Import from Mac"
        }
    }

    var confirmation: String {
        switch action {
        case .createFile, .createFolder: "Create"
        case .move: "Move here"
        case .copy: "Copy here"
        case .edit: "Save"
        case .delete: "Delete permanently"
        default: title
        }
    }
}

struct DockerFileDialog: View {
    let store: ExplorerStore
    let request: DockerFileRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.fluentTheme) private var theme
    @State private var name: String
    @State private var destination: DockerLocation
    @State private var folders: [DockerEntry]?
    @State private var text = ""
    @State private var original: String?
    @State private var errorMessage: String?
    @State private var submitting = false
    @State private var confirmDiscard = false
    private var browser: DockerBrowser { store.docker }

    init(store: ExplorerStore, request: DockerFileRequest) {
        self.store = store
        self.request = request
        _name = State(initialValue: request.entry?.name ?? "")
        _destination = State(initialValue: request.folder)
    }

    private var unsaved: Bool {
        guard let original else { return false }
        return !text.utf8.elementsEqual(original.utf8)
    }

    private var valid: Bool {
        switch request.action {
        case .createFile, .createFolder, .rename:
            DockerLocation.validName(name) && name != request.entry?.name
        case .edit: unsaved
        case .move, .copy: folders != nil && request.allowsDestination(destination)
        case .delete: true
        case .importItems, .export: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.title, systemImage: request.action == .delete ? "exclamationmark.triangle" : "shippingbox")
                .font(.system(size: 17, weight: .semibold))
            Text(request.target.address)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            inputs.disabled(submitting)
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(theme.palette.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if browser.isBusy || submitting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") {
                    if unsaved { confirmDiscard = true } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(submitting)
                if request.action == .delete {
                    // Deletion always requires an explicit choice, never just Return.
                    Button(request.confirmation, role: .destructive, action: submit)
                        .disabled(submitting || browser.isBusy)
                } else {
                    Button(request.confirmation, action: submit)
                        .keyboardShortcut(request.action == .edit ? KeyboardShortcut("s", modifiers: .command) : .defaultAction)
                        .disabled(!valid || submitting || browser.isBusy)
                }
            }
        }
        .font(.system(size: 13))
        .padding(22)
        .frame(width: request.action == .edit ? 680 : 470)
        .background(theme.palette.elevatedFlyout)
        .interactiveDismissDisabled(unsaved || submitting)
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        }
        .task(id: destination) { await load() }
    }

    @ViewBuilder private var inputs: some View {
        switch request.action {
        case .createFile, .createFolder, .rename:
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            if !name.isEmpty && !DockerLocation.validName(name) {
                Text("Use a name without slashes, other than . or ..")
                    .foregroundStyle(theme.palette.dangerRed)
            }
        case .delete:
            if request.entry?.kind == .folder {
                Text("The folder and all its contents will be deleted. This bypasses Trash and cannot be undone.")
            } else {
                Text("This bypasses Trash and cannot be undone.")
            }
            Text("Deleting files in a bind mount also deletes them on the host. Deleting files on a shared volume affects other containers.")
                .foregroundStyle(theme.palette.textSecondary)
        case .edit:
            if original != nil {
                DockerTextEditor(text: $text)
                    .frame(height: 325)
                    .border(theme.palette.borderSubtle)
                    .accessibilityLabel("File contents")
                Text("UTF-8 · Saving changes the file in place, including on a bind mount or shared volume.")
                    .font(.caption)
                    .foregroundStyle(theme.palette.textSecondary)
            }
        case .copy, .move:
            folderPicker
        case .importItems, .export:
            EmptyView()
        }
    }

    private var folderPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Up", systemImage: "arrow.up") {
                    if let parent = destination.parent.dockerLocation { destination = parent }
                }
                .disabled(destination.path == "/")
                Text(destination.path).lineLimit(1).truncationMode(.middle).help(destination.path)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let folders {
                        ForEach(folders) { folder in
                            let child = destination.appending(folder.name)
                            Button { destination = child } label: {
                                HStack {
                                    FluentIconView(kind: .folder, size: 18, isSymlink: folder.kind == .folderLink)
                                    Text(folder.name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption)
                                }
                                .padding(6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(child == request.target)
                        }
                        if folders.isEmpty {
                            Text("No subfolders").foregroundStyle(theme.palette.textSecondary).padding()
                        }
                    } else if errorMessage == nil {
                        ProgressView().padding()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 188)
            .background(theme.palette.contentCanvas)
            .border(theme.palette.borderSubtle)
        }
    }

    private func load() async {
        errorMessage = nil
        do {
            switch request.action {
            case .edit:
                let contents = try await browser.readText(request.target)
                text = contents
                original = contents
            case .copy, .move:
                folders = nil
                let listing = try await browser.entries(in: destination, showHidden: store.settings.showHiddenFiles)
                guard !Task.isCancelled else { return }
                folders = listing.filter(\.isDirectory)
            default: break
            }
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    private func submit() {
        guard valid, !submitting, !browser.isBusy, !store.snapshotMode else { return }
        submitting = true
        errorMessage = nil
        Task {
            defer { submitting = false }
            do {
                switch request.action {
                case .createFile: try await browser.createFile(request.folder.appending(name))
                case .createFolder: try await browser.createFolder(request.folder.appending(name))
                case .rename: try await browser.rename(request.target, to: name)
                case .copy: try await browser.copy(request.target, to: destination)
                case .move: try await browser.move(request.target, to: destination)
                case .delete: try await browser.delete(request.target, expectedKind: request.entry?.kind)
                case .edit:
                    guard let original else { return }
                    try await browser.saveText(text, at: request.target, original: original)
                case .importItems, .export: return
                }
                dismiss()
                if store.activeTab.location == .docker(request.folder) { store.refresh() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Keep quotes, dashes and indentation literal in configuration files and code.
struct DockerTextEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.allowsUndo = true
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textContainerInset = NSSize(width: 5, height: 7)
        editor.string = text
        editor.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        editor.isEditable = context.environment.isEnabled
        if !editor.string.utf8.elementsEqual(text.utf8) { editor.string = text }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            if let editor = notification.object as? NSTextView { text.wrappedValue = editor.string }
        }
    }
}
