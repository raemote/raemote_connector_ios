import Foundation
import Testing
@testable import Raemote_Connector

struct TmuxControlStateTests {
    private func singleWindowState() -> TmuxControlState {
        TmuxControlState(
            sessionName: "work",
            windows: [
                TmuxWindow(
                    id: "@0",
                    index: 0,
                    name: "main",
                    layout: TmuxLayout.parse("bb62,80x24,0,0,0"),
                    activePaneId: "%0"
                )
            ],
            activeWindowId: "@0",
            focusedPaneId: "%0"
        )
    }

    @Test func anotherSessionsActiveWindowDoesNotDeselectOurWindow() {
        var state = singleWindowState()
        _ = state.apply(.sessionChanged(sessionId: "$0", name: "work"), hadFocus: false)

        // A notification for a different session must not move our selection
        // (an unmatched id hid every canvas and left the screen black).
        #expect(state.apply(
            .sessionWindowChanged(sessionId: "$1", windowId: "@9"),
            hadFocus: false
        ).isEmpty)
        #expect(state.activeWindowId == "@0")
        #expect(state.focusedPaneId == "%0")

        _ = state.apply(
            .sessionWindowChanged(sessionId: "$0", windowId: "@1"),
            hadFocus: false
        )
        #expect(state.activeWindowId == "@1")
    }

    @Test func newWindowTakesFocusOnceItsLayoutArrives() {
        var state = singleWindowState()
        #expect(state.apply(
            .sessionWindowChanged(sessionId: "$0", windowId: "@1"),
            hadFocus: true
        ).isEmpty)
        #expect(state.activeWindowId == "@1")
        #expect(state.focusedPaneId == nil)

        #expect(state.apply(.windowAdd(windowId: "@1"), hadFocus: true).isEmpty)
        let layout = "bb62,80x24,0,0,1"
        let effects = state.apply(
            .layoutChange(windowId: "@1", layout: layout, visibleLayout: layout, zoomed: false),
            hadFocus: true
        )
        #expect(effects == [.focusPane("%1")])
        #expect(state.focusedPaneId == "%1")
        #expect(state.apply(
            .layoutChange(windowId: "@1", layout: layout, visibleLayout: layout, zoomed: false),
            hadFocus: true
        ).isEmpty)
    }

    @Test func newWindowDoesNotOpenTheKeyboardWithoutFocus() {
        var state = singleWindowState()
        let layout = "bb62,80x24,0,0,1"
        _ = state.apply(.sessionWindowChanged(sessionId: "$0", windowId: "@1"), hadFocus: false)
        _ = state.apply(.windowAdd(windowId: "@1"), hadFocus: false)
        let effects = state.apply(
            .layoutChange(windowId: "@1", layout: layout, visibleLayout: layout, zoomed: false),
            hadFocus: false
        )
        #expect(effects.isEmpty)
        #expect(state.focusedPaneId == "%1")
    }

    @Test func newSplitWaitsForTheLayoutBeforeMovingKeyboardFocus() {
        var state = singleWindowState()
        #expect(state.apply(
            .windowPaneChanged(windowId: "@0", paneId: "%1"),
            hadFocus: true
        ).isEmpty)
        #expect(state.focusedPaneId == "%1")

        let layout = "bb62,80x24,0,0{40x24,0,0,0,39x24,41,0,1}"
        let effects = state.apply(
            .layoutChange(windowId: "@0", layout: layout, visibleLayout: layout, zoomed: false),
            hadFocus: true
        )
        #expect(effects == [.focusPane("%1")])
    }

    @Test func userFocusCancelsAPendingPaneHandOff() {
        var state = singleWindowState()
        _ = state.apply(.windowPaneChanged(windowId: "@0", paneId: "%1"), hadFocus: true)
        #expect(state.focusedPaneId == "%1")
        let focused = state.focusPane("%0")
        #expect(focused)
        #expect(state.focusedPaneId == "%0")

        let layout = "bb62,80x24,0,0{40x24,0,0,0,39x24,41,0,1}"
        let effects = state.apply(
            .layoutChange(windowId: "@0", layout: layout, visibleLayout: layout, zoomed: false),
            hadFocus: true
        )
        #expect(effects.isEmpty)
        #expect(state.focusedPaneId == "%0")
    }

    @Test func windowListRestoresWindowsAndFocusesTheActiveWindow() {
        var state = TmuxControlState()
        let lines = [
            "@0\t0\t0\t0\tbb62,80x24,0,0,0\tbb62,80x24,0,0,0\tone",
            "@1\t1\t1\t0\tbb62,80x24,0,0,2\tbb62,80x24,0,0,2\ttwo",
        ]
        let effects = state.applyWindowList(lines, hadFocus: true)
        #expect(effects == [.focusPane("%2")])
        #expect(state.windows.map(\.id) == ["@0", "@1"])
        #expect(state.windows.map(\.name) == ["one", "two"])
        #expect(state.activeWindowId == "@1")
        #expect(state.focusedPaneId == "%2")
    }

    @Test func closingTheActiveWindowMovesFocusToTheNextWindow() {
        var state = TmuxControlState(
            windows: [
                TmuxWindow(
                    id: "@0",
                    index: 0,
                    name: "one",
                    layout: TmuxLayout.parse("bb62,80x24,0,0,0"),
                    activePaneId: "%0"
                ),
                TmuxWindow(
                    id: "@1",
                    index: 1,
                    name: "two",
                    layout: TmuxLayout.parse("bb62,80x24,0,0,1"),
                    activePaneId: "%1"
                ),
            ],
            activeWindowId: "@0",
            focusedPaneId: "%0"
        )
        let effects = state.apply(.windowClose(windowId: "@0"), hadFocus: true)
        #expect(effects == [.focusPane("%1")])
        #expect(state.activeWindowId == "@1")
        #expect(state.focusedPaneId == "%1")
        #expect(state.windows.map(\.id) == ["@1"])
    }

    @Test func paneListSuppliesTheActivePaneWhenLayoutHasSeveralPanes() {
        var state = TmuxControlState(
            windows: [
                TmuxWindow(
                    id: "@0",
                    index: 0,
                    name: "one",
                    layout: TmuxLayout.parse("bb62,80x24,0,0{40x24,0,0,0,39x24,41,0,1}"),
                    activePaneId: nil
                )
            ],
            activeWindowId: "@0",
            focusedPaneId: nil
        )
        let effects = state.applyPaneList([
            "@0\t%0\t0",
            "@0\t%1\t1",
        ], hadFocus: true)
        #expect(effects == [.focusPane("%1")])
        #expect(state.windows.first?.activePaneId == "%1")
        #expect(state.focusedPaneId == "%1")
    }

    @Test func zoomKeepsTheStoredLayoutButDisplaysOnlyTheVisiblePane() {
        var state = singleWindowState()
        let stored = "8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1}"
        let zoomed = "b25d,80x24,0,0,1"
        let effects = state.apply(
            .layoutChange(
                windowId: "@0",
                layout: stored,
                visibleLayout: zoomed,
                zoomed: true
            ),
            hadFocus: true
        )
        #expect(effects == [.focusPane("%1")])
        #expect(state.focusedPaneId == "%1")
        #expect(state.windows.first?.isZoomed == true)
        #expect(state.windows.first?.layout?.panes.count == 2)
        #expect(state.windows.first?.displayLayout?.panes.map(\.paneId) == ["%1"])

        let restored = state.apply(
            .layoutChange(
                windowId: "@0",
                layout: stored,
                visibleLayout: stored,
                zoomed: false
            ),
            hadFocus: true
        )
        #expect(restored.isEmpty)
        #expect(state.focusedPaneId == "%1")
        #expect(state.windows.first?.isZoomed == false)
        #expect(state.windows.first?.displayLayout?.panes.count == 2)
    }

    @Test func windowListRestoresZoomAndVisibleLayout() {
        var state = TmuxControlState()
        let stored = "8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1}"
        let visible = "b25d,80x24,0,0,1"
        let lines = ["@0\t0\t1\t1\t\(stored)\t\(visible)\tzoomed"]
        let effects = state.applyWindowList(lines, hadFocus: true)
        #expect(effects == [.focusPane("%1")])
        #expect(state.windows.first?.name == "zoomed")
        #expect(state.windows.first?.isZoomed == true)
        #expect(state.windows.first?.layout?.panes.count == 2)
        #expect(state.windows.first?.displayLayout?.panes.map(\.paneId) == ["%1"])
    }
}
