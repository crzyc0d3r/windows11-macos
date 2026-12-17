import Foundation
import Testing
import FileExplorerCore
@testable import FileExplorerChrome

@Suite("Explorer tab drop geometry")
struct ExplorerDockingTests {
    @Test("Edge previews correspond to the released half, including narrow panes")
    func docking() {
        for size in [CGSize(width: 280, height: 600), CGSize(width: 1100, height: 340)] {
            let points: [(CGFloat, CGFloat, ExplorerDockEdge)] = [
                (0.1, 0.4, .left), (0.9, 0.6, .right), (0.5, 0.1, .top),
                (0.4, 0.9, .bottom), (0.52, 0.43, .center)
            ]
            for (x, y, edge) in points {
                let point = CGPoint(x: x * size.width, y: y * size.height)
                #expect(DockTarget.edge(at: point, in: size) == edge)
                let preview = DockTarget.preview(edge, in: size)
                #expect(preview.contains(point))
                #expect(preview.width * preview.height == size.width * size.height / (edge == .center ? 1 : 2))
            }
            #expect(DockTarget.edge(at: CGPoint(x: -1, y: 100), in: size) == nil)
        }
        #expect(DockTarget.edge(at: .zero, in: .zero) == nil)
    }

    @MainActor
    @Test("Tab drag sessions can cross windows without masquerading as file drops")
    func localDrag() {
        let drag = ExplorerTabDrag(), other = ExplorerTabDrag()
        let source = ExplorerWorkspace(store: ExplorerStore.makeSnapshotPreviewStore())
        let destination = ExplorerWorkspace(store: ExplorerStore.makeSnapshotPreviewStore())
        let id = source.focused.activeTabID
        drag.begin(id, in: source)
        #expect(drag.tabID == id)
        #expect(!other.canDrop(in: destination, on: destination.focused))
        #expect(!other.drop(in: destination, on: destination.focused, edge: .left))
        #expect(drag.canDrop(in: destination, on: destination.focused))
        #expect(drag.drop(in: destination, on: destination.focused, edge: .top))
        #expect(destination.isSplit && destination.focused.activeTabID == id)
        #expect(source.isEmpty)
        #expect(drag.tabID == nil)
        #expect(!drag.drop(in: destination, on: destination.focused, edge: .bottom))
    }
}
