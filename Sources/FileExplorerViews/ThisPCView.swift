import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

public struct ThisPCView: View {
    public let store: ExplorerStore

    @Environment(\.fluentTheme) private var theme
    @State private var paneWidth: CGFloat = 0
    @State private var isFoldersCollapsed = false
    @State private var isDrivesCollapsed = false
    @State private var isDockerCollapsed = false
    @State private var isNetworkCollapsed = false
    @State private var hoveredID: URL?
    private let onFocusCanvas: () -> Void

    public init(store: ExplorerStore, onFocusCanvas: @escaping () -> Void = {}) {
        self.store = store
        self.onFocusCanvas = onFocusCanvas
    }

    private var folderColumns: [GridItem] {
        [GridItem(.adaptive(minimum: min(185, max(96, paneWidth - 64)), maximum: 240), spacing: 12)]
    }

    private var driveColumns: [GridItem] {
        [GridItem(.adaptive(minimum: min(265, max(96, paneWidth - 64)), maximum: 340), spacing: 12)]
    }

    public var body: some View {
        let items = store.thisPCItems
        let folders = items.filter { $0.section == .folders }
        let drives = items.filter { $0.section == .drives }
        let containers = items.filter { $0.section == .docker }
        let network = items.filter { $0.section == .network }
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Folders section
                VStack(alignment: .leading, spacing: 10) {
                    Win11SectionHeader(
                        title: "Folders",
                        count: folders.count,
                        isCollapsed: isFoldersCollapsed
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isFoldersCollapsed.toggle()
                        }
                    }

                    if !isFoldersCollapsed {
                        LazyVGrid(columns: folderColumns, spacing: 10) {
                            ForEach(folders) { card($0) }
                        }
                        .padding(.horizontal, 6)
                    }
                }

                // Devices and drives section
                VStack(alignment: .leading, spacing: 10) {
                    Win11SectionHeader(
                        title: "Devices and drives",
                        count: drives.count,
                        isCollapsed: isDrivesCollapsed
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isDrivesCollapsed.toggle()
                        }
                    }

                    if !isDrivesCollapsed {
                        if drives.isEmpty {
                            Text("No local drives detected.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.palette.textSecondary)
                                .padding(.horizontal, 12)
                        } else {
                            LazyVGrid(columns: driveColumns, spacing: 12) {
                                ForEach(drives) { card($0) }
                            }
                            .padding(.horizontal, 6)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Win11SectionHeader(title: "Docker", count: containers.count, isCollapsed: isDockerCollapsed) {
                        isDockerCollapsed.toggle()
                    }
                    if !isDockerCollapsed {
                        if let message = store.docker.driveMessage {
                            Text(message)
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.palette.textSecondary)
                                .padding(.horizontal, 12)
                        } else {
                            LazyVGrid(columns: driveColumns, spacing: 12) {
                                ForEach(containers) { card($0) }
                            }
                            .padding(.horizontal, 6)
                        }
                    }
                }
                .task(id: isDockerCollapsed) {
                    if !isDockerCollapsed && !store.snapshotMode { await store.docker.monitor() }
                }

                // Network locations section
                VStack(alignment: .leading, spacing: 10) {
                    Win11SectionHeader(
                        title: "Network locations",
                        count: network.count,
                        isCollapsed: isNetworkCollapsed
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isNetworkCollapsed.toggle()
                        }
                    }

                    if !isNetworkCollapsed {
                        LazyVGrid(columns: driveColumns, spacing: 12) {
                            ForEach(network) { card($0) }
                        }
                        .padding(.horizontal, 6)
                    }
                }
            }
            .padding(20)
            // A click beside a card must clear selection immediately, even
            // while its double-tap recognizer is waiting for a second click.
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture {
                    onFocusCanvas()
                    store.deselectAll()
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
        .background(theme.palette.contentCanvas)
        .contentShape(Rectangle())
        .onTapGesture {
            onFocusCanvas()
            store.deselectAll()
        }
        .onCanvasRightClick {
            onFocusCanvas()
            store.deselectAll()
            store.showContextMenu(for: .background(.thisPC))
        }
    }

    private func card(_ item: ThisPCItem) -> some View {
        let selected = store.activeTab.selectedURLs.contains(item.id)
        let shape = RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
        return Group {
            if let volume = item.volume {
                driveCard(volume)
            } else if let drive = item.location.dockerLocation?.container {
                DockerDriveLabel(drive: drive)
            } else if item.location == .network {
                networkDiscoveryCard
            } else {
                folderCard(item)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(shape.fill(selected ? theme.palette.selectionFill :
            (hoveredID == item.id ? theme.palette.hoverFill : theme.palette.cardSurface)))
        .overlay(shape.stroke(selected ? theme.palette.accentBlue : theme.palette.borderSubtle, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hoveredID = $0 ? item.id : nil }
        .onTapGesture {
            onFocusCanvas()
            let flags = NSEvent.modifierFlags
            store.clickThisPCItem(item, clickCount: 1,
                                  extending: flags.contains(.shift), toggling: flags.contains(.command))
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            let flags = NSEvent.modifierFlags
            guard !flags.contains(.shift), !flags.contains(.command) else { return }
            store.clickThisPCItem(item, clickCount: 2, extending: false, toggling: false)
        })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.navigate(to: item.location) }
        .overlay {
            RightClickHandlerOverlay {
                onFocusCanvas()
                if !selected { store.selectItem(url: item.id) }
                store.showContextMenu(for: .thisPCItem(item.location))
            }
        }
    }

    private func folderCard(_ folder: ThisPCItem) -> some View {
        HStack(spacing: 12) {
            FluentIconView(kind: FluentIconKind(locationIcon: folder.icon), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                    .lineLimit(1)
                Text(folder.id.path)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }

    private func driveCard(_ volume: VolumeInfo) -> some View {
        let isNearFull = volume.usedFraction >= 0.90
        let barColor = isNearFull
            ? Color(red: 0.769, green: 0.169, blue: 0.110) // #C42B1C
            : theme.palette.accentBlue
        let freeString = ExplorerViewFormatting.formattedDriveSpace(volume.freeBytes)
        let totalString = ExplorerViewFormatting.formattedDriveSpace(volume.totalBytes)

        return HStack(spacing: 12) {
            FluentIconView(kind: FluentIconKind(locationIcon: volume.volumeKind.iconKind), size: 42)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(volume.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(volume.fileSystemFormat)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.palette.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.palette.hoverFill)
                        )
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(theme.palette.borderSubtle)
                        Capsule(style: .continuous)
                            .fill(barColor)
                            .frame(width: max(4, geo.size.width * CGFloat(volume.usedFraction)))
                    }
                }
                .frame(height: 6)

                Text("\(freeString) free of \(totalString)")
                    .font(.system(size: 11))
                    .foregroundStyle(isNearFull ? barColor : theme.palette.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private var networkDiscoveryCard: some View {
        HStack(spacing: 12) {
            FluentIconView(kind: .networkDrive, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text("Network")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                Text("Browse shared servers & mounted drives")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.palette.textSecondary)
        }
    }
}
