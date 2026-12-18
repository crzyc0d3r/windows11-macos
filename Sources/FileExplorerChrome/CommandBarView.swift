import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

/// Command groups directly below the address row.
struct CommandBarView: View {
    let store: ExplorerStore

    @Environment(\.fluentTheme) private var theme

    private let barHeight: CGFloat = 47

    var body: some View {
        HStack(spacing: 4) {
            if store.activeTab.location == .recycleBin {
                recycleBinActions
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            } else if store.activeTab.location.dockerLocation != nil {
                dockerActions
            } else if store.activeTab.location == .tailscale {
                tailscaleActions
            } else {
                standardActions
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }

            Spacer(minLength: 8)

            detailsButton
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(.horizontal, 10)
        .frame(height: barHeight)
        .background(theme.palette.commandBar)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.palette.borderSubtle)
                .frame(height: 1)
        }
    }

    // MARK: - Recycle Bin Contextual Bar

    private var recycleBinActions: some View {
        HStack(spacing: 4) {
            CommandBarTextButton(
                title: "Empty Recycle Bin",
                systemName: "trash.slash",
                isEnabled: !store.isTrashEmpty
            ) {
                store.emptyTrash()
            }

            toolbarDivider

            CommandBarTextButton(
                title: "Restore the selected items",
                systemName: "arrow.uturn.backward",
                isEnabled: !store.selectedItems.isEmpty
            ) {
                store.restoreFromTrash(urls: store.selectedItems.map(\.url))
            }

            CommandBarTextButton(
                title: "Restore all items",
                systemName: "arrow.uturn.backward.circle",
                isEnabled: !store.currentItems.isEmpty
            ) {
                store.restoreFromTrash(urls: store.currentItems.map(\.url))
            }

            toolbarDivider

            sortMenu
            viewMenu
        }
    }

    // MARK: - Docker and Tailscale

    private var dockerActions: some View {
        HStack(spacing: 4) {
            if store.activeTab.location.dockerLocation?.container != nil {
                newMenu(isEnabled: store.canRequestDocker(.createFolder))
                toolbarDivider
                CommandIconButton(symbol: .cut, isEnabled: store.canRequestDocker(.move), tooltip: "Cut within this drive (⌘X)") {
                    store.cutSelectedItems()
                }
                CommandIconButton(symbol: .copy, isEnabled: store.canRequestDocker(.copy), tooltip: "Copy within this drive (⌘C)") {
                    store.copySelectedItems()
                }
                CommandIconButton(symbol: .paste, isEnabled: store.canRequestDocker(.importItems), tooltip: "Paste (⌘V)") {
                    store.pasteIntoCurrentFolder()
                }
                toolbarDivider
                CommandBarTextButton(title: "Import…", systemName: "square.and.arrow.down",
                                     isEnabled: store.canRequestDocker(.importItems)) {
                    store.requestDocker(.importItems)
                }.help("Import files or folders from this Mac")
                CommandBarTextButton(title: "Copy to Mac…", systemName: "square.and.arrow.up",
                                     isEnabled: store.canRequestDocker(.export)) {
                    store.requestDocker(.export)
                }
                toolbarDivider
                CommandIconButton(symbol: .rename, isEnabled: store.canRequestDocker(.rename), tooltip: "Rename (F2)") {
                    store.requestDocker(.rename)
                }
                CommandIconButton(symbol: .delete, isEnabled: store.canRequestDocker(.delete), tooltip: "Delete… (⌘⌫)") {
                    store.requestDocker(.delete)
                }
            } else {
                CommandBarTextButton(title: "Refresh containers", systemName: "arrow.clockwise", isEnabled: true) {
                    store.refresh()
                }
            }
            toolbarDivider
            viewMenu
            moreMenu
        }
    }

    private var tailscaleActions: some View {
        let peer = store.selectedPeer
        return HStack(spacing: 4) {
            CommandBarTextButton(title: "Remote files…", systemName: "folder.badge.gearshape",
                                 isEnabled: peer.map { store.canBrowseFiles(of: $0) } ?? false) {
                if let peer { store.browseFiles(of: peer) }
            }
            CommandBarTextButton(title: "Browse shares…", systemName: "externaldrive.connected.to.line.below",
                                 isEnabled: peer?.smbURL != nil && store.connectingPeerID == nil) {
                if let peer { store.browseShares(of: peer) }
            }
            CommandBarTextButton(title: "Copy IP", systemName: "doc.on.doc", isEnabled: peer != nil) {
                if let peer { copyString(peer.ip) }
            }
            CommandBarTextButton(title: "Refresh", systemName: "arrow.clockwise", isEnabled: !store.tailscale.isLoading) {
                Task { await store.tailscale.discover() }
            }
            toolbarDivider
            viewMenu
            moreMenu
        }
    }

    private func copyString(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Standard Command Bar

    private var standardActions: some View {
        let canCreateInLocation = store.activeTab.location.urlIfFolder != nil
        let hasSelection = !store.selectedItems.isEmpty
        let primarySelection = store.primarySelectedItem

        return HStack(spacing: 4) {
            newMenu(isEnabled: canCreateInLocation)

            toolbarDivider

            HStack(spacing: 16) {
                CommandIconButton(
                    symbol: .cut,
                    isEnabled: store.canModifySelection,
                    tooltip: "Cut (⌘X)"
                ) {
                    store.cutSelectedItems()
                }

                CommandIconButton(
                    symbol: .copy,
                    isEnabled: hasSelection,
                    tooltip: "Copy (⌘C)"
                ) {
                    store.copySelectedItems()
                }

                CommandIconButton(
                    symbol: .paste,
                    isEnabled: store.clipboardPayload != nil && canCreateInLocation,
                    tooltip: "Paste (⌘V)"
                ) {
                    store.pasteIntoCurrentFolder()
                }

                CommandIconButton(
                    symbol: .rename,
                    isEnabled: primarySelection != nil && store.activeTab.location.supportsFolderLayout,
                    tooltip: "Rename (F2)"
                ) {
                    if let item = primarySelection {
                        store.beginInlineRename(for: item.url)
                    }
                }

                ShareMenuButton(
                    urls: store.selectedItems.map(\.url),
                    isSnapshotMode: store.snapshotMode,
                    isDisabled: !hasSelection
                )

                CommandIconButton(
                    symbol: .delete,
                    isEnabled: store.canModifySelection,
                    tooltip: "Delete (⌘⌫)"
                ) {
                    store.deleteSelectedItems()
                }
            }

            toolbarDivider

            sortMenu
            viewMenu
            if store.activeTab.location == .home {
                filterMenu
            }
            toolbarDivider
            moreMenu
        }
    }

    private func newMenu(isEnabled: Bool) -> some View {
        CommandBarPopupButton(
            isEnabled: isEnabled,
            tooltip: "Create a new item in the current folder",
            menuBuilder: { buildNewNSMenu() }
        ) {
            menuLabel(.new, title: "New", width: 76)
                .opacity(isEnabled ? 1 : 0.4)
        }
    }

    private var sortMenu: some View {
        CommandBarPopupButton(
            isEnabled: store.activeTab.location.supportsFolderLayout,
            tooltip: "Sort and group items",
            menuBuilder: { buildSortNSMenu() }
        ) {
            menuLabel(.sort, title: "Sort", width: 76)
                .opacity(store.activeTab.location.supportsFolderLayout ? 1 : 0.4)
        }
    }

    private var viewMenu: some View {
        CommandBarPopupButton(
            isEnabled: true,
            tooltip: "Change layout and visibility options",
            menuBuilder: { buildViewNSMenu() }
        ) {
            menuLabel(.view, title: "View", width: 80)
        }
    }

    private var filterMenu: some View {
        let filter = store.homeFilter
        let title = filter == .all ? "Filter" : "Filter (\(filter.displayTitle))"
        return CommandBarPopupButton(
            isEnabled: true,
            tooltip: "Filter by file type (\(filter.displayTitle))",
            menuBuilder: { buildFilterNSMenu() }
        ) {
            menuLabel(.filter, title: title, width: 80)
                .padding(.horizontal, filter == .all ? 0 : 7)
                .background(
                    RoundedRectangle(cornerRadius: theme.cornerRadiusSmall)
                        .fill(filter == .all ? .clear : theme.palette.selectionFill)
                )
                .accessibilityValue(filter.displayTitle)
        }
    }

    private func menuLabel(_ symbol: CommandSymbol, title: String, width: CGFloat) -> some View {
        HStack(spacing: 7) {
            CommandIcon(symbol: symbol)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(theme.palette.textPrimary)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .regular))
                .foregroundStyle(theme.palette.textPrimary.opacity(0.8))
        }
        .frame(minWidth: width)
        .frame(height: 32)
        .contentShape(Rectangle())
    }

    // MARK: - ⋯ More Menu

    private var moreMenu: some View {
        CommandBarPopupButton(
            isEnabled: true,
            tooltip: "See more",
            menuBuilder: { buildMoreNSMenu() }
        ) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)
                .frame(width: 28, height: 32)
        }
    }

    // MARK: - NSMenu Builders

    func buildNewNSMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if store.activeTab.location.dockerLocation != nil {
            menu.addItem(dockerItem("Folder…", .createFolder, "folder.badge.plus"))
            menu.addItem(dockerItem("File…", .createFile, "doc.badge.plus"))
            return menu
        }
        menu.addItem(makeActionItem(title: "Folder", systemImage: "folder.badge.plus") {
            store.newFolder()
        })
        menu.addItem(.separator())
        menu.addItem(makeActionItem(title: "Text Document (.txt)", systemImage: "doc.plaintext") {
            store.newFile(named: "New Text Document", fileExtension: "txt")
        })
        menu.addItem(makeActionItem(title: "Markdown Document (.md)", systemImage: "doc.text") {
            store.newFile(named: "New Markdown Document", fileExtension: "md")
        })
        menu.addItem(makeActionItem(title: "JSON File (.json)", systemImage: "curlybraces") {
            store.newFile(named: "New JSON File", fileExtension: "json")
        })
        menu.addItem(makeActionItem(title: "Shell Script (.sh)", systemImage: "terminal") {
            store.newFile(named: "script", fileExtension: "sh")
        })
        menu.addItem(makeActionItem(title: "Rich Text Document (.rtf)", systemImage: "doc.richtext") {
            store.newFile(named: "New Rich Text Document", fileExtension: "rtf")
        })
        return menu
    }

    private func buildSortNSMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(title: "Sort by", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        for field in SortField.allCases {
            menu.addItem(makeActionItem(
                title: field.displayTitle,
                isChecked: store.activeTab.sortField == field
            ) {
                store.setSort(field: field)
            })
        }

        menu.addItem(.separator())

        menu.addItem(makeActionItem(
            title: "Ascending",
            isChecked: store.activeTab.sortOrder == .ascending
        ) {
            store.setSort(field: store.activeTab.sortField, order: .ascending)
        })
        menu.addItem(makeActionItem(
            title: "Descending",
            isChecked: store.activeTab.sortOrder == .descending
        ) {
            store.setSort(field: store.activeTab.sortField, order: .descending)
        })

        menu.addItem(.separator())

        let groupMenu = NSMenu()
        groupMenu.autoenablesItems = false
        for groupField in GroupByField.allCases {
            groupMenu.addItem(makeActionItem(
                title: groupField.displayTitle,
                isChecked: store.activeTab.groupBy == groupField
            ) {
                store.setGroupBy(groupField)
            })
        }
        let groupItem = NSMenuItem(title: "Group by", action: nil, keyEquivalent: "")
        groupItem.submenu = groupMenu
        menu.addItem(groupItem)

        return menu
    }

    func buildFilterNSMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for type in HomeFileTypeFilter.allCases {
            menu.addItem(makeActionItem(
                title: type.displayTitle,
                systemImage: type.iconSystemName,
                isChecked: store.homeFilter == type
            ) {
                store.setHomeFilter(type)
            })
        }
        return menu
    }

    func buildViewNSMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if store.activeTab.location.supportsFolderLayout {
            for mode in ViewMode.allCases {
                menu.addItem(makeActionItem(
                    title: mode.displayTitle,
                    systemImage: mode.iconSystemName,
                    isChecked: store.activeTab.viewMode == mode
                ) {
                    store.setViewMode(mode)
                })
            }
            menu.addItem(.separator())
        }

        menu.addItem(makeActionItem(
            title: "Details pane",
            systemImage: "sidebar.right",
            isChecked: store.settings.rightPaneMode == .details
        ) {
            store.setRightPaneMode(.details)
        })
        menu.addItem(makeActionItem(
            title: "Preview pane",
            systemImage: "rectangle.and.text.magnifyingglass",
            isChecked: store.settings.rightPaneMode == .preview
        ) {
            store.setRightPaneMode(.preview)
        })
        menu.addItem(.separator())

        let showMenu = NSMenu()
        showMenu.autoenablesItems = false
        showMenu.addItem(makeActionItem(
            title: "Navigation pane",
            isChecked: store.settings.showNavigationPane
        ) {
            store.toggleNavigationPane()
        })
        showMenu.addItem(makeActionItem(
            title: "Compact view",
            isChecked: store.settings.compactView
        ) {
            store.toggleCompactView()
        })
        showMenu.addItem(.separator())
        showMenu.addItem(makeActionItem(
            title: "Item check boxes",
            isChecked: store.settings.showCheckboxes
        ) {
            store.toggleCheckboxes()
        })
        showMenu.addItem(makeActionItem(
            title: "File name extensions",
            isChecked: store.settings.showFileExtensions
        ) {
            store.toggleFileExtensions()
        })
        showMenu.addItem(makeActionItem(
            title: "Hidden items",
            isChecked: store.settings.showHiddenFiles
        ) {
            store.toggleHiddenFiles()
        })

        let showItem = NSMenuItem(title: "Show", action: nil, keyEquivalent: "")
        showItem.submenu = showMenu
        menu.addItem(showItem)

        return menu
    }

    private func dockerItem(_ title: String, _ action: DockerAction, _ symbol: String) -> NSMenuItem {
        makeActionItem(title: title, systemImage: symbol, isEnabled: store.canRequestDocker(action)) {
            store.requestDocker(action)
        }
    }

    private func remoteMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let location = store.activeTab.location.dockerLocation, location.container != nil {
            menu.addItem(dockerItem("Edit text…", .edit, "pencil"))
            menu.addItem(dockerItem("Rename…", .rename, "rectangle.and.pencil.and.ellipsis"))
            menu.addItem(dockerItem("Move to…", .move, "folder"))
            menu.addItem(dockerItem("Copy to…", .copy, "doc.on.doc"))
            menu.addItem(dockerItem("Delete…", .delete, "trash"))
            menu.addItem(.separator())
            menu.addItem(dockerItem("Import from Mac…", .importItems, "square.and.arrow.down"))
            menu.addItem(dockerItem("Copy to Mac…", .export, "square.and.arrow.up"))
            let path = store.selectedDockerEntry.map { location.appending($0.name) } ?? location
            menu.addItem(makeActionItem(title: "Copy as path", systemImage: "link") { copyString(path.address) })
            menu.addItem(.separator())
        } else if store.activeTab.location == .tailscale {
            let peer = store.selectedPeer
            menu.addItem(makeActionItem(title: "Remote files…", systemImage: "folder.badge.gearshape",
                                        isEnabled: peer.map { store.canBrowseFiles(of: $0) } ?? false) {
                if let peer { store.browseFiles(of: peer) }
            })
            menu.addItem(makeActionItem(title: "Copy DNS name", isEnabled: peer?.dnsName != nil) {
                if let name = peer?.dnsName { copyString(name) }
            })
            menu.addItem(.separator())
        }
        menu.addItem(makeActionItem(title: "Options", systemImage: "slider.horizontal.3") { store.openSettings() })
        return menu
    }

    func buildMoreNSMenu() -> NSMenu {
        if store.activeTab.location.dockerLocation != nil || store.activeTab.location == .tailscale {
            return remoteMenu()
        }
        let selection = store.selectedItems
        let hasSelection = !selection.isEmpty
        let hasItems = !store.selectableURLs.isEmpty
        let canExtract = selection.count == 1 && selection.first?.kind == .archive
        let propertiesTarget = store.propertiesURL

        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(makeActionItem(
            title: store.undoDescription.map { "Undo \($0)" } ?? "Undo",
            isEnabled: store.canUndo
        ) {
            store.undo()
        })
        menu.addItem(makeActionItem(
            title: store.redoDescription.map { "Redo \($0)" } ?? "Redo",
            isEnabled: store.canRedo
        ) {
            store.redo()
        })
        menu.addItem(.separator())
        menu.addItem(makeActionItem(
            title: "Select all",
            isEnabled: hasItems
        ) {
            store.selectAll()
        })
        menu.addItem(makeActionItem(
            title: "Select none",
            isEnabled: hasSelection || !store.selectedThisPCItems.isEmpty
        ) {
            store.deselectAll()
        })
        menu.addItem(makeActionItem(
            title: "Invert selection",
            isEnabled: hasItems
        ) {
            store.invertSelection()
        })
        menu.addItem(.separator())
        let urls = selection.map(\.url)
        let formats = NSMenu()
        formats.autoenablesItems = false
        for format in ArchiveFormat.allCases {
            formats.addItem(makeActionItem(title: format.displayTitle) {
                store.compressItems(urls: urls, format: format)
            })
        }
        formats.addItem(.separator())
        formats.addItem(makeActionItem(title: "Additional options…") {
            store.showCompressionOptions(urls: urls)
        })
        let compress = NSMenuItem(title: "Compress to", action: nil, keyEquivalent: "")
        compress.image = NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil)
        compress.submenu = formats
        compress.isEnabled = hasSelection
        menu.addItem(compress)
        menu.addItem(makeActionItem(
            title: "Extract all",
            isEnabled: canExtract
        ) {
            if let archive = store.selectedItems.first {
                store.extractArchive(at: archive.url)
            }
        })
        menu.addItem(.separator())
        menu.addItem(makeActionItem(
            title: "Properties",
            isEnabled: propertiesTarget != nil
        ) {
            if let target = propertiesTarget {
                store.showProperties(for: target)
            }
        })
        menu.addItem(makeActionItem(title: "Options", systemImage: "slider.horizontal.3") {
            store.openSettings()
        })
        return menu
    }

    private func makeActionItem(
        title: String,
        systemImage: String? = nil,
        isChecked: Bool = false,
        isEnabled: Bool = true,
        action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let target = MenuClosureTarget(action: action)
        let item = NSMenuItem(title: title, action: #selector(MenuClosureTarget.invokeMenuCommand(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        item.isEnabled = isEnabled
        item.state = isChecked ? .on : .off
        if let systemImage {
            item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: title)
        }
        return item
    }

    private var detailsButton: some View {
        PaneTogglePillButton(isActive: store.settings.rightPaneMode == .details) {
            store.setRightPaneMode(.details)
        }
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(theme.palette.borderSubtle)
            .frame(width: 1, height: 32)
            .padding(.horizontal, 6)
    }
}

