import Foundation
import Observation

package enum ExplorerDockEdge: String, CaseIterable, Sendable {
    case left, right, top, bottom, center
}

/// The first child is left (horizontal) or above (vertical) the second.
/// Retain split IDs when editing a descendant so unrelated dividers stay put.
package indirect enum ExplorerPaneLayout: Equatable, Sendable {
    case group(UUID)
    case split(id: UUID, horizontal: Bool, first: ExplorerPaneLayout, second: ExplorerPaneLayout)

    package var paneIDs: [UUID] {
        var ids: [UUID] = []
        appendPaneIDs(to: &ids)
        return ids
    }

    private func appendPaneIDs(to ids: inout [UUID]) {
        switch self {
        case .group(let id): ids.append(id)
        case .split(_, _, let first, let second):
            first.appendPaneIDs(to: &ids)
            second.appendPaneIDs(to: &ids)
        }
    }

    /// Removing a group's last tab also removes its divider.
    fileprivate func replacing(_ id: UUID, with replacement: ExplorerPaneLayout?) -> ExplorerPaneLayout? {
        switch self {
        case .group(let group):
            return group == id ? replacement : self
        case .split(let splitID, let horizontal, let first, let second):
            guard let left = first.replacing(id, with: replacement) else { return second }
            guard let right = second.replacing(id, with: replacement) else { return first }
            return .split(id: splitID, horizontal: horizontal, first: left, second: right)
        }
    }
}

