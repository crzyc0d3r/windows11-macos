import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

// A favorite can also have a row in Recent. Use both frames independently
// for hit testing while retaining a single URL in Explorer's selection.
struct HomeCell: Hashable {
    enum Section { case quickAccess, favorites, recent }
    let section: Section
    let url: URL
}

public struct HomeView: View {
    public let store: ExplorerStore

    @Environment(\.fluentTheme) private var theme
    @State private var paneWidth: CGFloat = 0
    @State private var isQuickAccessCollapsed = false
    @State private var isFavoritesCollapsed = false
    @State private var isRecentCollapsed = false
    @State private var hoveredPinnedID: UUID?
    @State private var hoveredFavoriteURL: URL?
    @State private var hoveredRecentID: UUID?

    private let onFocusCanvas: () -> Void
    private let canvas = "HomeCanvasSpace"
    @State private var frames: [HomeCell: CGRect] = [:]
    @State private var marqueeRect: CGRect?
    @State private var selectedCells: Set<HomeCell>?

    public init(store: ExplorerStore, onFocusCanvas: @escaping () -> Void = {}) {
        self.store = store
        self.onFocusCanvas = onFocusCanvas
    }

    private var quickAccessColumns: [GridItem] {
        [GridItem(.adaptive(minimum: min(185, max(96, paneWidth - 64)), maximum: 240), spacing: 12)]
    }

    private var favoriteColumns: [GridItem] {
        [GridItem(.adaptive(minimum: min(220, max(96, paneWidth - 64)), maximum: 280), spacing: 12)]
    }

    public var body: some View {
        let favorites = store.homeFavorites
        let recents = store.homeRecents
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Quick access
                VStack(alignment: .leading, spacing: 10) {
                    Win11SectionHeader(
                        title: "Quick access",
                        count: store.pinnedFolders.count,
                        isCollapsed: isQuickAccessCollapsed
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isQuickAccessCollapsed.toggle()
                        }
                    }

                    if !isQuickAccessCollapsed {
                        if store.pinnedFolders.isEmpty {
                            emptyRow("No pinned folders yet. Right-click any folder to pin it to Quick access.")
                        } else {
                            LazyVGrid(columns: quickAccessColumns, spacing: 10) {
                                ForEach(store.pinnedFolders) { folder in
                                    quickAccessCard(folder)
                                }
                            }
                            .padding(.horizontal, 6)
                        }
                    }
                }

                // Favorites
                VStack(alignment: .leading, spacing: 10) {
                    Win11SectionHeader(
                        title: "Favorites",
                        count: favorites.count,
                        isCollapsed: isFavoritesCollapsed
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isFavoritesCollapsed.toggle()
                        }
                    }

