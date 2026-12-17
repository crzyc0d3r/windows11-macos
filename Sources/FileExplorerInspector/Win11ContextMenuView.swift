import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

public struct Win11ContextMenuOverlay: View {
    public let store: ExplorerStore
    public let anchorPoint: CGPoint?

    @Environment(\.fluentTheme) private var theme
    @State private var activeSubmenu: ContextSubmenu?
    @Namespace private var menuSpace
    @State private var rowOrigins: [ContextSubmenu: CGFloat] = [:]
    @State private var showMoreOptions: Bool = false
    @State private var openWithApps: [AppChoice]?
    @State private var escapeMonitor: Any?

    private enum ContextSubmenu: Hashable {
        case openWith
        case compress
        case viewMode
        case sortBy
        case groupBy
        case newItem
    }

    public init(store: ExplorerStore, anchorPoint: CGPoint? = nil) {
        self.store = store
        self.anchorPoint = anchorPoint
    }

    public var body: some View {
        if let target = store.contextMenuTarget {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            dismiss()
                        }

                    ContextMenuLayout(
                        origin: resolvedOrigin(in: geo.size),
                        rowOrigin: activeSubmenu.flatMap { rowOrigins[$0] } ?? 6
                    ) {
                        mainMenuCard(for: target, width: 264)
                            .coordinateSpace(name: menuSpace)
                        if let activeSubmenu {
                            submenuPanel(for: activeSubmenu, target: target)
                                .id(activeSubmenu)
                        }
                    }
                }
                .task(id: target) {
                    activeSubmenu = nil
                    showMoreOptions = false
                    openWithApps = nil
                    store.syncClipboardFromSystem()
                    await loadOpenWithIfNeeded(for: target)
                }
            }
            .onAppear {
                installEscapeMonitor()
            }
            .onDisappear {
                removeEscapeMonitor()
                activeSubmenu = nil
            }
        }
    }

    private func resolvedOrigin(in size: CGSize) -> CGPoint {
        if let point = anchorPoint ?? store.contextMenuPoint { return point }
        return CGPoint(x: max(24, size.width * 0.34), y: max(24, size.height * 0.24))
    }

    @ViewBuilder
    private func mainMenuCard(for target: ContextMenuTarget, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            switch target {
            case .item(let item):
                itemMenuBody(items: [item], isSidebar: false)
            case .selection(let items):
                let resolved = items.isEmpty ? store.selectedItems : items
                if resolved.isEmpty {
                    backgroundMenuBody(location: store.activeTab.location)
                } else {
                    itemMenuBody(items: resolved, isSidebar: false)
                }
            case .sidebarItem(let url):
                let resolved = InspectorFormatters.resolveItem(for: url, in: store)
                itemMenuBody(items: [resolved], isSidebar: true)
            case .thisPCItem(let destination):
                menuRow(title: "Open", systemImage: "arrow.up.right.square", shortcut: "⏎") {
                    store.navigate(to: destination)
                    dismiss()
                }
                menuRow(title: "Open in new tab", systemImage: "plus.rectangle.on.rectangle") {
                    store.newTab(at: destination)
                    dismiss()
                }
                if let url = destination.urlIfFolder {
                    let pinned = store.isPinned(url: url)
                    menuRow(title: pinned ? "Unpin from Quick access" : "Pin to Quick access",
                            systemImage: pinned ? "pin.slash" : "pin") {
                        if pinned { store.unpinFolder(url: url) }
                        else { store.pinFolder(url: url, title: destination.displayTitle) }
                        dismiss()
                    }
                    menuRow(title: "Copy as path", systemImage: "link") {
                        InspectorFormatters.copyPathsToPasteboard([url])
                        dismiss()
                    }
                    menuRow(title: "Open in Terminal", systemImage: "terminal") {
                        store.openInTerminal(at: url)
                        dismiss()
                    }
                    if store.propertiesURL == url {
                        menuRow(title: "Properties", systemImage: "info.circle") {
                            store.showProperties(for: url)
                            dismiss()
                        }
                    } else {
                        menuRow(title: "Show details", systemImage: "sidebar.right") {
                            if store.settings.rightPaneMode != .details { store.setRightPaneMode(.details) }
                            dismiss()
                        }
                    }
                }
            case .background(let location):
                backgroundMenuBody(location: location)
            case .tab(let tabID):
                tabMenuBody(tabID: tabID)
            }
        }
        .padding(.vertical, 6)
        .frame(width: width)
        .background(menuSurfaceShape.fill(theme.palette.elevatedFlyout))
        .background(
            MicaBackground(variant: .acrylic)
                .clipShape(menuSurfaceShape)
                .allowsHitTesting(false)
        )
        .overlay(
            menuSurfaceShape
                .stroke(theme.palette.borderSubtle, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(
            color: Color.black.opacity(theme.colorScheme == .dark ? 0.45 : 0.16),
            radius: 18,
            x: 0,
            y: 8
        )
    }

    private var menuSurfaceShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
    }

    @ViewBuilder
    private func itemMenuBody(items: [FileItem], isSidebar: Bool) -> some View {
        let primary = items[0]
        let urls = items.map(\.url)
        let isTrash = !isSidebar && store.activeTab.location == .recycleBin

        if !isTrash {
            topActionIconBar(items: items, urls: urls, isSidebar: isSidebar)
            menuDivider()
        }

        if isTrash {
            menuRow(title: "Restore", systemImage: "arrow.uturn.backward") {
                store.restoreFromTrash(urls: urls)
                dismiss()
            }
            menuRow(title: "Delete permanently", systemImage: "trash.slash", isDestructive: true) {
                store.permanentDeleteItems(urls: urls)
                dismiss()
            }
            menuDivider()
            menuRow(title: "Properties", systemImage: "info.circle") {
                store.showProperties(for: primary.url)
                dismiss()
            }
        } else {
            menuRow(
                title: items.count > 1 ? "Open (\(items.count) items)" : "Open",
                systemImage: "arrow.up.right.square",
                shortcut: "⏎"
            ) {
                if items.count == 1 {
                    store.openItem(primary)
                } else {
                    for item in items {
                        if item.isDirectory && !item.isPackage {
                            store.newTab(at: .folder(item.url))
                        } else {
                            store.openItem(item)
                        }
                    }
                }
                dismiss()
            }

            if items.count == 1 && (!primary.isDirectory || primary.isPackage) && openWithApps?.isEmpty != true {
                submenuRow(title: "Open with", systemImage: "app.badge", submenu: .openWith)
            }

            if items.count == 1 && primary.isDirectory && !primary.isPackage {
                menuRow(title: "Open in new tab", systemImage: "plus.rectangle.on.rectangle") {
                    store.newTab(at: .folder(primary.url), activate: true)
                    dismiss()
                }

                let isPinned = store.isPinned(url: primary.url)
                menuRow(
                    title: isPinned ? "Unpin from Quick access" : "Pin to Quick access",
                    systemImage: isPinned ? "pin.slash" : "pin"
                ) {
                    if isPinned {
                        store.unpinFolder(url: primary.url)
                    } else {
                        store.pinFolder(url: primary.url, title: primary.name)
                    }
                    dismiss()
                }
            }

            if !isSidebar {
                let isFav = store.isFavorite(url: primary.url)
                menuRow(
                    title: isFav ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFav ? "star.slash" : "star"
                ) {
                    for url in urls {
                        if isFav {
                            store.removeFavorite(url: url)
                        } else {
                            store.addFavorite(url: url)
                        }
                    }
                    dismiss()
                }
            }

            menuRow(title: "Copy as path", systemImage: "link", shortcut: "⌥⌘C") {
                InspectorFormatters.copyPathsToPasteboard(urls)
                dismiss()
            }

            menuDivider()

            submenuRow(title: "Compress to", systemImage: "doc.zipper", submenu: .compress)

            if items.count == 1 && primary.kind == .archive {
                menuRow(title: "Extract all...", systemImage: "archivebox") {
                    store.extractArchive(at: primary.url)
                    dismiss()
                }
            }

            menuRow(title: "Open in Terminal", systemImage: "terminal") {
                if !store.snapshotMode {
                    InspectorFormatters.openInTerminal(url: primary.url, isDirectory: primary.isDirectory && !primary.isPackage)
                }
                dismiss()
            }

            menuDivider()

            if items.count == 1 && !primary.isDirectory {
                menuRow(title: "Quick Look", systemImage: "eye", shortcut: "Space") {
                    store.setSelection([primary.url])
                    if !store.isQuickLookPresented {
                        store.toggleQuickLook()
                    }
                    dismiss()
                }
            }

            menuRow(title: "Properties", systemImage: "info.circle", shortcut: "⌘I") {
                store.showProperties(for: primary.url)
                dismiss()
            }

            menuRow(
                title: showMoreOptions ? "Show fewer options" : "Show more options",
                systemImage: showMoreOptions ? "chevron.up.circle" : "ellipsis.circle"
            ) {
                activeSubmenu = nil
                showMoreOptions.toggle()
            }

            if showMoreOptions {
                menuDivider()
                menuRow(title: "Duplicate", systemImage: "plus.square.on.square",
                        isEnabled: store.canModifyItems(urls: urls)) {
                    store.duplicateItems(urls: urls)
                    dismiss()
                }
                menuRow(title: "Reveal in Finder", systemImage: "finder") {
                    store.revealInFinder(primary.url)
                    dismiss()
                }
                menuRow(title: "Delete permanently", systemImage: "trash.slash",
                        isEnabled: store.canModifyItems(urls: urls), isDestructive: true) {
                    store.permanentDeleteItems(urls: urls)
                    dismiss()
                }
            }
        }
    }

    private func topActionIconBar(items: [FileItem], urls: [URL], isSidebar: Bool) -> some View {
        let primary = items[0]
        let canModify = store.canModifyItems(urls: urls)
        let hasClipboard = store.clipboardPayload != nil
        let showPaste = hasClipboard && (primary.isDirectory && !primary.isPackage || store.activeTab.location.urlIfFolder != nil)

        return HStack(spacing: 2) {
            actionIconTile(title: "Cut", systemImage: "scissors", isEnabled: canModify) {
                store.cutItems(urls: urls)
                dismiss()
            }
            actionIconTile(title: "Copy", systemImage: "doc.on.doc") {
                store.copyItems(urls: urls)
                dismiss()
            }
            if showPaste {
                actionIconTile(title: "Paste", systemImage: "doc.on.clipboard") {
                    if primary.isDirectory && !primary.isPackage {
                        store.paste(into: primary.url)
                    } else {
                        store.pasteIntoCurrentFolder()
                    }
                    dismiss()
                }
            }
            if !isSidebar && items.count == 1 && store.activeTab.location.supportsFolderLayout {
                actionIconTile(title: "Rename", systemImage: "pencil", isEnabled: canModify) {
                    store.beginInlineRename(for: primary.url)
                    dismiss()
                }
            }
            actionIconTile(title: "Share", systemImage: "square.and.arrow.up") {
                if !store.snapshotMode {
                    InspectorFormatters.shareItems(urls)
                } else {
                    InspectorFormatters.copyPathsToPasteboard(urls)
                }
                dismiss()
            }
            actionIconTile(title: "Delete", systemImage: "trash", isEnabled: canModify, isDestructive: true) {
                store.deleteItems(urls: urls)
                dismiss()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private func actionIconTile(
        title: String,
        systemImage: String,
        isEnabled: Bool = true,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        ContextIconTileButton(
            title: title,
            systemImage: systemImage,
            isEnabled: isEnabled,
            isDestructive: isDestructive,
            action: action
        )
    }

    @ViewBuilder
    private func backgroundMenuBody(location: ExplorerLocation) -> some View {
        if location.supportsFolderLayout {
            submenuRow(title: "View", systemImage: "square.grid.2x2", submenu: .viewMode)
            submenuRow(title: "Sort by", systemImage: "arrow.up.arrow.down", submenu: .sortBy)
            submenuRow(title: "Group by", systemImage: "rectangle.3.group", submenu: .groupBy)
            menuDivider()
        }

        menuRow(title: "Refresh", systemImage: "arrow.clockwise", shortcut: "⌘R") {
            store.refresh()
            dismiss()
        }

        if let folderURL = location.urlIfFolder {
            menuRow(
                title: "Paste",
                systemImage: "doc.on.clipboard",
                shortcut: "⌘V",
                isEnabled: store.clipboardPayload != nil
            ) {
                store.paste(into: folderURL)
                dismiss()
            }
            menuDivider()
            submenuRow(title: "New", systemImage: "plus.circle", submenu: .newItem)
            menuRow(title: "Open in Terminal", systemImage: "terminal") {
                if !store.snapshotMode {
                    InspectorFormatters.openInTerminal(url: folderURL, isDirectory: true)
                }
                dismiss()
            }
            menuDivider()
            menuRow(title: "Properties", systemImage: "info.circle") {
                store.showProperties(for: folderURL)
                dismiss()
            }
        }
    }

    private func tabMenuBody(tabID: UUID) -> some View {
        Group {
            menuRow(title: "Duplicate tab", systemImage: "plus.square.on.square") {
                store.duplicateTab(id: tabID)
                dismiss()
            }
            menuRow(title: "Close tab", systemImage: "xmark", isEnabled: store.tabs.count > 1) {
                store.closeTab(id: tabID)
                dismiss()
            }
            menuRow(title: "Close other tabs", systemImage: "xmark.circle", isEnabled: store.tabs.count > 1) {
                store.closeOtherTabs(keeping: tabID)
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func submenuPanel(for submenu: ContextSubmenu, target: ContextMenuTarget) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            switch submenu {
            case .openWith:
                if let targetItem = primaryItem(from: target), let openWithApps {
                    let commands = VStack(alignment: .leading, spacing: 2) {
                        ForEach(openWithApps) { app in
                            submenuCommand(title: app.name, systemImage: "app") {
                                store.openItem(targetItem.url, withApplication: app.url)
                                dismiss()
                            }
                        }
                    }
                    if openWithApps.count > 12 {
                        ScrollView { commands }
                            .frame(height: 360)
                    } else {
                        commands
                    }
                } else {
                    Text("Looking for apps…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.palette.textSecondary)
                        .frame(height: 28)
                }

            case .compress:
                let urls = compressionURLs(for: target)
                ForEach(ArchiveFormat.allCases, id: \.self) { format in
                    submenuCommand(title: format.displayTitle, systemImage: "doc.zipper") {
                        store.compressItems(urls: urls, format: format)
                        dismiss()
                    }
                }
                menuDivider()
                submenuCommand(title: "Additional options…", systemImage: "slider.horizontal.3") {
                    store.showCompressionOptions(urls: urls)
                    dismiss()
                }

            case .viewMode:
                ForEach(ViewMode.allCases, id: \.self) { mode in
                    submenuCommand(
                        title: mode.displayTitle,
                        systemImage: mode.iconSystemName,
                        isChecked: store.activeTab.viewMode == mode
                    ) {
                        store.setViewMode(mode)
                        dismiss()
                    }
                }

            case .sortBy:
                ForEach(SortField.allCases, id: \.self) { field in
                    submenuCommand(
                        title: field.displayTitle,
                        systemImage: "arrow.up.arrow.down",
                        isChecked: store.activeTab.sortField == field
                    ) {
                        store.setSort(field: field, order: store.activeTab.sortOrder)
                        dismiss()
                    }
                }
                menuDivider()
                submenuCommand(
                    title: "Ascending",
                    systemImage: "arrow.up",
                    isChecked: store.activeTab.sortOrder == .ascending
                ) {
                    store.setSort(field: store.activeTab.sortField, order: .ascending)
                    dismiss()
                }
                submenuCommand(
                    title: "Descending",
                    systemImage: "arrow.down",
                    isChecked: store.activeTab.sortOrder == .descending
                ) {
                    store.setSort(field: store.activeTab.sortField, order: .descending)
                    dismiss()
                }

            case .groupBy:
                ForEach(GroupByField.allCases, id: \.self) { group in
                    submenuCommand(
                        title: group.displayTitle,
                        systemImage: "rectangle.3.group",
                        isChecked: store.activeTab.groupBy == group
                    ) {
                        store.setGroupBy(group)
                        dismiss()
                    }
                }

            case .newItem:
                submenuCommand(title: "Folder", systemImage: "folder.badge.plus") {
                    store.newFolder()
                    dismiss()
                }
                menuDivider()
                submenuCommand(title: "Text Document (.txt)", systemImage: "doc.plaintext") {
                    store.newFile(named: "New Text Document", fileExtension: "txt")
                    dismiss()
                }
                submenuCommand(title: "Markdown Document (.md)", systemImage: "doc.text") {
                    store.newFile(named: "README", fileExtension: "md")
                    dismiss()
                }
                submenuCommand(title: "JSON File (.json)", systemImage: "curlybraces") {
                    store.newFile(named: "data", fileExtension: "json")
                    dismiss()
                }
                submenuCommand(title: "Shell Script (.sh)", systemImage: "terminal") {
                    store.newFile(named: "script", fileExtension: "sh")
                    dismiss()
                }
                submenuCommand(title: "Rich Text Document (.rtf)", systemImage: "doc.richtext") {
                    store.newFile(named: "Document", fileExtension: "rtf")
                    dismiss()
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: 200)
        .background(menuSurfaceShape.fill(theme.palette.elevatedFlyout))
        .background(
            MicaBackground(variant: .acrylic)
                .clipShape(menuSurfaceShape)
                .allowsHitTesting(false)
        )
        .overlay(
            menuSurfaceShape
                .stroke(theme.palette.borderSubtle, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(
            color: Color.black.opacity(theme.colorScheme == .dark ? 0.45 : 0.16),
            radius: 16,
            x: 0,
            y: 6
        )
    }

    private func menuRow(
        title: String,
        systemImage: String,
        shortcut: String? = nil,
        isEnabled: Bool = true,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        ContextMenuRowButton(
            title: title,
            systemImage: systemImage,
            shortcut: shortcut,
            isChecked: false,
            hasSubmenu: false,
            isSubmenuOpen: false,
            isEnabled: isEnabled,
            isDestructive: isDestructive,
            onHoverSettled: { activeSubmenu = nil },
            action: action
        )
    }

    // Child rows cannot participate in the parent's hover selection. Otherwise
    // entering the flyout removes the very button the pointer is aiming for.
    private func submenuCommand(
        title: String,
        systemImage: String,
        isChecked: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        ContextMenuRowButton(
            title: title,
            systemImage: systemImage,
            shortcut: nil,
            isChecked: isChecked,
            hasSubmenu: false,
            isSubmenuOpen: false,
            isEnabled: true,
            isDestructive: false,
            onHoverSettled: nil,
            action: action
        )
    }

    private func submenuRow(title: String, systemImage: String, submenu: ContextSubmenu) -> some View {
        let space = menuSpace
        return ContextMenuRowButton(
            title: title,
            systemImage: systemImage,
            shortcut: nil,
            isChecked: false,
            hasSubmenu: true,
            isSubmenuOpen: activeSubmenu == submenu,
            isEnabled: true,
            isDestructive: false,
            onHoverSettled: { activeSubmenu = submenu },
            action: { activeSubmenu = submenu }
        )
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.frame(in: .named(space)).minY
        } action: { y in
            rowOrigins[submenu] = y
        }
    }

    private func menuDivider() -> some View {
        Divider()
            .overlay(theme.palette.borderSubtle)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
    }

    private func compressionURLs(for target: ContextMenuTarget) -> [URL] {
        if case .selection(let items) = target {
            return (items.isEmpty ? store.selectedItems : items).map(\.url)
        }
        return primaryItem(from: target).map { [$0.url] } ?? []
    }

    private func primaryItem(from target: ContextMenuTarget) -> FileItem? {
        switch target {
        case .item(let item):
            return item
        case .selection(let items):
            return items.first ?? store.primarySelectedItem
        case .sidebarItem(let url):
            return InspectorFormatters.resolveItem(for: url, in: store)
        default:
            return nil
        }
    }

    private func loadOpenWithIfNeeded(for target: ContextMenuTarget) async {
        guard let item = primaryItem(from: target), !item.isDirectory || item.isPackage else { return }
        let url = item.url
        let choices: [AppChoice]
        if store.snapshotMode {
            choices = await store.loadMetadata(for: url)?.openWithApps ?? []
        } else {
            // The menu needs registered applications only, never a scan of the file's contents.
            choices = await Task.detached(priority: .userInitiated) {
                MetadataService.resolveOpenWithApps(for: url, isDirectory: false).choices
            }.value
        }
        guard !Task.isCancelled else { return }
        openWithApps = choices
        if choices.isEmpty && activeSubmenu == .openWith {
            activeSubmenu = nil
        }
    }

    private func dismiss() {
        activeSubmenu = nil
        store.dismissContextMenu()
    }

    private func installEscapeMonitor() {
        removeEscapeMonitor()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    dismiss()
                }
                return nil
            }
            return event
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }
}

/// Place the two panels independently so opening a submenu never moves its parent.
private struct ContextMenuLayout: Layout {
    let origin: CGPoint
    let rowOrigin: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let menu = subviews.first else { return }
        let inside = bounds.insetBy(dx: 12, dy: 12)
        let size = menu.sizeThatFits(.unspecified)
        let x = max(inside.minX, min(bounds.minX + origin.x, inside.maxX - size.width))
        let y = max(inside.minY, min(bounds.minY + origin.y, inside.maxY - size.height))
        menu.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))

        guard subviews.count > 1 else { return }
        let flyout = subviews[1]
        let flyoutSize = flyout.sizeThatFits(.unspecified)
        let right = x + size.width + 6
        let left = x - 6 - flyoutSize.width
        let fitsRight = right + flyoutSize.width <= inside.maxX
        let preferRight = fitsRight || (left < inside.minX && inside.maxX - right > x - inside.minX)
        let flyoutX = preferRight ? min(right, inside.maxX - flyoutSize.width) : max(inside.minX, left)
        // Align the first child row with the trigger, allowing for panel padding.
        let flyoutY = max(inside.minY, min(y + rowOrigin - 6, inside.maxY - flyoutSize.height))
        flyout.place(at: CGPoint(x: flyoutX, y: flyoutY), anchor: .topLeading, proposal: ProposedViewSize(flyoutSize))
    }
}

private struct ContextIconTileButton: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool
    let isDestructive: Bool
    let action: () -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(
                        !isEnabled
                            ? theme.palette.textSecondary.opacity(0.45)
                            : (isDestructive ? theme.palette.dangerRed : theme.palette.textPrimary)
                    )
                    .frame(width: 36, height: 26)
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isEnabled ? theme.palette.textSecondary : theme.palette.textSecondary.opacity(0.45))
                    .lineLimit(1)
            }
            .frame(width: 40, height: 42)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered && isEnabled ? theme.palette.hoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .disabled(!isEnabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct ContextMenuRowButton: View {
    let title: String
    let systemImage: String
    let shortcut: String?
    let isChecked: Bool
    let hasSubmenu: Bool
    let isSubmenuOpen: Bool
    let isEnabled: Bool
    let isDestructive: Bool
    let onHoverSettled: (() -> Void)?
    let action: () -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: isChecked ? "checkmark" : systemImage)
                    .font(.system(size: 12.5, weight: isChecked ? .bold : .regular))
                    .foregroundStyle(foregroundColor)
                    .frame(width: 16, alignment: .center)

                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(foregroundColor)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.palette.textSecondary)
                }

                if hasSubmenu {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill((isHovered || isSubmenuOpen) && isEnabled ? theme.palette.hoverFill : Color.clear)
            )
            .padding(.horizontal, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .task(id: isHovered) {
            guard isHovered, let onHoverSettled else { return }
            // Allow diagonal travel over neighboring rows into the open flyout.
            do {
                try await Task.sleep(for: .milliseconds(190))
            } catch {
                return
            }
            onHoverSettled()
        }
    }

    private var foregroundColor: Color {
        if !isEnabled {
            return theme.palette.textSecondary.opacity(0.45)
        }
        if isDestructive {
            return theme.palette.dangerRed
        }
        return theme.palette.textPrimary
    }
}
