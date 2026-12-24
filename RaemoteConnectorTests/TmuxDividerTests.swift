import Foundation
import Testing
@testable import Raemote_Connector

struct TmuxDividerTests {
    @Test func singlePaneHasNoDividers() {
        let layout = TmuxLayout.parse("b25d,80x24,0,0,0")
        #expect(layout?.dividers.isEmpty == true)
    }

    @Test func sideBySidePanesExposeAVerticalDivider() {
        let layout = TmuxLayout.parse("bb62,80x24,0,0{40x24,0,0,0,39x24,41,0,1}")
        #expect(layout?.dividers == [
            TmuxDivider(
                id: "/0",
                targetPaneId: "%0",
                orientation: .vertical,
                position: 40.5,
                start: 0,
                length: 24
            ),
        ])
    }

    @Test func nestedSplitsExposeOuterAndInnerDividersWithStableIDs() {
        let layout = TmuxLayout.parse(
            "d67e,80x24,0,0{40x24,0,0,0,39x24,41,0[39x12,41,0,1,39x11,41,13,2]}"
        )
        #expect(layout?.dividers == [
            TmuxDivider(
                id: "/0",
                targetPaneId: "%0",
                orientation: .vertical,
                position: 40.5,
                start: 0,
                length: 24
            ),
            TmuxDivider(
                id: "/1/0",
                targetPaneId: "%1",
                orientation: .horizontal,
                position: 12.5,
                start: 41,
                length: 39
            ),
        ])
    }

    @Test func zoomedDisplayLayoutReportsStoredSiblingsAsHidden() {
        let stored = TmuxLayout.parse("8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1}")!
        let zoomed = TmuxLayout.parse("b25d,80x24,0,0,1")!
        #expect(zoomed.hiddenPaneRects(comparedTo: stored).map(\.paneId) == ["%0"])
        #expect(stored.hiddenPaneRects(comparedTo: stored).isEmpty)
    }

    @Test func threeColumnsTargetTheLeadingPaneOfEachBoundary() {
        let layout = TmuxLayout.parse(
            "b25d,80x24,0,0{26x24,0,0,0,26x24,27,0,1,26x24,54,0,2}"
        )
        #expect(layout?.dividers.map(\.targetPaneId) == ["%0", "%1"])
        #expect(layout?.dividers.map(\.position) == [26.5, 53.5])
    }

    @Test func commandMovesTheBoundaryInTheDragDirection() {
        let vertical = TmuxDivider(
            id: "/0",
            targetPaneId: "%0",
            orientation: .vertical,
            position: 40.5,
            start: 0,
            length: 24
        )
        #expect(vertical.command(cells: 0) == nil)
        #expect(vertical.command(cells: 3) == "resize-pane -t %0 -R 3")
        #expect(vertical.command(cells: -3) == "resize-pane -t %0 -L 3")

        let horizontal = TmuxDivider(
            id: "/0/0",
            targetPaneId: "%1",
            orientation: .horizontal,
            position: 12.5,
            start: 41,
            length: 39
        )
        #expect(horizontal.command(cells: 4) == "resize-pane -t %1 -D 4")
        #expect(horizontal.command(cells: -4) == "resize-pane -t %1 -U 4")
    }

    @Test func dragTrackerEmitsOnlyWholeCellSteps() {
        var drag = TmuxDividerDrag(cellPoints: 10)
        #expect(drag.update(translation: 4) == 0)
        #expect(drag.update(translation: 6) == 1)
        #expect(drag.update(translation: 9) == 0)
        #expect(drag.update(translation: 15) == 1)
        #expect(drag.update(translation: -4) == -2)
        #expect(drag.update(translation: -10) == -1)
        #expect(drag.update(translation: -10) == 0)
        drag.finish()
        #expect(drag.update(translation: 4) == 0)
        #expect(drag.update(translation: 6) == 1)
    }
}
