import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI
import UniformTypeIdentifiers
import Win11ShellUI

/// Explorer tabs and caption controls share a single 40-point row.
struct TabBarView: View {
    let store: ExplorerStore
    var onMoveTabToNewWindow: ((ExplorerTab) -> Void)?

    @Environment(\.fluentTheme) private var theme
    @StateObject private var controls = ExplorerWindowControls()
    @State private var hoveredTabID: UUID?
    @State private var draggedTabID: UUID?
    @State private var isAddButtonHovered = false
    @State private var overMaximize = false
    @State private var overLayouts = false
    @State private var showsLayouts = false

    private let tabBarHeight: CGFloat = 40

    var body: some View {
        ZStack(alignment: .bottom) {
            MicaBackground(variant: .micaAlt)
            HStack(alignment: .top, spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(Array(store.tabs.enumerated()), id: \.element.id) { index, tab in
                            let isActive = tab.id == store.activeTabID
                            let nextIsActive = index + 1 < store.tabs.count
                                && store.tabs[index + 1].id == store.activeTabID
                            let isHovered = hoveredTabID == tab.id
                            let nextIsHovered = index + 1 < store.tabs.count
                                && hoveredTabID == store.tabs[index + 1].id

                            TabItemView(
                                tab: tab,
                                index: index,
                                totalCount: store.tabs.count,
                                isActive: isActive,
                                isHovered: isHovered,
                                showTrailingSeparator: !isActive && !isHovered && !nextIsActive && !nextIsHovered && index < store.tabs.count - 1,
                                iconKind: tabIcon(for: tab),
                                onSelect: {
                                    store.selectTab(id: tab.id)
                                },
                                onClose: {
                                    if store.tabs.count == 1 { controls.close() }
                                    else { store.closeTab(id: tab.id) }
                                },
                                onDuplicate: {
                                    store.duplicateTab(id: tab.id)
                                },
                                onCloseOthers: {
                                    store.closeOtherTabs(keeping: tab.id)
                                },
                                onCloseToRight: {
                                    closeTabsToRight(of: index)
                                },
                                onMoveToNewWindow: onMoveTabToNewWindow.map { callback in
                                    { callback(tab) }
                                },
                                onHoverChanged: { hovering in
                                    hoveredTabID = hovering ? tab.id : (hoveredTabID == tab.id ? nil : hoveredTabID)
                                }
                            )
                            .zIndex(isActive ? 2 : 0)
                            .onDrag {
                                draggedTabID = tab.id
                                return NSItemProvider(object: tab.id.uuidString as NSString)
                            }
                            .onDrop(
                                of: [.text],
                                delegate: TabReorderDropDelegate(
                                    targetTabID: tab.id,
                                    store: store,
                                    draggedTabID: $draggedTabID
                                )
                            )
                        }

                        addTabButton
                            .padding(.leading, 8)
                            .padding(.bottom, 2)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: tabBarHeight, alignment: .bottom)
                }
                .frame(maxWidth: CGFloat(store.tabs.count) * 240 + 52)
                .frame(height: tabBarHeight)
                .layoutPriority(1)

                WindowDragArea(controls: controls)
                    .frame(minWidth: 32, maxWidth: .infinity)
                    .frame(height: tabBarHeight)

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

    private func tabIcon(for tab: ExplorerTab) -> FluentIconKind {
        if case .folder(let url) = tab.location, let volume = store.volume(atRoot: url) {
            return FluentIconKind(locationIcon: volume.volumeKind.iconKind)
        }
        return FluentIconKind(locationIcon: tab.location.iconKind, isTrashEmpty: store.isTrashEmpty)
    }

    private var addTabButton: some View {
        Button {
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

    private func closeTabsToRight(of index: Int) {
        let idsToClose = store.tabs.dropFirst(index + 1).map(\.id)
        for id in idsToClose.reversed() {
            store.closeTab(id: id)
        }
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
    let tab: ExplorerTab
    let index: Int
    let totalCount: Int
    let isActive: Bool
    let isHovered: Bool
    let showTrailingSeparator: Bool
    let iconKind: FluentIconKind
    let onSelect: () -> Void
    let onClose: () -> Void
    let onDuplicate: () -> Void
    let onCloseOthers: () -> Void
    let onCloseToRight: () -> Void
    let onMoveToNewWindow: (() -> Void)?
    let onHoverChanged: (Bool) -> Void

    @Environment(\.fluentTheme) private var theme
    @State private var isCloseHovered = false

    private let flareRadius: CGFloat = 8
    private let topCornerRadius: CGFloat = 8

    var body: some View {
        ZStack(alignment: .trailing) {
            tabBackground
                .overlay(alignment: .center) {
                    HStack(spacing: 8) {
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
                    .padding(.horizontal, 12)
                    .padding(.top, isActive ? 2 : 0)
                }

            if showTrailingSeparator {
                Rectangle()
                    .fill(theme.palette.borderSubtle)
                    .frame(width: 1, height: 16)
                    .padding(.vertical, 9)
            }
        }
        .frame(width: 240, height: 32)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .contextMenu {
            Button("Duplicate tab", action: onDuplicate)
            if let onMoveToNewWindow {
                Button("Move tab to new window", action: onMoveToNewWindow)
                    .disabled(totalCount <= 1)
            }
            Divider()
            Button("Close tab", action: onClose)
            Button("Close other tabs", action: onCloseOthers)
                .disabled(totalCount <= 1)
            Button("Close tabs to the right", action: onCloseToRight)
                .disabled(index >= totalCount - 1)
        }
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

// MARK: - Tab Reordering Drop Delegate

private struct TabReorderDropDelegate: DropDelegate {
    let targetTabID: UUID
    let store: ExplorerStore
    @Binding var draggedTabID: UUID?

    func dropEntered(info: DropInfo) {
        guard let draggedID = draggedTabID,
              draggedID != targetTabID,
              let fromIndex = store.tabs.firstIndex(where: { $0.id == draggedID }),
              let toIndex = store.tabs.firstIndex(where: { $0.id == targetTabID }) else {
            return
        }
        let destination = toIndex > fromIndex ? toIndex + 1 : toIndex
        withAnimation(.easeInOut(duration: 0.14)) {
            store.moveTab(from: fromIndex, to: destination)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedTabID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
