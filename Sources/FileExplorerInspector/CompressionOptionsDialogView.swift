import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

public struct CompressionOptionsDialogView: View {
    @Bindable private var store: ExplorerStore

    public init(store: ExplorerStore) {
        self.store = store
    }

    public var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .sheet(item: $store.compressionRequest) { request in
                ArchiveForm(options: request.options) { options in
                    store.compressItems(urls: request.urls, options: options)
                }
            }
    }
}

private struct ArchiveForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.fluentTheme) private var theme
    @State var options: ArchiveOptions
    let create: (ArchiveOptions) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Create Archive", systemImage: "doc.zipper")
                .font(.system(size: 17, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
                GridRow {
                    Text("Archive name")
                    HStack(spacing: 4) {
                        TextField("Archive name", text: $options.name)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        if !options.name.lowercased().hasSuffix(".\(options.fileExtension)") {
                            Text(".\(options.fileExtension)")
                                .foregroundStyle(theme.palette.textSecondary)
                        }
                    }
                }
                GridRow {
                    Text("Save in")
                    HStack {
                        Text(options.destinationFolder.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(options.destinationFolder.path)
                        Spacer()
                        Button("Browse…", action: chooseFolder)
                    }
                }
                GridRow {
                    Text("Archive format")
                    Picker("Archive format", selection: $options.format) {
                        ForEach(ArchiveFormat.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Compression method")
                    Picker("Compression method", selection: $options.method) {
                        ForEach(options.format.methods, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                }
                if options.method != .store {
                    GridRow {
                        Text("Compression level")
                        VStack(spacing: 2) {
                            Slider(value: Binding(
                                get: { Double(options.level) },
                                set: { options.level = Int($0.rounded()) }
                            ), in: 1...9, step: 1)
                            .accessibilityLabel("Compression level")
                            .accessibilityValue("\(options.level) of 9")
                            HStack {
                                Text("Faster")
                                Spacer()
                                Text("\(options.level)")
                                Spacer()
                                Text("Smaller")
                            }
                            .font(.caption)
                            .foregroundStyle(theme.palette.textSecondary)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    create(options)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(options.fileName == nil)
            }
        }
        .padding(22)
        .frame(width: 490)
        .foregroundStyle(theme.palette.textPrimary)
        .tint(theme.palette.accentBlue)
        .background(theme.palette.elevatedFlyout)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = options.destinationFolder
        if panel.runModal() == .OK, let folder = panel.url {
            options.destinationFolder = folder
        }
    }
}
