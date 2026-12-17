import AppKit
import FileExplorerCore
import SwiftUI

enum DockTarget {
    /// Use relative distance so a narrow pane still has four usable edges.
    static func edge(at point: CGPoint, in size: CGSize) -> ExplorerDockEdge? {
        guard size.width > 0, size.height > 0, CGRect(origin: .zero, size: size).contains(point) else { return nil }
        let x = point.x / size.width, y = point.y / size.height
        let dx = min(x, 1 - x), dy = min(y, 1 - y)
        if min(dx, dy) > 0.30 { return .center }
        if dx <= dy { return x < 0.5 ? .left : .right }
        return y < 0.5 ? .top : .bottom
    }

    static func preview(_ edge: ExplorerDockEdge, in size: CGSize) -> CGRect {
        let rect = CGRect(origin: .zero, size: size)
        switch edge {
        case .left: return rect.divided(atDistance: rect.midX, from: .minXEdge).slice
        case .right: return rect.divided(atDistance: rect.midX, from: .maxXEdge).slice
        case .top: return rect.divided(atDistance: rect.midY, from: .minYEdge).slice
        case .bottom: return rect.divided(atDistance: rect.midY, from: .maxYEdge).slice
        case .center: return rect
        }
    }
}

/// Only the listing area splits. Navigation, commands, inspector and status
/// bar follow the focused group and there is still one set of window controls.
package struct ExplorerPaneArea<Content: View>: View {
    @Environment(ExplorerWorkspace.self) private var workspace
    let onDetach: ((ExplorerTab) -> Void)?
    let content: (ExplorerStore) -> Content

    package init(onDetach: ((ExplorerTab) -> Void)?, @ViewBuilder content: @escaping (ExplorerStore) -> Content) {
        self.onDetach = onDetach
        self.content = content
    }

    package var body: some View {
        ExplorerSplitView(layout: workspace.layout) { id in
            if let store = workspace.store(for: id) {
                VStack(spacing: 0) {
                    if workspace.isSplit {
                        ExplorerPaneTabs(store: store, onMoveTabToNewWindow: onDetach)
                            .frame(height: 40).clipped()
                    }
                    GeometryReader { proxy in
                        content(store)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    }
                    // The strip has its own insertion targets. Even the
                    // smallest listing must retain a usable top drop zone.
                    .background(PaneFocusObserver(workspace: workspace, store: store))
                    .overlay { ExplorerTabPreview(store: store).allowsHitTesting(false) }
                }
            }
        }
    }
}

/// Observe the local down event before a child consumes it. Selection,
/// context menus, text fields and file drags receive the original event.
private struct PaneFocusObserver: NSViewRepresentable {
    let workspace: ExplorerWorkspace
    let store: ExplorerStore
    func makeNSView(context: Context) -> ExplorerDockHost { ExplorerDockHost() }
    func updateNSView(_ view: ExplorerDockHost, context: Context) {
        view.workspace = workspace
        view.store = store
    }
    static func dismantleNSView(_ view: ExplorerDockHost, coordinator: ()) { view.stop() }
}