// MARK: - Native Popup Menu Button (preserves exact SwiftUI label + chevron.down)

@MainActor
private final class MenuClosureTarget: NSObject {
    let action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    // Avoid NSObject.perform(_:) which interprets the menu item as a selector.
    @objc func invokeMenuCommand(_ sender: NSMenuItem) {
        action()
    }
}

private struct CommandBarPopupButton<Label: View>: View {
    let isEnabled: Bool
    let tooltip: String
    let menuBuilder: () -> NSMenu
    @ViewBuilder let label: () -> Label

    @Environment(\.fluentTheme) private var theme
    @State private var isHovered = false
    @State private var anchorView: NSView?

    var body: some View {
        Button {
            guard isEnabled, let anchorView else { return }
            let menu = menuBuilder()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchorView.bounds.height + 4), in: anchorView)
        } label: {
            label()
                .fixedSize(horizontal: true, vertical: false)
                .background(
                    RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                        .fill(isEnabled && isHovered ? theme.palette.hoverFill : .clear)
                )
                .background(PopupAnchorView(anchorView: $anchorView))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(tooltip)
    }
}

private struct PopupAnchorView: NSViewRepresentable {
    @Binding var anchorView: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        Task { @MainActor in
            anchorView = view
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if anchorView !== nsView {
            Task { @MainActor in
                anchorView = nsView
            }
        }
    }
}

