import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

public struct IconGridViews: View {
    public let store: ExplorerStore
    public let onFocusCanvas: () -> Void
    private let onListRowCountChange: (Int) -> Void
    public let onColumnCountChange: (Int) -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var collapsedSectionIDs: Set<String> = []
    @State private var hoveredURL: URL?
    @State private var dropTargetedURL: URL?

    public init(
        store: ExplorerStore,
        onFocusCanvas: @escaping () -> Void = {},
        onListRowCountChange: @escaping (Int) -> Void = { _ in },
        onColumnCountChange: @escaping (Int) -> Void = { _ in }
    ) {
        self.store = store
        self.onFocusCanvas = onFocusCanvas
        self.onListRowCountChange = onListRowCountChange
        self.onColumnCountChange = onColumnCountChange
    }

    private var viewMode: ViewMode {
        store.activeTab.viewMode
    }

    private var gridInsets: EdgeInsets {
        if viewMode == .extraLargeIcons || viewMode == .largeIcons {
            return EdgeInsets(top: 6, leading: 15, bottom: 6, trailing: 8)
        }
        return EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
    }

    private var compactRowHeight: CGFloat { store.settings.compactView ? 22 : 28 }

    public var body: some View {
        GeometryReader { geo in
            let availableWidth = max(120, geo.size.width - gridInsets.leading - gridInsets.trailing)
            let columnCount = computedColumnCount(for: availableWidth)
            let isList = viewMode == .list
            let availableHeight = geo.size.height - gridInsets.top - gridInsets.bottom
            let rows = max(1, Int(availableHeight / compactRowHeight))

            ScrollViewReader { proxy in
                ScrollView(isList ? .horizontal : .vertical) {
                    if isList {
                        listColumns(rows: rows, width: min(availableWidth, 220))
                            .padding(gridInsets)
                            .frame(minHeight: geo.size.height, alignment: .topLeading)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if store.groupedSections.isEmpty {
                                itemsContainer(items: store.currentItems, availableWidth: availableWidth)
                            } else {
                                ForEach(store.groupedSections) { section in
                                    sectionHeader(section)
                                    if !collapsedSectionIDs.contains(section.id) {
                                        itemsContainer(items: section.items, availableWidth: availableWidth)
                                    }
                                }
                            }
                        }
                        .padding(gridInsets)
                        .frame(width: geo.size.width, alignment: .topLeading)
                    }
                }
                // Rebuild lazy tracks when switching modes. A URL may be
                // identical in Tiles and Small icons but have different bounds.
                .id(viewMode)
                .onChange(of: store.activeTab.anchorURL) { _, newAnchor in
                    if let newAnchor {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(newAnchor)
                        }
                    }
                }
                .onChange(of: viewMode, initial: true) { _, _ in
                    if let anchor = store.activeTab.anchorURL {
                        proxy.scrollTo(anchor)
                    }
                }
            }
            .onChange(of: columnCount, initial: true) { _, count in
                onColumnCountChange(count)
            }
            .onChange(of: isList ? rows : 1, initial: true) { _, count in
                onListRowCountChange(count)
            }
        }
        .background(theme.palette.contentCanvas)
    }

    private func sectionHeader(_ section: ExplorerSection) -> some View {
        let collapsed = collapsedSectionIDs.contains(section.id)
        return Win11SectionHeader(title: section.title, count: section.items.count, isCollapsed: collapsed) {
            if collapsed { collapsedSectionIDs.remove(section.id) }
            else { collapsedSectionIDs.insert(section.id) }
        }
    }

    // List fills each column from top to bottom. Small icons uses the same
    // compact cell but fills rows left to right and scrolls vertically.
    private func listColumns(rows: Int, width: CGFloat) -> some View {
        let tracks = Array(repeating: GridItem(.fixed(compactRowHeight), spacing: 0), count: rows)
        return LazyHGrid(rows: tracks, alignment: .top, spacing: 8) {
            if store.groupedSections.isEmpty {
                ForEach(store.currentItems) { item in
                    listCompactCell(item).frame(width: width).id(item.url)
                }
            } else {
                ForEach(store.groupedSections) { section in
                    Section {
                        if !collapsedSectionIDs.contains(section.id) {
                            ForEach(section.items) { item in
                                listCompactCell(item).frame(width: width).id(item.url)
                            }
                        }
                    } header: {
                        sectionHeader(section)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func itemsContainer(items: [FileItem], availableWidth: CGFloat) -> some View {
        switch viewMode {
        case .content:
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    contentRow(item, showMetadata: availableWidth >= 420)
                        .id(item.url)
                }
            }

        case .smallIcons, .tiles:
            let isTile = viewMode == .tiles
            let count = computedColumnCount(for: availableWidth)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
            LazyVGrid(columns: columns, alignment: .leading, spacing: isTile ? 4 : 0) {
                ForEach(items) { item in
                    if isTile {
                        tileCell(item).id(item.url)
                    } else {
                        listCompactCell(item).id(item.url)
                    }
                }
            }

        case .extraLargeIcons, .largeIcons, .mediumIcons:
            let spec = iconSpec(availableWidth: availableWidth)
            let columns = Array(repeating: GridItem(.fixed(spec.cellWidth), spacing: spec.spacing, alignment: .top),
                                count: computedColumnCount(for: availableWidth))
            LazyVGrid(columns: columns, alignment: .leading, spacing: spec.isLarge ? 1 : spec.spacing) {
                ForEach(items) { item in
                    iconGridCell(item, spec: spec)
                        .id(item.url)
                }
            }

        case .list, .details:
            EmptyView() // List has a horizontal scroll axis. Details has its own table.
        }
    }

    private struct IconLayoutSpec {
        let cellWidth: CGFloat
        let iconSize: CGFloat
        let spacing: CGFloat = 8
        var isLarge: Bool { iconSize >= 96 }
    }

    private func iconSpec(availableWidth: CGFloat) -> IconLayoutSpec {
        let size: CGFloat = switch viewMode {
        case .extraLargeIcons: 256
        case .largeIcons: 96
        default: 48
        }
        // A narrow split pane can be smaller than an extra large thumbnail.
        let width = min(availableWidth, max(92, size + 24))
        return IconLayoutSpec(cellWidth: width, iconSize: min(size, width - 16))
    }

    private func computedColumnCount(for availableWidth: CGFloat) -> Int {
        switch viewMode {
        case .list, .content, .details:
            return 1
        case .tiles:
            return max(1, Int((availableWidth + 8) / 248))
        case .smallIcons:
            return max(1, Int((availableWidth + 8) / 208))
        case .extraLargeIcons, .largeIcons, .mediumIcons:
            let spec = iconSpec(availableWidth: availableWidth)
            return max(1, Int((availableWidth + spec.spacing) / (spec.cellWidth + spec.spacing)))
        }
    }

    // MARK: - Cell Views

    private func iconGridCell(_ item: FileItem, spec: IconLayoutSpec) -> some View {
        let isSelected = store.activeTab.selectedURLs.contains(item.url)
        let isHovered = hoveredURL == item.url
        let isDropTargeted = dropTargetedURL == item.url
        let isCut = ExplorerViewFormatting.isCut(item, in: store)
        let isRenaming = store.inlineRenamingURL == item.url
        let neutralSelection = spec.isLarge && theme.isDark && isSelected && !isDropTargeted
        let shape = RoundedRectangle(cornerRadius: spec.isLarge ? 0 : theme.cornerRadiusMedium, style: .continuous)

        return ZStack(alignment: .topLeading) {
            VStack(spacing: 8) {
                FileThumbnailView(item: item, size: spec.iconSize)
                    .frame(height: spec.iconSize)

                if isRenaming {
                    InlineRenameField(
                        item: item,
                        font: .systemFont(ofSize: 12),
                        alignment: .center,
                        onCommit: { newName in
                            store.commitInlineRename(for: item.url, newName: newName)
                        },
                        onCancel: {
                            store.cancelInlineRename()
                        }
                    )
                    .frame(height: 22)
                } else {
                    Text(ExplorerViewFormatting.displayName(for: item, showExtensions: store.settings.showFileExtensions))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.palette.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, spec.isLarge ? 3 : 8)
            .frame(width: spec.cellWidth)
            .frame(minHeight: spec.isLarge ? spec.iconSize + 30 : nil, alignment: .top)

            if store.settings.showCheckboxes && (isHovered || isSelected) {
                FluentCheckbox(isChecked: isSelected) {
                    onFocusCanvas()
                    store.selectItem(url: item.url, toggling: true)
                }
                .padding(6)
            }
        }
        .background(shape.fill(neutralSelection
            ? Color.white.opacity(isHovered ? 0.27 : 0.23)
            : cellBackground(isSelected: isSelected, isHovered: isHovered, isDropTargeted: isDropTargeted)))
        .overlay(shape.strokeBorder(neutralSelection
            ? Color.white.opacity(0.70)
            : cellBorder(isSelected: isSelected, isDropTargeted: isDropTargeted), lineWidth: isDropTargeted ? 1.5 : 1))
        .opacity(isCut ? 0.5 : 1.0)
        .modifier(
            GridItemModifier(
                item: item,
                store: store,
                isRenaming: isRenaming,
                onHoverChange: { hoveredURL = $0 ? item.url : nil },
                dropTargetedURL: $dropTargetedURL,
                onFocusCanvas: onFocusCanvas
            )
        )
    }

    private func listCompactCell(_ item: FileItem) -> some View {
        let isSelected = store.activeTab.selectedURLs.contains(item.url)
        let isHovered = hoveredURL == item.url
        let isDropTargeted = dropTargetedURL == item.url
        let isCut = ExplorerViewFormatting.isCut(item, in: store)
        let isRenaming = store.inlineRenamingURL == item.url

        return HStack(spacing: 8) {
            if store.settings.showCheckboxes {
                FluentCheckbox(isChecked: isSelected) {
                    onFocusCanvas()
                    store.selectItem(url: item.url, toggling: true)
                }
            }

            FluentIconView(kind: .forItem(item), size: 16, isCut: isCut, isSymlink: item.isSymlink)

            if isRenaming {
                InlineRenameField(
                    item: item,
                    onCommit: { store.commitInlineRename(for: item.url, newName: $0) },
                    onCancel: { store.cancelInlineRename() }
                )
                .frame(height: 20)
            } else {
                Text(ExplorerViewFormatting.displayName(for: item, showExtensions: store.settings.showFileExtensions))
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: compactRowHeight)
        .background(
            RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                .fill(cellBackground(isSelected: isSelected, isHovered: isHovered, isDropTargeted: isDropTargeted))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                .stroke(cellBorder(isSelected: isSelected, isDropTargeted: isDropTargeted), lineWidth: isDropTargeted ? 1.5 : 1)
        )
        .opacity(isCut ? 0.5 : 1.0)
        .modifier(
            GridItemModifier(
                item: item,
                store: store,
                isRenaming: isRenaming,
                onHoverChange: { hoveredURL = $0 ? item.url : nil },
                dropTargetedURL: $dropTargetedURL,
                onFocusCanvas: onFocusCanvas
            )
        )
    }

    private func tileCell(_ item: FileItem) -> some View {
        let isSelected = store.activeTab.selectedURLs.contains(item.url)
        let isHovered = hoveredURL == item.url
        let isDropTargeted = dropTargetedURL == item.url
        let isCut = ExplorerViewFormatting.isCut(item, in: store)
        let isRenaming = store.inlineRenamingURL == item.url

        return HStack(spacing: 10) {
            if store.settings.showCheckboxes {
                FluentCheckbox(isChecked: isSelected) {
                    onFocusCanvas()
                    store.selectItem(url: item.url, toggling: true)
                }
            }

            FileThumbnailView(item: item, size: 48, isCut: isCut)

            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    InlineRenameField(
                        item: item,
                        onCommit: { store.commitInlineRename(for: item.url, newName: $0) },
                        onCancel: { store.cancelInlineRename() }
                    )
                    .frame(height: 22)
                } else {
                    Text(ExplorerViewFormatting.displayName(for: item, showExtensions: store.settings.showFileExtensions))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(1)
                }

                Text(item.typeDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)

                if !item.isDirectory {
                    Text(ExplorerViewFormatting.formattedSize(item.size))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, store.settings.compactView ? 4 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                .fill(cellBackground(isSelected: isSelected, isHovered: isHovered, isDropTargeted: isDropTargeted))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                .stroke(cellBorder(isSelected: isSelected, isDropTargeted: isDropTargeted), lineWidth: isDropTargeted ? 1.5 : 1)
        )
        .opacity(isCut ? 0.5 : 1.0)
        .modifier(
            GridItemModifier(
                item: item,
                store: store,
                isRenaming: isRenaming,
                onHoverChange: { hoveredURL = $0 ? item.url : nil },
                dropTargetedURL: $dropTargetedURL,
                onFocusCanvas: onFocusCanvas
            )
        )
    }

    private func contentRow(_ item: FileItem, showMetadata: Bool) -> some View {
        let isSelected = store.activeTab.selectedURLs.contains(item.url)
        let isHovered = hoveredURL == item.url
        let isDropTargeted = dropTargetedURL == item.url
        let isCut = ExplorerViewFormatting.isCut(item, in: store)
        let isRenaming = store.inlineRenamingURL == item.url

        return HStack(spacing: 12) {
            if store.settings.showCheckboxes {
                FluentCheckbox(isChecked: isSelected) {
                    onFocusCanvas()
                    store.selectItem(url: item.url, toggling: true)
                }
            }

            FileThumbnailView(item: item, size: 36, isCut: isCut)

            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    InlineRenameField(
                        item: item,
                        onCommit: { store.commitInlineRename(for: item.url, newName: $0) },
                        onCancel: { store.cancelInlineRename() }
                    )
                    .frame(height: 22)
                } else {
                    Text(ExplorerViewFormatting.displayName(for: item, showExtensions: store.settings.showFileExtensions))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(1)
                }

                Text("Type: \(item.typeDescription)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showMetadata {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Date modified: \(ExplorerViewFormatting.formattedDate(item.dateModified))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)

                    Text(item.isDirectory ? (item.childCount.map { "\($0) items" } ?? "") : "Size: \(ExplorerViewFormatting.formattedSize(item.size))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)
                }
                .frame(width: 210, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: store.settings.compactView ? 48 : 60)
        .background(
            RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                .fill(cellBackground(isSelected: isSelected, isHovered: isHovered, isDropTargeted: isDropTargeted))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                .stroke(cellBorder(isSelected: isSelected, isDropTargeted: isDropTargeted), lineWidth: isDropTargeted ? 1.5 : 1)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.palette.borderSubtle.opacity(0.6))
                .frame(height: 1)
                .padding(.horizontal, 12)
        }
        .opacity(isCut ? 0.5 : 1.0)
        .modifier(
            GridItemModifier(
                item: item,
                store: store,
                isRenaming: isRenaming,
                onHoverChange: { hoveredURL = $0 ? item.url : nil },
                dropTargetedURL: $dropTargetedURL,
                onFocusCanvas: onFocusCanvas
            )
        )
    }

    private func cellBackground(isSelected: Bool, isHovered: Bool, isDropTargeted: Bool) -> Color {
        if isDropTargeted {
            return theme.palette.accentBlue.opacity(0.22)
        }
        if isSelected {
            return theme.palette.selectionFill
        }
        if isHovered {
            return theme.palette.hoverFill
        }
        return .clear
    }

    private func cellBorder(isSelected: Bool, isDropTargeted: Bool) -> Color {
        if isDropTargeted {
            return theme.palette.accentBlue
        }
        if isSelected {
            return theme.palette.accentBlue.opacity(0.45)
        }
        return .clear
    }
}

private struct GridItemModifier: ViewModifier {
    let item: FileItem
    let store: ExplorerStore
    let isRenaming: Bool
    let onHoverChange: (Bool) -> Void
    @Binding var dropTargetedURL: URL?
    let onFocusCanvas: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .reportItemFrame(url: item.url)
            .onHover(perform: onHoverChange)
            .onTapGesture {
                if !isRenaming {
                    ItemInteractionHandler.handleTap(item: item, store: store, onFocusCanvas: onFocusCanvas)
                }
            }
            .onDrag {
                NSItemProvider(object: item.url as NSURL)
            }
            .onDrop(
                of: [.fileURL],
                isTargeted: Binding(
                    get: { dropTargetedURL == item.url },
                    set: { targeted in
                        if item.isDirectory && !item.isPackage {
                            dropTargetedURL = targeted ? item.url : (dropTargetedURL == item.url ? nil : dropTargetedURL)
                        }
                    }
                )
            ) { providers in
                guard item.isDirectory && !item.isPackage else { return false }
                return ExplorerDropHelper.handleDrop(providers: providers, into: item.url, store: store)
            }
    }
}
