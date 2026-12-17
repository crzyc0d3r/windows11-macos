import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

/// Measure each subtree once, then give every leaf and divider its own
/// rectangle. Deep splits borrow space from their ancestors before scrolling.
struct ExplorerSplitGeometry {
    struct Pane: Identifiable {
        let id: UUID
        let frame: CGRect
    }

    struct Divider: Identifiable {
        let id: UUID
        let frame: CGRect
        let horizontal: Bool
        let firstLength: CGFloat
        let available: CGFloat
        let limits: ClosedRange<CGFloat>

        func fraction(at length: CGFloat) -> CGFloat {
            min(limits.upperBound, max(limits.lowerBound, length)) / available
        }
    }

    // Enough room for a tab and its + button, and a listing below the tab strip.
    static let minimum = CGSize(width: 156, height: 110)
    static let dividerWidth: CGFloat = 5
    let size: CGSize
    let overflow: Axis.Set
    private(set) var panes: [Pane] = []
    private(set) var dividers: [Divider] = []

    init(layout: ExplorerPaneLayout, viewport: CGSize, fractions: [UUID: CGFloat] = [:]) {
        var requirements: [UUID: (first: CGFloat, second: CGFloat)] = [:]
        func measure(_ node: ExplorerPaneLayout) -> CGSize {
            guard case let .split(id, horizontal, first, second) = node else { return Self.minimum }
            let a = measure(first), b = measure(second)
            if horizontal {
                requirements[id] = (a.width, b.width)
                return CGSize(width: a.width + Self.dividerWidth + b.width, height: max(a.height, b.height))
            }
            requirements[id] = (a.height, b.height)
            return CGSize(width: max(a.width, b.width), height: a.height + Self.dividerWidth + b.height)
        }

        let required = measure(layout)
        size = CGSize(width: max(viewport.width, required.width), height: max(viewport.height, required.height))
        var axes: Axis.Set = []
        if size.width > viewport.width { axes.insert(.horizontal) }
        if size.height > viewport.height { axes.insert(.vertical) }
        overflow = axes

        func place(_ node: ExplorerPaneLayout, in rect: CGRect) {
            switch node {
            case .group(let id):
                panes.append(Pane(id: id, frame: rect))
            case .split(let id, let horizontal, let first, let second):
                guard let needed = requirements[id] else { return }
                let available = (horizontal ? rect.width : rect.height) - Self.dividerWidth
                let limits = needed.first...max(needed.first, available - needed.second)
                let requested = (available * (fractions[id] ?? 0.5)).rounded()
                let length = min(limits.upperBound, max(limits.lowerBound, requested))
                let edge: CGRectEdge = horizontal ? .minXEdge : .minYEdge
                let (a, remaining) = rect.divided(atDistance: length, from: edge)
                let (handle, b) = remaining.divided(atDistance: Self.dividerWidth, from: edge)
                dividers.append(Divider(id: id, frame: handle, horizontal: horizontal,
                                        firstLength: length, available: available, limits: limits))
                place(first, in: a)
                place(second, in: b)
            }
        }
        place(layout, in: CGRect(origin: .zero, size: size))
    }
}

/// Keep the SwiftUI hierarchy flat so splitting a leaf does not recreate the
/// other listings or nest an ever-growing stack of AppKit split views.
struct ExplorerSplitView<Pane: View>: View {
    @Environment(ExplorerWorkspace.self) private var workspace
    @State private var fractions: [UUID: CGFloat] = [:]
    let layout: ExplorerPaneLayout
    @ViewBuilder let pane: (UUID) -> Pane

    var body: some View {
        GeometryReader { proxy in
            let geometry = ExplorerSplitGeometry(layout: layout, viewport: proxy.size, fractions: fractions)
            if geometry.overflow.isEmpty {
                canvas(geometry)
            } else {
                ScrollViewReader { reader in
                    ScrollView(geometry.overflow) {
                        canvas(geometry)
                    }
                    .onChange(of: layout, initial: true) { _, _ in
                        reader.scrollTo(workspace.focused.paneID)
                    }
                }
            }
        }
    }

    private func canvas(_ geometry: ExplorerSplitGeometry) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(geometry.panes) { item in
                pane(item.id)
                    .frame(width: item.frame.width, height: item.frame.height)
                    .contentShape(Rectangle())
                    .clipped()
                    .id(item.id)
                    .position(x: item.frame.midX, y: item.frame.midY)
            }
            ForEach(geometry.dividers) { divider in
                SplitHandle(divider: divider) { fractions[divider.id] = $0 }
                    .position(x: divider.frame.midX, y: divider.frame.midY)
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .onChange(of: geometry.dividers.map(\.id)) { _, ids in
            let live = Set(ids)
            fractions = fractions.filter { live.contains($0.key) }
        }
    }
}

private struct SplitHandle: View {
    @Environment(\.fluentTheme) private var theme
    @State private var hovering = false
    @State private var initialLength: CGFloat?
    let divider: ExplorerSplitGeometry.Divider
    let resize: (CGFloat?) -> Void

    var body: some View {
        let horizontal = divider.horizontal
        Rectangle()
            .fill(hovering || initialLength != nil ? theme.palette.accentBlue : theme.palette.borderSubtle)
            .frame(width: horizontal ? 2 : nil, height: horizontal ? nil : 2)
            .frame(width: divider.frame.width, height: divider.frame.height)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hovering else { return }
                hovering = inside
                if inside { (horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() }
                else { NSCursor.pop() }
            }
            .onDisappear {
                if hovering { NSCursor.pop(); hovering = false }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = initialLength ?? divider.firstLength
                    initialLength = start
                    let delta = horizontal ? value.translation.width : value.translation.height
                    resize(divider.fraction(at: start + delta))
                }
                .onEnded { _ in initialLength = nil }
            )
            .onTapGesture(count: 2) { resize(nil) }
            .accessibilityLabel("Resize panes")
            .accessibilityAdjustableAction { direction in
                resize(divider.fraction(at: divider.firstLength + (direction == .increment ? 20 : -20)))
            }
    }
}