// MARK: - Command Bar Helpers

private struct CommandBarTextButton: View {
    let title: String
    let systemName: String
    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemName)
                    .font(.system(size: 12.5, weight: .medium))
                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isEnabled ? theme.palette.textPrimary : theme.palette.textSecondary.opacity(0.4))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                    .fill(isEnabled && isHovered ? theme.palette.hoverFill : .clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct PaneTogglePillButton: View {
    let isActive: Bool
    let action: () -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                CommandIcon(symbol: .details)
                Text("Details")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.palette.textPrimary)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                    .fill(isActive ? theme.palette.selectionFill : (isHovered ? theme.palette.hoverFill : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityValue(isActive ? "Shown" : "Hidden")
        .help("Toggle Details pane")
    }
}

struct CommandIconButton: View {
    let symbol: CommandSymbol
    let isEnabled: Bool
    let tooltip: String
    let action: () -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            CommandIcon(symbol: symbol)
                .opacity(isEnabled ? 1 : 0.36)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                        .fill(isEnabled && isHovered ? theme.palette.hoverFill : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .accessibilityLabel(tooltip)
        .help(tooltip)
    }
}

enum CommandSymbol {
    case new, cut, copy, paste, rename, share, delete, sort, view, filter, details
}

/// Two-color strokes on a 16-point grid. Keep pixel-aligned edges on both
/// standard and high-density displays, including when the toolbar is disabled.
private struct CommandIcon: View {
    let symbol: CommandSymbol
    @Environment(\.fluentTheme) private var theme

    var body: some View {
        let ink = theme.palette.textPrimary.opacity(0.9)
        let accent = theme.palette.accentBlue
        Canvas { context, _ in
            let stroke = StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
            func line(_ points: [(CGFloat, CGFloat)], _ color: Color = ink) {
                var path = Path()
                path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
                context.stroke(path, with: .color(color), style: stroke)
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color = ink) {
                let rect = CGRect(x: x, y: y, width: width, height: height)
                context.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(color), style: stroke)
            }
            func circle(_ x: CGFloat, _ y: CGFloat, _ diameter: CGFloat, _ color: Color) {
                let rect = CGRect(x: x, y: y, width: diameter, height: diameter)
                context.stroke(Path(ellipseIn: rect), with: .color(color), style: stroke)
            }

            switch symbol {
            case .new:
                circle(0.5, 0.5, 14, ink)
                line([(4.5, 7.5), (10.5, 7.5)], accent)
                line([(7.5, 4.5), (7.5, 10.5)], accent)
            case .cut:
                line([(1.5, 0.5), (10.5, 11)])
                line([(14.5, 0.5), (5.5, 11)])
                circle(1.5, 10.5, 5, accent)
                circle(9.5, 10.5, 5, accent)
            case .copy:
                box(5.5, 1.5, 9, 10)
                var path = Path()
                path.move(to: CGPoint(x: 2, y: 4.5))
                path.addQuadCurve(to: CGPoint(x: 1.5, y: 6.5), control: CGPoint(x: 1.5, y: 5))
                path.addLine(to: CGPoint(x: 1.5, y: 12))
                path.addQuadCurve(to: CGPoint(x: 4, y: 14.5), control: CGPoint(x: 1.5, y: 14.5))
                path.addLine(to: CGPoint(x: 10.5, y: 14.5))
                context.stroke(path, with: .color(accent), style: stroke)
            case .paste:
                box(4.5, 0.5, 6, 3)
                line([(3, 1.5), (1.5, 1.5), (1.5, 13.5), (4, 13.5)])
                line([(12, 1.5), (13.5, 1.5), (13.5, 4)])
                box(6.5, 5.5, 8, 10, accent)
            case .rename:
                box(0.5, 2.5, 15, 11)
                line([(3, 10.5), (5.5, 5.5), (8, 10.5)])
                line([(4.5, 9), (6.5, 9)])
                line([(10.5, 0.5), (10.5, 15.5)], accent)
                line([(9, 0.5), (12, 0.5)], accent)
                line([(9, 15.5), (12, 15.5)], accent)
            case .share:
                line([(5, 3.5), (1.5, 3.5), (1.5, 14.5), (12.5, 14.5), (12.5, 10.5)])
                line([(5, 9), (6.5, 5.5), (10.5, 4), (10.5, 1), (15, 5), (10.5, 9), (10.5, 6.5), (7.5, 7), (5, 9)], accent)
            case .delete:
                line([(1, 3.5), (15, 3.5)])
                line([(5.5, 2), (5.5, 0.5), (10.5, 0.5), (10.5, 2)])
                line([(2.5, 4), (3.5, 14.5), (12.5, 14.5), (13.5, 4)])
                line([(6.5, 6.5), (6.5, 11.5)])
                line([(9.5, 6.5), (9.5, 11.5)])
            case .sort:
                line([(4.5, 2.5), (4.5, 13.5)])
                line([(1, 6), (4.5, 2.5), (8, 6)])
                line([(11.5, 2.5), (11.5, 13.5)], accent)
                line([(8, 10), (11.5, 13.5), (15, 10)], accent)
            case .view:
                box(1.5, 2.5, 13, 9)
                line([(3.5, 13.5), (12.5, 13.5)])
            case .filter:
                line([(1, 3), (15, 3)])
                line([(3.5, 8), (12.5, 8)])
                line([(6, 13), (10, 13)], accent)
            case .details:
                box(0.5, 2.5, 15, 11)
                line([(9.5, 3), (9.5, 13)], accent)
                for y: CGFloat in [5.5, 8.5, 11.5] {
                    line([(11.5, y), (13.5, y)], accent)
                }
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}
