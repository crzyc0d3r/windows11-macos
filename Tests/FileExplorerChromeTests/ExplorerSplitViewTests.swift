import FileExplorerCore
import Foundation
import Testing
@testable import FileExplorerChrome

@Suite("Recursive Explorer split layout")
struct ExplorerSplitViewTests {
    @Test("A nested drop divides the selected pane and keeps the adjacent divider in place")
    func nestedPlacement() throws {
        let root = UUID(), nested = UUID()
        let left = UUID(), upper = UUID(), lower = UUID()
        let layout = ExplorerPaneLayout.split(
            id: root, horizontal: true, first: .group(left),
            second: .split(id: nested, horizontal: false, first: .group(upper), second: .group(lower))
        )
        let viewport = CGSize(width: 1005, height: 605)
        let result = ExplorerSplitGeometry(layout: layout, viewport: viewport, fractions: [root: 0.4])
        #expect(result.overflow.isEmpty)
        #expect(result.panes.map(\.id) == [left, upper, lower])
        #expect(result.panes.map(\.frame) == [
            CGRect(x: 0, y: 0, width: 400, height: 605),
            CGRect(x: 405, y: 0, width: 600, height: 300),
            CGRect(x: 405, y: 305, width: 600, height: 300)
        ])
        let divider = try #require(result.dividers.first { $0.id == nested })
        let resized = ExplorerSplitGeometry(
            layout: layout, viewport: viewport, fractions: [root: 0.4, nested: divider.fraction(at: 240)]
        )
        #expect(resized.panes.first?.frame == result.panes.first?.frame)
        #expect(resized.panes.last?.frame == CGRect(x: 405, y: 245, width: 600, height: 360))
    }

    @Test("A long run of splits along one axis borrows space before enabling overflow",
          arguments: [true, false])
    func sameAxis(horizontal: Bool) {
        var layout = ExplorerPaneLayout.group(UUID())
        for _ in 1..<8 {
            layout = .split(id: UUID(), horizontal: horizontal, first: layout, second: .group(UUID()))
        }
        let large = ExplorerSplitGeometry(layout: layout, viewport: CGSize(width: 1440, height: 1000))
        #expect(large.overflow.isEmpty)
        #expect(large.panes.allSatisfy {
            $0.frame.width >= ExplorerSplitGeometry.minimum.width &&
            $0.frame.height >= ExplorerSplitGeometry.minimum.height
        })
        let small = ExplorerSplitGeometry(layout: layout, viewport: CGSize(width: 480, height: 340))
        #expect(small.overflow == (horizontal ? .horizontal : .vertical))
        #expect(small.panes.count == 8)
        #expect(small.dividers.count == 7)
    }

    @Test("Repeated alternating splits never overlap or collapse, even after extreme divider drags")
    func repeatedSplits() {
        var layout = ExplorerPaneLayout.group(UUID())
        var fractions: [UUID: CGFloat] = [:]
        for step in 0..<80 {
            let id = UUID()
            let extra = ExplorerPaneLayout.group(UUID())
            let before = step % 4 < 2
            layout = .split(id: id, horizontal: step.isMultiple(of: 2),
                            first: before ? extra : layout, second: before ? layout : extra)
            fractions[id] = before ? -20 : 20
        }
        let geometry = ExplorerSplitGeometry(
            layout: layout, viewport: CGSize(width: 780, height: 518), fractions: fractions
        )
        #expect(geometry.panes.count == 81)
        #expect(geometry.dividers.count == 80)
        #expect(geometry.overflow == [.vertical, .horizontal])
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let frames = geometry.panes.map(\.frame) + geometry.dividers.map(\.frame)
        #expect(geometry.panes.allSatisfy {
            $0.frame.width >= ExplorerSplitGeometry.minimum.width &&
            $0.frame.height >= ExplorerSplitGeometry.minimum.height
        })
        for (index, frame) in frames.enumerated() {
            #expect(bounds.contains(frame))
            #expect(frames.prefix(index).allSatisfy { frame.intersection($0).isEmpty })
        }
        #expect(frames.reduce(CGFloat.zero) { $0 + $1.width * $1.height } == bounds.width * bounds.height)
    }
}
