import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI
import UniformTypeIdentifiers

public struct NavigationPaneView: View {
    public let store: ExplorerStore

    @Environment(\.fluentTheme) private var theme
    @State private var isQuickAccessExpanded = true
    @State private var isThisPCExpanded = true
    @State private var isDockerExpanded = false
    @State private var isNetworkExpanded = true
    @State private var isTailscaleExpanded = false
    @State private var dragStartWidth: CGFloat?
    @State private var isSplitterHovered = false
    @State private var didPushResizeCursor = false

    public init(store: ExplorerStore) {
        self.store = store
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SidebarRowView(
                    title: ExplorerLocation.home.displayTitle,
                    iconKind: .home,
                    isSelected: store.activeTab.location == .home,
                    store: store
                ) {
                    store.navigate(to: .home)
                }
                .contextMenu {
                    Button("Open in new tab") { store.newTab(at: .home) }
                    if !store.pinnedFolders.isEmpty {
                        Button(isQuickAccessExpanded ? "Collapse Quick access" : "Expand Quick access") {
                            isQuickAccessExpanded.toggle()
                        }
                    }
                }

                SidebarRowView(
                    title: ExplorerLocation.gallery.displayTitle,
                    iconKind: .gallery,
                    isSelected: store.activeTab.location == .gallery,
                    store: store
                ) {
                    store.navigate(to: .gallery)
                }

                ForEach(store.cloudLocations) { cloud in
                    volumeBranch(cloud, indent: 0)
                }

                if !store.pinnedFolders.isEmpty && isQuickAccessExpanded {
                    sectionDivider
                    quickAccessSection
                }

                sectionDivider
                driveSection(location: .thisPC, isExpanded: $isThisPCExpanded)
                driveSection(location: .network, isExpanded: $isNetworkExpanded)
                tailscaleBranch

                SidebarRowView(
                    title: ExplorerLocation.recycleBin.displayTitle,
                    iconKind: store.isTrashEmpty ? .recycleBinEmpty : .recycleBinFull,
                    isSelected: store.activeTab.location == .recycleBin,
                    store: store
                ) {
                    store.navigate(to: .recycleBin)
                }
            }
            .padding(.leading, 2)
            .padding(.trailing, 3)
            .padding(.vertical, 6)
        }
        .frame(width: clampedSidebarWidth)
        .background(theme.palette.navPane)
        .overlay(alignment: .trailing) { splitterHandle }
    }

    private var clampedSidebarWidth: CGFloat {
        min(420, max(180, store.settings.sidebarWidth))
    }

    private var quickAccessSection: some View {
        ForEach(store.pinnedFolders) { folder in
            let location = ExplorerLocation.folder(folder.url)
            SidebarRowView(
                title: folder.title,
                iconKind: FluentIconKind(locationIcon: location.iconKind),
                isSelected: isFolderActive(folder.url),
                onUnpin: { store.unpinFolder(url: folder.url) },
                dropTargetURL: folder.url,
                store: store
            ) {
                store.navigate(to: location)
            }
            .contextMenu {
                Button("Open") { store.navigate(to: location) }
                Button("Open in new tab") { store.newTab(at: location) }
                Divider()
                Button("Unpin from Quick access") { store.unpinFolder(url: folder.url) }
            }
        }
    }

    private func driveSection(location: ExplorerLocation, isExpanded: Binding<Bool>) -> some View {
        let network = location == .network
        let drives = store.volumes.filter { ($0.volumeKind == .networkDrive) == network }
        return VStack(alignment: .leading, spacing: 0) {
            SidebarRowView(
                title: location.displayTitle,
                iconKind: FluentIconKind(locationIcon: location.iconKind),
                isSelected: store.activeTab.location == location,
                disclosureExpanded: network && drives.isEmpty ? nil : isExpanded.wrappedValue,
                onToggleDisclosure: { isExpanded.wrappedValue.toggle() },
                store: store
            ) {
                store.navigate(to: location)
            }
            if isExpanded.wrappedValue {
                ForEach(drives) { volume in
                    volumeBranch(volume, indent: 1)
                }
                if !network { dockerBranch }
            }
        }
    }

    private var dockerBranch: some View {
        let current = store.activeTab.location.dockerLocation
        let browser = store.docker
        return VStack(alignment: .leading, spacing: 0) {
            SidebarRowView(
                title: "Docker", iconKind: .externalDrive, isSelected: current == .root,
                indentLevel: 1, disclosureExpanded: isDockerExpanded,
                onToggleDisclosure: { isDockerExpanded.toggle() }, store: store
            ) {
                isDockerExpanded = true
                store.navigate(to: .docker(.root))
            }
            .contextMenu {
                Button("Open in new tab") { store.newTab(at: .docker(.root)) }
                Button("Refresh containers") { Task { await browser.discover() } }
            }
            if isDockerExpanded {
                if let message = browser.driveMessage {
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.palette.textSecondary)
                        .padding(.leading, 52)
                        .padding(.vertical, 5)
                }
                ForEach(browser.drives) { drive in
                    SidebarRowView(
                        title: drive.name, iconKind: .externalDrive,
                        isSelected: current?.container?.id == drive.id, indentLevel: 2, store: store
                    ) { store.navigate(to: drive.root) }
                    .contextMenu {
                        Button("Open in new tab") { store.newTab(at: drive.root) }
                    }
                }
            }
        }
        .task(id: isDockerExpanded ? store.paneID : nil) {
            guard isDockerExpanded && !store.snapshotMode else { return }
            await browser.discover()
            await browser.monitor()
        }
    }

    private var tailscaleBranch: some View {
        let browser = store.tailscale
        let isBrowsing = store.activeTab.location == .tailscale
        return VStack(alignment: .leading, spacing: 0) {
            SidebarRowView(
                title: "Tailscale", iconKind: .networkDrive, isSelected: isBrowsing && store.selectedPeer == nil,
                symbol: "network", disclosureExpanded: isTailscaleExpanded,
                onToggleDisclosure: { isTailscaleExpanded.toggle() }, store: store
            ) {
                isTailscaleExpanded = true
                store.selectedPeerID = nil
                store.navigate(to: .tailscale)
            }
            .contextMenu {
                Button("Open in new tab") { store.newTab(at: .tailscale) }
                Button("Refresh machines") { Task { await browser.discover() } }
            }
            if isTailscaleExpanded {
                if let message = browser.message {
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.palette.textSecondary)
                        .padding(.leading, 48)
                        .padding(.vertical, 5)
                }
                ForEach(browser.peers) { peer in
                    SidebarRowView(
                        title: peer.name, iconKind: .thisPC, isSelected: store.selectedPeer?.id == peer.id,
                        indentLevel: 1, online: peer.online, store: store
                    ) { store.revealPeer(peer) }
                    .help("\(peer.name) · \(peer.ip) · \(peer.online ? "Online" : "Offline")")
                    .contextMenu {
                        Button("Remote files…") { store.browseFiles(of: peer) }
                            .disabled(!store.canBrowseFiles(of: peer))
                        Button("Browse shares…") { store.browseShares(of: peer) }
                            .disabled(peer.smbURL == nil || store.connectingPeerID != nil)
                        Button("Copy IP address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(peer.ip, forType: .string)
                        }
                    }
                }
            }
        }
        .onChange(of: isBrowsing, initial: true) { _, active in
            if active { isTailscaleExpanded = true }
        }
        .task(id: isTailscaleExpanded && !isBrowsing ? store.paneID : nil) {
            // The main view monitors the same list while browsing machines.
            guard isTailscaleExpanded, !isBrowsing, !store.snapshotMode else { return }
            await browser.discover()
            await browser.monitor()
        }
    }

    // Mounted drives also appear as children of the startup disk in the store.
    // Promote them to sibling rows while keeping their actual folder trees.
    private func volumeBranch(_ volume: VolumeInfo, indent: Int) -> some View {
        let roots = store.sidebarTreeNodes
        let path = volume.url.standardizedFileURL.path
        let existing = roots.first { $0.url.standardizedFileURL.path == path }
            ?? roots.first(where: { $0.url.path == "/" })?.children?.first { $0.url.standardizedFileURL.path == path }
        var children = existing?.children
        if path == "/" {
            let volumePaths = Set(store.volumes.map { $0.url.standardizedFileURL.path })
            children?.removeAll { volumePaths.contains($0.url.standardizedFileURL.path) }
        }
        let node = SidebarTreeNode(
            url: existing?.url ?? volume.url, name: volume.name, iconKind: volume.volumeKind.iconKind,
            children: children, isExpanded: existing?.isExpanded ?? false,
            hasChildren: existing?.hasChildren ?? true
        )
        return SidebarTreeBranchView(
            node: node,
            indentLevel: indent,
            store: store,
            managedByStore: existing != nil,
            isFolderActive: isFolderActive
        )
    }

    private func isFolderActive(_ url: URL) -> Bool {
        if case .folder(let current) = store.activeTab.location {
            return current.standardizedFileURL.path == url.standardizedFileURL.path
        }
        return false
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(theme.palette.borderSubtle)
            .frame(height: 1)
            .padding(.horizontal, 8)
            .frame(height: theme.rowHeight)
    }

    private var splitterHandle: some View {
        Rectangle()
            .fill(isSplitterHovered ? theme.palette.accentBlue : theme.palette.borderSubtle)
            .frame(width: 2)
            .frame(width: 5, alignment: .trailing)
            .contentShape(Rectangle())
            .onHover { hovering in
                isSplitterHovered = hovering
                if hovering && !didPushResizeCursor {
                    NSCursor.resizeLeftRight.push()
                    didPushResizeCursor = true
                } else if !hovering && didPushResizeCursor {
                    NSCursor.pop()
                    didPushResizeCursor = false
                }
            }
            .onDisappear {
                if didPushResizeCursor {
                    NSCursor.pop()
                    didPushResizeCursor = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStartWidth == nil {
                            dragStartWidth = clampedSidebarWidth
                        }
                        store.setSidebarWidth((dragStartWidth ?? clampedSidebarWidth) + value.translation.width)
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
    }
}

private struct SidebarTreeBranchView: View {
    let node: SidebarTreeNode
    let indentLevel: Int
    let store: ExplorerStore
    let managedByStore: Bool
    let isFolderActive: (URL) -> Bool

    // A cloud root can exist outside the mounted-volume tree. It still uses
    // the store's folder loader, including its hidden-files and snapshot rules.
    @State private var locallyExpanded = false
    @State private var localChildren: [SidebarTreeNode]?

    var body: some View {
        let children = localChildren ?? node.children
        let canExpand = children.map { !$0.isEmpty } ?? node.hasChildren
        let expanded = managedByStore ? node.isExpanded : locallyExpanded

        SidebarRowView(
            title: node.name,
            iconKind: FluentIconKind(locationIcon: node.iconKind),
            isSelected: isFolderActive(node.url),
            indentLevel: indentLevel,
            disclosureExpanded: canExpand ? expanded : nil,
            onToggleDisclosure: toggleExpansion,
            dropTargetURL: node.url,
            store: store
        ) {
            store.navigate(to: .folder(node.url))
        }
        .contextMenu {
            Button("Open in new tab") { store.newTab(at: .folder(node.url)) }
            if store.isPinned(url: node.url) {
                Button("Unpin from Quick access") { store.unpinFolder(url: node.url) }
            } else {
                Button("Pin to Quick access") { store.pinFolder(url: node.url, title: node.name) }
            }
        }
        .task(id: locallyExpanded) {
            guard locallyExpanded, children == nil else { return }
            let loaded = await store.loadChildFolders(of: node.url)
            if !Task.isCancelled { localChildren = loaded }
        }

        if expanded, let children {
            ForEach(children) { child in
                SidebarTreeBranchView(
                    node: child,
                    indentLevel: indentLevel + 1,
                    store: store,
                    managedByStore: managedByStore,
                    isFolderActive: isFolderActive
                )
            }
        }
    }

    private func toggleExpansion() {
        if !managedByStore {
            locallyExpanded.toggle()
        } else if node.isExpanded {
            store.collapseSidebarNode(url: node.url)
        } else {
            store.expandSidebarNode(url: node.url)
        }
    }
}

private struct SidebarRowView: View {
    let title: String
    let iconKind: FluentIconKind
    let isSelected: Bool
    var indentLevel: Int = 0
    var symbol: String?
    var online: Bool?
    var onUnpin: (() -> Void)?
    var disclosureExpanded: Bool?
    var onToggleDisclosure: (() -> Void)?
    var dropTargetURL: URL?
    let store: ExplorerStore
    let action: () -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var isHovered = false
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            if let disclosureExpanded, let onToggleDisclosure {
                Button(action: onToggleDisclosure) {
                    Image(systemName: disclosureExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.palette.textPrimary.opacity(0.85))
                        .frame(width: 30, height: theme.rowHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(disclosureExpanded ? "Collapse \(title)" : "Expand \(title)")
            }

            Button(action: action) {
                HStack(spacing: 5) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 14))
                            .foregroundStyle(theme.palette.textPrimary)
                            .frame(width: 16)
                    } else {
                        FluentIconView(kind: iconKind, size: 16)
                    }
                    Text(title)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if let online {
                        Circle()
                            .fill(online ? Color.green : Color.secondary)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel(online ? "Online" : "Offline")
                            .padding(.trailing, 10)
                    }
                }
                .padding(.leading, disclosureExpanded == nil ? 32 : 2)
                .frame(maxWidth: .infinity, minHeight: theme.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(title)

            if let onUnpin {
                Button(action: onUnpin) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.palette.textSecondary)
                        .rotationEffect(.degrees(45))
                        .frame(width: 20, height: theme.rowHeight)
                        .contentShape(Rectangle())
                }
                .help("Unpin from Quick access")
                .accessibilityLabel("Unpin \(title) from Quick access")
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, min(CGFloat(indentLevel) * 10, 90))
        .frame(height: theme.rowHeight)
        .background(rowFill.padding(.vertical, 0.5))
        .overlay {
            if isDropTargeted {
                Rectangle().strokeBorder(theme.palette.accentBlue, lineWidth: 1)
            }
        }
        .onHover { isHovered = $0 }
        .onDrop(
            of: [.fileURL],
            isTargeted: Binding(
                get: { isDropTargeted },
                set: { isDropTargeted = (dropTargetURL != nil) && $0 }
            )
        ) { providers in
            guard let dropTargetURL else { return false }
            return ChromeDropHelper.handleFileURLDrop(
                providers: providers,
                destinationFolder: dropTargetURL,
                store: store
            )
        }
    }

    private var rowFill: Color {
        if isDropTargeted { return theme.palette.selectionFill }
        if isSelected { return theme.isDark ? Color(fluentHex: 0x333333) : Color.black.opacity(0.08) }
        return isHovered ? theme.palette.hoverFill : .clear
    }
}