/// A workspace is scoped to one Explorer window. Each visible pane owns a
/// nonempty tab group and the store for its current listing.
@MainActor
@Observable
package final class ExplorerWorkspace {
    package private(set) var focused: ExplorerStore
    package private(set) var layout: ExplorerPaneLayout
    private var panes: [UUID: ExplorerStore]

    package init(store: ExplorerStore) {
        focused = store
        layout = .group(store.paneID)
        panes = [store.paneID: store]
        store.workspace = self
    }

    /// A drop that transferred the last group retires its source window.
    /// The old focus reference remains valid while AppKit closes that window.
    package var isEmpty: Bool { panes.isEmpty }
    package var isSplit: Bool { panes.count > 1 }
    package var stores: [ExplorerStore] { layout.paneIDs.compactMap { panes[$0] } }
    package var hasPendingOperations: Bool { panes.values.contains(where: \.hasPendingOperations) }
    package var canMergeAll: Bool { isSplit && !hasPendingOperations }

    package func store(for id: UUID) -> ExplorerStore? { panes[id] }

    private func owner(of tabID: UUID) -> ExplorerStore? {
        panes.values.first { store in store.tabs.contains { $0.id == tabID } }
    }

    package func containsTab(_ id: UUID) -> Bool { owner(of: id) != nil }

    package func focus(_ store: ExplorerStore) {
        guard panes[store.paneID] === store, focused !== store else { return }
        focused = store
        focused.persistSessionIfNeeded()
    }

    /// Keep the existing single-window session format. On reopen, restore
    /// every tab in reading order and select the one that had focus.
    var session: PersistedTabSession {
        PersistedTabSession(tabs: stores.flatMap(\.tabs), activeTabID: focused.activeTabID)
    }

    /// Return false only when the window itself should close.
    @discardableResult
    package func closeTab(_ id: UUID) -> Bool {
        guard let source = owner(of: id) else { return true }
        if source.tabs.count > 1 {
            source.closeTab(id: id)
            return true
        }
        guard !source.hasPendingOperations else { return true }
        guard isSplit else { return false }
        removePane(source)
        focused.persistSessionIfNeeded()
        return true
    }

    package func canMoveTab(_ id: UUID, to target: ExplorerStore, edge: ExplorerDockEdge) -> Bool {
        canReceiveTab(id, from: self, to: target, edge: edge)
    }

    package func canReceiveTab(
        _ id: UUID, from origin: ExplorerWorkspace, to target: ExplorerStore, edge: ExplorerDockEdge
    ) -> Bool {
        guard let source = origin.owner(of: id), source.workspace === origin,
              panes[target.paneID] === target, target.workspace === self,
              !source.hasPendingOperations, !target.hasPendingOperations else { return false }
        if origin === self { return source !== target || source.tabs.count > 1 }
        return !origin.hasPendingOperations && !hasPendingOperations &&
            source.snapshotMode == target.snapshotMode && !containsTab(id) && panes[source.paneID] == nil
    }

    /// Insertion indices refer to the target strip before the move. Validate
    /// the whole drop before changing either group, including stale drags.
    @discardableResult
    package func moveTab(
        _ id: UUID, to target: ExplorerStore, edge: ExplorerDockEdge, index: Int? = nil
    ) -> Bool {
        receiveTab(id, from: self, to: target, edge: edge, index: index)
    }

    @discardableResult
    package func receiveTab(
        _ id: UUID, from origin: ExplorerWorkspace, to target: ExplorerStore,
        edge: ExplorerDockEdge, index: Int? = nil
    ) -> Bool {
        guard canReceiveTab(id, from: origin, to: target, edge: edge),
              let source = origin.owner(of: id),
              let from = source.tabs.firstIndex(where: { $0.id == id }) else { return false }
        let tab = source.tabs[from]
        if edge == .center {
            let insertion = index ?? target.tabs.count
            guard (0...target.tabs.count).contains(insertion) else { return false }
            focused = target
            if source === target {
                target.moveTab(from: from, to: insertion)
            } else {
                if source.tabs.count == 1 { origin.removePane(source) }
                else { _ = source.removeTab(id: id) }
                target.tabs.insert(tab, at: insertion)
            }
            if origin !== self { origin.focused.persistSessionIfNeeded(unlessSharedWith: target) }
            target.selectTab(id: id)
            return true
        }

        let pane: ExplorerStore
        if source.tabs.count == 1 {
            // Reposition a whole pane without interrupting its directory watcher.
            pane = source
            origin.removePane(source, retire: false)
        } else {
            pane = ExplorerStore(docking: tab, from: source)
            _ = source.removeTab(id: id)
        }
        if origin !== self { origin.focused.persistSessionIfNeeded(unlessSharedWith: target) }
        pane.attach(to: self, sharingWith: target)
        panes[pane.paneID] = pane
        insert(.group(pane.paneID), nextTo: target, edge: edge, focus: pane)
        return true
    }

    package func canDockWindow(
        _ source: ExplorerWorkspace, to target: ExplorerStore, edge: ExplorerDockEdge
    ) -> Bool {
        guard source !== self, !source.isEmpty, edge != .center,
              panes[target.paneID] === target, target.workspace === self,
              !source.hasPendingOperations, !hasPendingOperations else { return false }
        var ids = Set(panes.values.flatMap { $0.tabs.map(\.id) })
        for pane in source.panes.values {
            guard pane.workspace === source, panes[pane.paneID] == nil,
                  pane.snapshotMode == target.snapshotMode, !pane.tabs.isEmpty else { return false }
            for tab in pane.tabs where !ids.insert(tab.id).inserted { return false }
        }
        return true
    }

    /// Graft the complete incoming tree at one leaf. Existing split IDs,
    /// tab groups, selections and the incoming window's focus all survive.
    @discardableResult
    package func dockWindow(
        _ source: ExplorerWorkspace, to target: ExplorerStore, edge: ExplorerDockEdge
    ) -> Bool {
        guard canDockWindow(source, to: target, edge: edge) else { return false }
        for pane in source.panes.values {
            pane.attach(to: self, sharingWith: target)
            panes[pane.paneID] = pane
        }
        source.panes.removeAll()
        insert(source.layout, nextTo: target, edge: edge, focus: source.focused)
        return true
    }

    private func insert(
        _ branch: ExplorerPaneLayout, nextTo target: ExplorerStore, edge: ExplorerDockEdge, focus: ExplorerStore
    ) {
        let before = edge == .left || edge == .top
        let split = ExplorerPaneLayout.split(
            id: UUID(), horizontal: edge == .left || edge == .right,
            first: before ? branch : .group(target.paneID),
            second: before ? .group(target.paneID) : branch
        )
        layout = layout.replacing(target.paneID, with: split) ?? split
        focused = focus
        focused.persistSessionIfNeeded()
    }

    package func mergeAll() {
        guard canMergeAll else { return }
        focused.tabs = session.tabs
        for pane in panes.values where pane !== focused { pane.retirePane() }
        panes = [focused.paneID: focused]
        layout = .group(focused.paneID)
        focused.persistSessionIfNeeded()
    }

    private func removePane(_ store: ExplorerStore, retire: Bool = true) {
        if focused === store && isSplit {
            let order = layout.paneIDs
            if let index = order.firstIndex(of: store.paneID),
               let neighbor = panes[order[index == 0 ? 1 : index - 1]] {
                focused = neighbor
            }
        }
        if let remainder = layout.replacing(store.paneID, with: nil) { layout = remainder }
        panes.removeValue(forKey: store.paneID)
        if retire { store.retirePane() }
    }
}
