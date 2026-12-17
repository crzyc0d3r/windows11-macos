import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI
import Win11ShellUI

/// Explorer tabs and caption controls share a single 40-point row.
struct TabBarView: View {
    let store: ExplorerStore
    var onMoveTabToNewWindow: ((ExplorerTab) -> Void)?

    @Environment(\.fluentTheme) private var theme
    @Environment(ExplorerWorkspace.self) private var workspace
    @StateObject private var controls = ExplorerWindowControls()
    @State private var overMaximize = false
    @State private var overLayouts = false
    @State private var showsLayouts = false

    private let tabBarHeight: CGFloat = 40

    var body: some View {
        ZStack(alignment: .bottom) {
            MicaBackground(variant: .micaAlt)
            HStack(alignment: .top, spacing: 0) {
                if workspace.isSplit {
                    Button(action: workspace.mergeAll) {
                        Label("Merge tabs", systemImage: "rectangle.on.rectangle")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(theme.palette.hoverFill, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .disabled(!workspace.canMergeAll)
                    .padding(.leading, 8)
                    .frame(height: tabBarHeight)
                    .help("Move all tabs into one group")
                } else {
                    ExplorerPaneTabs(store: store, onMoveTabToNewWindow: onMoveTabToNewWindow,
                                     closeWindow: controls.close)
                        .frame(maxWidth: CGFloat(store.tabs.count) * 240 + 52)
                        .layoutPriority(1)
                }

                WindowDragArea(controls: controls)
                    .frame(minWidth: 32, maxWidth: .infinity)
                    .frame(height: tabBarHeight)
                    .overlay {
                        if workspace.isSplit {
                            Text(workspace.focused.activeTab.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.palette.textPrimary)
                                .lineLimit(1)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay { ExplorerTabTarget(store: store) }

                HStack(spacing: 0) {
                    ExplorerCaptionButton(action: controls.minimize, kind: .minimize)
                    ExplorerCaptionButton(action: {
                        showsLayouts = false
                        controls.toggleMaximize()
                    }, kind: controls.isMaximized ? .restore : .maximize)
                    .onHover { overMaximize = $0 }
                    ExplorerCaptionButton(action: controls.close, kind: .close)
                }
                .fixedSize()
            }
        }
        .background(WindowConfigurator(store: store, controls: controls).frame(width: 0, height: 0))
        .frame(height: tabBarHeight)
        .overlay(alignment: .topTrailing) {
            if showsLayouts {
                SnapLayoutsPopoverView(onSelect: { zone in
                    showsLayouts = false
                    controls.snap(to: zone)
                }, onHoverInside: { overLayouts = $0 })
                .fixedSize()
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .offset(x: -46, y: 34)
                .onDisappear { overLayouts = false }
            }
        }
        .task(id: overMaximize || overLayouts) {
            let shouldShow = overMaximize || overLayouts
            guard shouldShow != showsLayouts else { return }
            // Give the pointer time to cross from the button into the picker.
            do { try await Task.sleep(for: .milliseconds(shouldShow ? 320 : 350)) }
            catch { return }
            showsLayouts = shouldShow && controls.window?.attachedSheet == nil
                && controls.window?.styleMask.contains(.fullScreen) == false
        }
    }
}

/// A group owns its own tab selection and scrolling. Window controls stay in
/// the shared title row even when several groups are visible.
struct ExplorerPaneTabs: View {
    let store: ExplorerStore
    var onMoveTabToNewWindow: ((ExplorerTab) -> Void)?
    var closeWindow: (() -> Void)? = nil

    @Environment(ExplorerWorkspace.self) private var workspace
    @Environment(\.fluentTheme) private var theme
    @State private var hoveredTabID: UUID?
    @State private var isAddButtonHovered = false

    var body: some View {
        GeometryReader { proxy in
            // Keep + reachable even when the tabs have to scroll horizontally.
            let available = max(0, proxy.size.width - 52)
            let count = CGFloat(max(store.tabs.count, 1))
            let width = workspace.isSplit ? min(240, max(104, (available / count).rounded(.down))) : 240
            HStack(alignment: .bottom, spacing: 0) {
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .bottom, spacing: 0) {
                            ForEach(Array(store.tabs.enumerated()), id: \.element.id) { index, tab in
                                tabItem(tab, at: index, width: width)
                                    .id(tab.id)
                            }
                        }
                        .frame(height: 40, alignment: .bottom)
                    }
                    .frame(width: min(available, width * count) + 16)
                    .onChange(of: store.activeTabID, initial: true) { _, id in
                        reader.scrollTo(id)
                    }
                }

                addTabButton
                    .padding(.bottom, 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .contentShape(Rectangle())
                    .overlay { ExplorerTabTarget(store: store) }
            }
        }
        .frame(height: 40)
        .background(workspace.isSplit ? theme.palette.micaAlt : .clear)
    }

    private func tabItem(_ tab: ExplorerTab, at index: Int, width: CGFloat) -> some View {
        let isActive = tab.id == store.activeTabID
        let isHovered = hoveredTabID == tab.id
        let nextID = index + 1 < store.tabs.count ? store.tabs[index + 1].id : nil
        let trailing: CGFloat = nextID == nil ? 8 : 0
        return TabItemView(
            store: store,
            tab: tab,
            index: index,
            width: width,
            isActive: isActive,
            isHovered: isHovered,
            showTrailingSeparator: !isActive && !isHovered && nextID != nil
                && nextID != store.activeTabID && nextID != hoveredTabID,
            iconKind: tabIcon(for: tab),
            onClose: {
                if !workspace.closeTab(tab.id) { closeWindow?() }
            },
            onMoveToNewWindow: onMoveTabToNewWindow,
            onHoverChanged: { hovering in
                if hovering { hoveredTabID = tab.id }
                else if hoveredTabID == tab.id { hoveredTabID = nil }
            }
        )
        // Include the upper margin and the outer shoulders in the tab hit
        // area. AppKit otherwise treats those pixels as a native title drag.
        .frame(height: 40, alignment: .bottom)
        .padding(.leading, index == 0 ? 8 : 0)
        .padding(.trailing, trailing)
        .overlay {
            ExplorerTabTarget(store: store, tabID: tab.id,
                              closeInset: trailing + (width < 145 ? 6 : 12))
        }
        .zIndex(isActive ? 2 : 0)
    }

    private func tabIcon(for tab: ExplorerTab) -> FluentIconKind {
        if case .folder(let url) = tab.location, let volume = store.volume(atRoot: url) {
            return FluentIconKind(locationIcon: volume.volumeKind.iconKind)
        }
        return FluentIconKind(locationIcon: tab.location.iconKind, isTrashEmpty: store.isTrashEmpty)
    }

    private var addTabButton: some View {
        Button {
            workspace.focus(store)
            store.newTab(at: .home)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.palette.textPrimary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: theme.cornerRadiusSmall, style: .continuous)
                        .fill(isAddButtonHovered ? theme.palette.hoverFill : .clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isAddButtonHovered = hovering
        }
        .help("New tab (⌘T)")
    }
}

private struct ExplorerCaptionButton: View {
    enum Kind: String { case minimize = "Minimize", maximize = "Maximize", restore = "Restore", close = "Close" }
    let action: () -> Void
    let kind: Kind
    @Environment(\.fluentTheme) private var theme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Path { p in
                switch kind {
                case .minimize:
                    p.move(to: CGPoint(x: 0, y: 5.5))
                    p.addLine(to: CGPoint(x: 10, y: 5.5))
                case .maximize:
                    p.addRoundedRect(in: CGRect(x: 0.5, y: 0.5, width: 9, height: 9), cornerSize: CGSize(width: 1, height: 1))
                case .restore:
                    p.addRect(CGRect(x: 0.5, y: 2.5, width: 7, height: 7))
                    p.move(to: CGPoint(x: 2.5, y: 2.5))
                    p.addLines([CGPoint(x: 2.5, y: 0.5), CGPoint(x: 9.5, y: 0.5),
                                CGPoint(x: 9.5, y: 7.5), CGPoint(x: 7.5, y: 7.5)])
                case .close:
                    p.move(to: .zero)
                    p.addLine(to: CGPoint(x: 10, y: 10))
                    p.move(to: CGPoint(x: 0, y: 10))
                    p.addLine(to: CGPoint(x: 10, y: 0))
                }
            }
            .stroke(lineWidth: 1)
            .frame(width: 10, height: 10)
            .foregroundStyle(hovered && kind == .close ? Color.white : theme.palette.textPrimary)
            .frame(width: 46, height: 30)
            .background(hovered ? (kind == .close ? theme.dangerSolid : theme.palette.hoverFill) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(kind.rawValue)
        .accessibilityLabel(kind.rawValue)
    }
}

// MARK: - Individual Tab View

private struct TabItemView: View {
    let store: ExplorerStore
    let tab: ExplorerTab
    let index: Int
    let width: CGFloat
    let isActive: Bool
    let isHovered: Bool
    let showTrailingSeparator: Bool
    let iconKind: FluentIconKind
    let onClose: () -> Void
    let onMoveToNewWindow: ((ExplorerTab) -> Void)?
    let onHoverChanged: (Bool) -> Void

    @Environment(ExplorerWorkspace.self) private var workspace
    @Environment(\.fluentTheme) private var theme
    @State private var isCloseHovered = false

    private let flareRadius: CGFloat = 8
    private let topCornerRadius: CGFloat = 8

    var body: some View {
        ZStack(alignment: .trailing) {
            tabBackground
                .overlay(alignment: .center) {
                    HStack(spacing: width < 145 ? 4 : 8) {
                        FluentIconView(kind: iconKind, size: 14)

                        Text(tab.title)
                            .font(.system(size: 12, weight: isActive ? .medium : .regular))
                            .foregroundStyle(isActive ? theme.palette.textPrimary : theme.palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 2)

                        if isActive || isHovered {
                            closeButton
                        }
                    }
                    .padding(.horizontal, width < 145 ? 6 : 12)
                    .padding(.top, isActive ? 2 : 0)
                }

            if showTrailingSeparator {
                Rectangle()
                    .fill(theme.palette.borderSubtle)
                    .frame(width: 1, height: 16)
                    .padding(.vertical, 9)
            }
        }
        .frame(width: width, height: 32)
        .overlay(alignment: .bottom) {
            if workspace.isSplit && workspace.focused === store && isActive {
                Capsule().fill(theme.palette.accentBlue).frame(height: 2).padding(.horizontal, 6)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            workspace.focus(store)
            if !isActive { store.selectTab(id: tab.id) }
        }
        .onHover(perform: onHoverChanged)
        .help(tab.title)
        .contextMenu {
            Button("Duplicate tab") {
                workspace.focus(store)
                store.duplicateTab(id: tab.id)
            }
            if let onMoveToNewWindow {
                Button("Move tab to new window") {
                    workspace.focus(store)
                    onMoveToNewWindow(tab)
                }
                .disabled(store.hasPendingOperations || (store.tabs.count == 1 && !workspace.isSplit))
            }
            Divider()
            splitButton("Split left", symbol: "arrow.left", edge: .left)
            splitButton("Split right", symbol: "arrow.right", edge: .right)
            splitButton("Split top", symbol: "arrow.up", edge: .top)
            splitButton("Split bottom", symbol: "arrow.down", edge: .bottom)
            if workspace.isSplit {
                Button("Merge tabs") {
                    workspace.focus(store)
                    workspace.mergeAll()
                }
                .disabled(!workspace.canMergeAll)
            }
            Divider()
            Button("Close tab", action: onClose)
                .disabled(store.tabs.count == 1 && store.hasPendingOperations)
            Button("Close other tabs") {
                workspace.focus(store)
                store.closeOtherTabs(keeping: tab.id)
            }
            .disabled(store.tabs.count <= 1)
            Button("Close tabs to the right") {
                workspace.focus(store)
                for other in store.tabs.dropFirst(index + 1).reversed() {
                    workspace.closeTab(other.id)
                }
            }
            .disabled(index >= store.tabs.count - 1)
        }
    }

    private func splitButton(_ title: String, symbol: String, edge: ExplorerDockEdge) -> some View {
        Button(title, systemImage: symbol) {
            workspace.moveTab(tab.id, to: store, edge: edge)
        }
        .disabled(!workspace.canMoveTab(tab.id, to: store, edge: edge))
    }

    @ViewBuilder
    private var tabBackground: some View {
        if isActive {
            Win11ActiveTabShape(topRadius: topCornerRadius, flareRadius: flareRadius)
                .fill(theme.activeTabAndAddressSurface)
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? theme.palette.hoverFill : .clear)
                .padding(.horizontal, 3)
                .padding(.bottom, 3)
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(theme.palette.textSecondary)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isCloseHovered ? theme.palette.hoverFill : .clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isCloseHovered = hovering
        }
        .help("Close tab (⌘W)")
    }
}

// MARK: - Windows 11 Inverted-Shoulder Active Tab Shapes

private struct Win11ActiveTabShape: Shape {
    let topRadius: CGFloat
    let flareRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let r = min(topRadius, w * 0.25, h * 0.4)
        let f = min(flareRadius, h * 0.4)

        var p = Path()
        p.move(to: CGPoint(x: -f, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - f), control: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: h - f))
        p.addQuadCurve(to: CGPoint(x: w + f, y: h), control: CGPoint(x: w, y: h))
        p.closeSubpath()
        return p
    }
}
