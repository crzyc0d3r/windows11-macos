import FileExplorerCore
import FileExplorerDesign
import SwiftUI

/// The Explorer footer keeps counts and progress on the left and the two
/// view shortcuts flush with the lower-right corner.
public struct StatusBarView: View {
    public let store: ExplorerStore

    @Environment(\.fluentTheme) private var theme

    public init(store: ExplorerStore) {
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(itemCountText)
            separator

            if !store.selectedItems.isEmpty || !store.selectedThisPCItems.isEmpty {
                Text(selectionSummaryText)
                separator
            } else if store.selectedPeer != nil || store.selectedDockerEntry != nil {
                Text("1 item selected")
                separator
            }

            if let activeOp = store.activeOperations.first {
                ProgressView(value: activeOp.fractionCompleted)
                    .progressViewStyle(.linear)
                    .frame(width: 64)
                    .tint(theme.palette.accentBlue)
                Text(operationSummaryText(activeOp))
                    .foregroundStyle(theme.palette.textSecondary)
            }

            Spacer(minLength: 0)

            if store.activeTab.location.supportsFolderLayout {
                HStack(spacing: 0) {
                    StatusViewButton(mode: .details, title: "Details view", store: store)
                    StatusViewButton(mode: .largeIcons, title: "Large icons", store: store)
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(theme.palette.textPrimary)
        .lineLimit(1)
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(height: 24)
        .background(theme.palette.statusBar)
    }

    private var itemCountText: String {
        let count = displayedItemCount
        return count == 1 ? "1 item" : "\(count) items"
    }

    private var displayedItemCount: Int {
        switch store.activeTab.location {
        case .home: return store.selectableURLs.count
        case .docker: return store.docker.itemCount
        case .tailscale: return store.visiblePeers.count
        case .thisPC: return store.thisPCItems.count
        case .network: return store.volumes.filter { $0.volumeKind == .networkDrive }.count
        default: return store.currentItems.count
        }
    }

    private var selectionSummaryText: String {
        let selected = store.selectedItems
        let count = selected.count + store.selectedThisPCItems.count
        let countLabel = count == 1 ? "1 item selected" : "\(count) items selected"
        guard store.activeTab.location != .home else { return countLabel }
        let files = selected.filter { !$0.isDirectory }
        guard !files.isEmpty else { return countLabel }
        let totalSize = files.reduce(Int64(0)) { $0 + $1.size }
        let formatted = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
        return "\(countLabel)  \(formatted)"
    }

    private func operationSummaryText(_ op: FileOperationProgress) -> String {
        if store.activeOperations.count > 1 {
            return "\(op.title) (+\(store.activeOperations.count - 1))"
        }
        return op.title
    }

    private var separator: some View {
        Rectangle()
            .fill(theme.palette.textPrimary.opacity(0.65))
            .frame(width: 1, height: 12)
    }
}

private struct StatusViewButton: View {
    let mode: ViewMode
    let title: String
    let store: ExplorerStore

    @Environment(\.fluentTheme) private var theme
    @State private var hovered = false

    var body: some View {
        let active = store.activeTab.viewMode == mode
        Button {
            store.setViewMode(mode)
        } label: {
            RoundedRectangle(cornerRadius: 1.5)
                .strokeBorder(lineWidth: 1)
                .frame(width: 16, height: 16)
                .overlay {
                    if mode == .details {
                        VStack(spacing: 2) {
                            ForEach(0..<4, id: \.self) { _ in
                                Rectangle().frame(width: 12, height: 1)
                            }
                        }
                    } else {
                        Rectangle().frame(width: 10, height: 8)
                    }
                }
                .foregroundStyle(theme.palette.textPrimary.opacity(active || hovered ? 1 : 0.75))
                .frame(width: 24, height: 24)
                .background(hovered ? theme.palette.hoverFill : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { hovered = $0 }
    }
}