                    if !isFavoritesCollapsed {
                        if favorites.isEmpty {
                            emptyRow(store.homeFilter == .all
                                ? "No favorite files yet. Mark frequently used files as Favorites to see them here."
                                : "No favorites match this file type.")
                        } else {
                            LazyVGrid(columns: favoriteColumns, spacing: 10) {
                                ForEach(favorites) { item in
                                    favoriteCard(item)
                                }
                            }
                            .padding(.horizontal, 6)
                        }
                    }
                }

                // Recent
                VStack(alignment: .leading, spacing: 8) {
                    Win11SectionHeader(
                        title: "Recent",
                        count: recents.count,
                        isCollapsed: isRecentCollapsed
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isRecentCollapsed.toggle()
                        }
                    }

                    if !isRecentCollapsed {
                        if recents.isEmpty {
                            emptyRow(store.homeFilter == .all
                                ? "Recent files will appear here as you open documents and folders."
                                : "No recent files match this file type.")
                        } else {
                            recentTable(recents)
                                .padding(.horizontal, 6)
                        }
                    }
                }
            }
            .padding(20)
            // Don't wait for a pending double-click on an adjacent card.
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture { clearSelection() }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
        .background(theme.palette.contentCanvas)
        .coordinateSpace(name: canvas)
        .onPreferenceChange(CanvasItemFrames<HomeCell>.self) { value in
            frames = value
            if let marqueeRect { selectIntersecting(marqueeRect, in: value) }
        }
        .contentShape(Rectangle())
        .onTapGesture { clearSelection() }
        .gesture(marquee)
        .overlay(alignment: .topLeading) {
            if let marqueeRect { SelectionMarquee(rect: marqueeRect) }
        }
        .clipped()
        .onCanvasRightClick {
            clearSelection()
            store.showContextMenu(for: .background(.home))
        }
        .onChange(of: store.activeTabID) {
            selectedCells = nil
            marqueeRect = nil
        }
        .onChange(of: store.activeTab.selectedURLs) { _, urls in
            // Keyboard and menu commands operate on URLs, not individual cells.
            if let selectedCells, Set(selectedCells.map(\.url)) != urls {
                self.selectedCells = nil
            }
        }
    }

    private func clearSelection() {
        onFocusCanvas()
        selectedCells = nil
        store.deselectAll()
    }

    private var marquee: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(canvas))
            .onChanged { value in
                if marqueeRect == nil { onFocusCanvas() }
                let rect = CGRect(origin: value.startLocation, size: value.translation).standardized
                marqueeRect = rect
                selectIntersecting(rect, in: frames)
            }
            .onEnded { value in
                let rect = CGRect(origin: value.startLocation, size: value.translation).standardized
                selectIntersecting(rect, in: frames)
                marqueeRect = nil
            }
    }

    private func selectIntersecting(_ rect: CGRect, in frames: [HomeCell: CGRect]) {
        // Always derive a fresh set. Reversing direction must drop cells
        // outside the rectangle even when the drag crossed several sections.
        let hits = Set(frames.compactMap { cell, frame in
            !rect.isEmpty && frame.intersects(rect) ? cell : nil
        })
        if hits != selectedCells { selectedCells = hits }
        let urls = Set(hits.map(\.url))
        if urls != store.activeTab.selectedURLs { store.setSelection(urls) }
    }

    private func isSelected(_ cell: HomeCell) -> Bool {
        store.activeTab.selectedURLs.contains(cell.url) && (selectedCells?.contains(cell) ?? true)
    }

    @ViewBuilder
    private func checkbox(for cell: HomeCell) -> some View {
        if store.settings.showCheckboxes {
            FluentCheckbox(isChecked: isSelected(cell)) {
                onFocusCanvas()
                selectedCells = nil
                store.selectItem(url: cell.url, toggling: true)
            }
        }
    }

    private func selectable(_ cell: HomeCell, item: FileItem, @ViewBuilder content: () -> some View) -> some View {
        content()
            .contentShape(Rectangle())
            .reportItemFrame(id: cell, in: canvas)
            .onTapGesture {
                guard store.activeTab.location == .home else { return }
                let flags = NSEvent.modifierFlags
                selectedCells = flags.contains(.command) || flags.contains(.shift) ? nil : [cell]
                ItemInteractionHandler.handleTap(item: item, store: store, clickCount: 1, onFocusCanvas: onFocusCanvas)
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                let flags = NSEvent.modifierFlags
                guard store.activeTab.location == .home, !store.settings.singleClickToOpen,
                      !flags.contains(.command), !flags.contains(.shift) else { return }
                store.openItem(item)
            })
            .accessibilityAddTraits(isSelected(cell) ? .isSelected : [])
            .overlay {
                RightClickHandlerOverlay {
                    if !isSelected(cell) {
                        store.selectItem(url: cell.url)
                        selectedCells = [cell]
                    }
                    if cell.section == .quickAccess && store.selectedItems.count == 1 {
                        onFocusCanvas()
                        store.showContextMenu(for: .sidebarItem(cell.url))
                    } else {
                        ItemInteractionHandler.handleRightClick(item: item, store: store, onFocusCanvas: onFocusCanvas)
                    }
                }
            }
    }

    private func quickAccessCard(_ folder: PinnedFolder) -> some View {
        let isHovered = hoveredPinnedID == folder.id
        let cell = HomeCell(section: .quickAccess, url: folder.url)
        let isSelected = isSelected(cell)
        return selectable(cell, item: folder.homeItem) {
            HStack(spacing: 12) {
                checkbox(for: cell)
                FluentIconView(
                    kind: ExplorerViewFormatting.iconKind(for: folder),
                    size: 34
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(folder.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.palette.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.palette.accentBlue)
                            .rotationEffect(.degrees(35))
                    }
                    Text(folder.url.path)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                    .fill(isSelected ? theme.palette.selectionFill : (isHovered ? theme.palette.hoverFill : theme.palette.cardSurface))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                    .stroke(isSelected ? theme.palette.accentBlue.opacity(0.6) : theme.palette.borderSubtle, lineWidth: 1)
            )
            .onHover { hoveredPinnedID = $0 ? folder.id : nil }
        }
    }

    private func favoriteCard(_ item: FileItem) -> some View {
        let isHovered = hoveredFavoriteURL == item.url
        let cell = HomeCell(section: .favorites, url: item.url)
        let isSelected = isSelected(cell)
        return selectable(cell, item: item) {
            HStack(spacing: 10) {
                checkbox(for: cell)
                FileThumbnailView(item: item, size: 32, isCut: ExplorerViewFormatting.isCut(item, in: store))

                VStack(alignment: .leading, spacing: 2) {
                    Text(ExplorerViewFormatting.displayName(for: item, showExtensions: store.settings.showFileExtensions))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(1)
                    Text(item.url.deletingLastPathComponent().lastPathComponent)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    store.removeFavorite(url: item.url)
                } label: {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.93, green: 0.68, blue: 0.14))
                }
                .buttonStyle(.plain)
                .help("Remove from Favorites")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                    .fill(isSelected ? theme.palette.selectionFill : (isHovered ? theme.palette.hoverFill : theme.palette.cardSurface))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                    .stroke(isSelected ? theme.palette.accentBlue.opacity(0.6) : theme.palette.borderSubtle, lineWidth: 1)
            )
            .onHover { hoveredFavoriteURL = $0 ? item.url : nil }
        }
    }

    private func recentTable(_ recents: [RecentFileEntry]) -> some View {
        VStack(spacing: 0) {
            // Table header
            HStack(spacing: 12) {
                if store.settings.showCheckboxes { Color.clear.frame(width: 16, height: 1) }
                Text("Name")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if paneWidth >= 430 {
                    Text("Date accessed").frame(width: 150, alignment: .leading)
                }
                if paneWidth >= 710 {
                    Text("Location").frame(width: 220, alignment: .leading)
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(theme.palette.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Divider()

            ForEach(recents) { entry in
                let isHovered = hoveredRecentID == entry.id
                let cell = HomeCell(section: .recent, url: entry.url)
                let item = entry.homeItem
                let isSelected = isSelected(cell)
                selectable(cell, item: item) {
                    HStack(spacing: 12) {
                        checkbox(for: cell)
                        HStack(spacing: 8) {
                            FluentIconView(kind: .fileKind(entry.kind), size: 18)
                            Text(ExplorerViewFormatting.displayName(for: item, showExtensions: store.settings.showFileExtensions))
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.palette.textPrimary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if paneWidth >= 430 {
                            Text(ExplorerViewFormatting.formattedDate(entry.accessedAt))
                                .font(.system(size: 12))
                                .foregroundStyle(theme.palette.textSecondary)
                                .frame(width: 150, alignment: .leading)
                        }
                        if paneWidth >= 710 {
                            Text(entry.url.deletingLastPathComponent().path)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.palette.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(width: 220, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: store.settings.compactView ? 26 : 32)
                    .background(
                        RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                            .fill(isSelected ? theme.palette.selectionFill : (isHovered ? theme.palette.hoverFill : .clear))
                    )
                    .onHover { hoveredRecentID = $0 ? entry.id : nil }
                }
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                .fill(theme.palette.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.cornerRadiusMedium, style: .continuous)
                .stroke(theme.palette.borderSubtle, lineWidth: 1)
        )
    }

    private func emptyRow(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 12.5))
            .foregroundStyle(theme.palette.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }
}
