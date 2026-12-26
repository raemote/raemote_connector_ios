import Foundation
import GhosttyTerminal
import Testing
@testable import Raemote_Connector

/// tmux control-mode protocol parsing, layout parsing and command encoding.
/// All pure logic — no transport or terminal is needed.
struct TmuxControlParserTests {
    private func feed(_ parser: inout TmuxControlParser, _ chunks: [String]) -> [TmuxControlEvent] {
        var events: [TmuxControlEvent] = []
        for chunk in chunks {
            events.append(contentsOf: parser.feed(Data(chunk.utf8)))
        }
        return events
    }

    @Test func stripsTheDCSPreambleAndPairsAResponseBlock() {
        var parser = TmuxControlParser()
        let events = feed(&parser, [
            "\u{1B}P1000p%begin 1 312 0\r\n",
            "%end 1 312 0\r\n",
            "%session-changed $0 work\r\n",
            "%begin 2 314 1\r\n",
            "line one\r\n",
            "line two\r\n",
            "%end 2 314 1\r\n",
        ])
        #expect(events.contains(.sessionChanged(sessionId: "$0", name: "work")))
        #expect(events.contains(
            .response(cmdNum: 314, lines: ["line one", "line two"], isError: false)
        ))
    }

    @Test func percentLinesInsideACommandBlockStayPayload() {
        var parser = TmuxControlParser()
        let events = feed(&parser, [
            "\u{1B}P1000p%begin 100 7 1\r\n",
            "hello\r\n",
            "%end 1 2 0\r\n",
            "%output %0 fake\r\n",
            "%percent line\r\n",
            "%end 100 7 1\r\n",
        ])
        #expect(events == [.response(
            cmdNum: 7,
            lines: ["hello", "%end 1 2 0", "%output %0 fake", "%percent line"],
            isError: false
        )])
    }

    @Test func errorBlockIsFlaggedAndKeepsOutput() {
        var parser = TmuxControlParser()
        let events = feed(&parser, [
            "%begin 1 7 0\n",
            "can't find window: @9\n",
            "%error 1 7 0\n",
        ])
        #expect(events == [.response(cmdNum: 7, lines: ["can't find window: @9"], isError: true)])
    }

    @Test func aLineSplitAcrossChunksIsReassembled() {
        var parser = TmuxControlParser()
        #expect(feed(&parser, ["%window-ren", "amed @0 ed", "itor\n"]).isEmpty == false)
        #expect(feed(&parser, ["%window-add @1\n"]) == [.windowAdd(windowId: "@1")])
    }

    @Test func outputUnescapesOctalAndPreservesUTF8Bytes() {
        var parser = TmuxControlParser()
        // Raw UTF-8 for 汉 (e6 b1 89) mixed with octal escapes, as tmux sends.
        var bytes = Data("%output %3 ".utf8)
        bytes.append(contentsOf: [0x5C, 0x30, 0x33, 0x33]) // \033
        bytes.append(contentsOf: [0x5B, 0x31, 0x6D]) // [1m
        bytes.append(contentsOf: [0xE6, 0xB1, 0x89])
        bytes.append(contentsOf: [0x5C, 0x30, 0x31, 0x35, 0x0A]) // \015 \n
        let events = parser.feed(bytes)
        #expect(events.count == 1)
        guard case .output(let paneId, let data) = events[0] else {
            Issue.record("expected output event")
            return
        }
        #expect(paneId == "%3")
        let expected = Data([0x1B, 0x5B, 0x31, 0x6D, 0xE6, 0xB1, 0x89, 0x0D])
        #expect(data == expected)
    }

    @Test func notificationsMapToEvents() {
        var parser = TmuxControlParser()
        let events = feed(&parser, [
            "%layout-change @0 a87d,100x30,0,0,0 a87d,100x30,0,0,0 *\n",
            "%window-pane-changed @0 %1\n",
            "%session-window-changed $0 @1\n",
            "%window-renamed @1 zsh\n",
            "%session-renamed main\n",
            "%pane-mode-changed %2\n",
            "%exit done\n",
            "%sessions-changed\n",
        ])
        #expect(events.contains(.layoutChange(
            windowId: "@0",
            layout: "a87d,100x30,0,0,0",
            visibleLayout: "a87d,100x30,0,0,0",
            zoomed: false
        )))
        #expect(events.contains(.windowPaneChanged(windowId: "@0", paneId: "%1")))
        #expect(events.contains(.sessionWindowChanged(sessionId: "$0", windowId: "@1")))
        #expect(events.contains(.windowRenamed(windowId: "@1", name: "zsh")))
        #expect(events.contains(.sessionRenamed(name: "main")))
        #expect(events.contains(.paneModeChanged(paneId: "%2")))
        #expect(events.contains(.exit(reason: "done")))
        #expect(events.contains(.sessionsChanged))
    }

    @Test func zoomedLayoutCarriesVisibleLayoutAndZFlag() {
        var parser = TmuxControlParser()
        let events = feed(&parser, [
            "%layout-change @0 8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1} b25d,80x24,0,0,0 *Z\n",
        ])
        #expect(events == [.layoutChange(
            windowId: "@0",
            layout: "8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1}",
            visibleLayout: "b25d,80x24,0,0,0",
            zoomed: true
        )])
    }

    @Test func plainLinesOutsideABlockBecomeStrayEvents() {
        var parser = TmuxControlParser()
        let events = feed(&parser, ["zsh: tmux: command not found\n"])
        #expect(events == [.stray(line: "zsh: tmux: command not found")])
    }
}

struct TmuxLayoutTests {
    @Test func parsesASinglePane() {
        let layout = TmuxLayout.parse("b25d,80x24,0,0,0")
        #expect(layout?.width == 80)
        #expect(layout?.height == 24)
        #expect(layout?.panes == [
            TmuxPaneRect(paneId: "%0", x: 0, y: 0, width: 80, height: 24)
        ])
    }

    @Test func parsesSideBySidePanes() {
        let layout = TmuxLayout.parse("bb62,159x48,0,0{79x48,0,0,0,79x48,80,0,1}")
        #expect(layout?.panes == [
            TmuxPaneRect(paneId: "%0", x: 0, y: 0, width: 79, height: 48),
            TmuxPaneRect(paneId: "%1", x: 80, y: 0, width: 79, height: 48),
        ])
        guard case .split(let axis, let children) = layout?.root else {
            Issue.record("expected a split root")
            return
        }
        #expect(axis == .horizontal)
        #expect(children.count == 2)
    }

    @Test func parsesNestedSplits() {
        // The observed output of a side-by-side split with the right column
        // stacked vertically.
        let layout = TmuxLayout.parse(
            "d67e,80x24,0,0{40x24,0,0,0,39x24,41,0[39x12,41,0,1,39x11,41,13,2]}"
        )
        #expect(layout?.panes == [
            TmuxPaneRect(paneId: "%0", x: 0, y: 0, width: 40, height: 24),
            TmuxPaneRect(paneId: "%1", x: 41, y: 0, width: 39, height: 12),
            TmuxPaneRect(paneId: "%2", x: 41, y: 13, width: 39, height: 11),
        ])
        guard case .split(let axis, let children) = layout?.root,
              children.count == 2,
              case .split(let innerAxis, let innerChildren) = children[1]
        else {
            Issue.record("expected nested splits")
            return
        }
        #expect(axis == .horizontal)
        #expect(innerAxis == .vertical)
        #expect(innerChildren.count == 2)
    }

    @Test func rejectsMalformedLayouts() {
        #expect(TmuxLayout.parse("") == nil)
        #expect(TmuxLayout.parse("not-a-layout") == nil)
        #expect(TmuxLayout.parse("bb62,80x24,0,0{40x24,0,0,0") == nil)
    }
}

struct TmuxCommandsTests {
    @Test func launchCommandForcesUTF8AndQuotesTheSessionName() {
        #expect(
            TmuxCommands.launchCommand(sessionName: "work")
                == "exec tmux -u -CC new-session -A -s 'work'"
        )
        #expect(
            TmuxCommands.launchCommand(sessionName: "it's")
                == "exec tmux -u -CC new-session -A -s 'it'\\''s'"
        )
    }

    @Test func sessionNameIsSanitizedAndDefaults() {
        #expect(TmuxCommands.sanitizedSessionName("") == "raemote")
        #expect(TmuxCommands.sanitizedSessionName("a b\nc.d:e") == "abcde")
    }

    @Test func sendKeysEncodesHexBytesAndChunks() {
        let data = Data([0x6C, 0x73, 0x0D, 0xE6, 0xB1, 0x89])
        #expect(TmuxCommands.sendKeysCommands(paneId: "%3", data: data) == [
            "send-keys -t %3 -H 6c 73 0d e6 b1 89"
        ])
        let chunks = TmuxCommands.sendKeysCommands(
            paneId: "%3",
            data: Data(repeating: 0x41, count: 5),
            maxBytesPerCommand: 2
        )
        #expect(chunks == [
            "send-keys -t %3 -H 41 41",
            "send-keys -t %3 -H 41 41",
            "send-keys -t %3 -H 41",
        ])
        #expect(TmuxCommands.sendKeysCommands(paneId: "%3", data: Data()).isEmpty)
    }

    @Test func singleLineRemovesNewlines() {
        #expect(TmuxCommands.singleLine("new-window\nkill-server") == "new-window kill-server")
    }

    @Test func cursorRestoresZeroBasedCellsAndVisibility() {
        let cursor = TmuxPaneCursor.parse(["2 6 1"])
        #expect(cursor == TmuxPaneCursor(x: 2, y: 6, visible: true))
        #expect(cursor?.restoreSequence() == Data("\u{1B}[7;3H\u{1B}[?25h".utf8))
        let hidden = TmuxPaneCursor.parse(["0 0 0"])
        #expect(hidden == TmuxPaneCursor(x: 0, y: 0, visible: false))
        #expect(hidden?.restoreSequence() == Data("\u{1B}[1;1H\u{1B}[?25l".utf8))
        #expect(TmuxPaneCursor.parse(["bad"]) == nil)
        #expect(TmuxPaneCursor.parse([]) == nil)
    }
}

@MainActor
struct TmuxWindowFocusTests {
    private func newWindowEvents() -> [TmuxControlEvent] {
        let layout = "bb62,80x24,0,0,3"
        return [
            .sessionWindowChanged(sessionId: "$0", windowId: "@2"),
            .windowAdd(windowId: "@2"),
            .layoutChange(windowId: "@2", layout: layout, visibleLayout: layout, zoomed: false),
        ]
    }

    @Test func newWindowTakesKeyboardFromTheOldHiddenPane() {
        let session = TmuxSession(previewSessionName: "raemote")
        session.debugAssumePaneHasFocus = true
        session.debugHandle(newWindowEvents())
        #expect(session.activeWindowId == "@2")
        #expect(session.focusedPaneId == "%3")
        #expect(session.debugFocusRequests.contains("%3"))
        #expect(!session.debugFocusRequests.contains("%0"))
    }

    @Test func newWindowDoesNotOpenTheKeyboardWithoutFocus() {
        let session = TmuxSession(previewSessionName: "raemote")
        session.debugHandle(newWindowEvents())
        #expect(session.activeWindowId == "@2")
        #expect(session.focusedPaneId == "%3")
        #expect(session.debugFocusRequests.isEmpty)
    }

    @Test func newSplitTakesKeyboardOnceItsPaneExists() {
        let session = TmuxSession(previewSessionName: "raemote")
        session.debugAssumePaneHasFocus = true
        let layout = "bb62,80x24,0,0{40x24,0,0,0,39x24,41,0,3}"
        session.debugHandle([
            .windowPaneChanged(windowId: "@0", paneId: "%3"),
            .layoutChange(windowId: "@0", layout: layout, visibleLayout: layout, zoomed: false),
        ])
        #expect(session.activeWindowId == "@0")
        #expect(session.focusedPaneId == "%3")
        #expect(session.debugFocusRequests.contains("%3"))
        #expect(!session.debugFocusRequests.contains("%0"))
    }

    @Test func switchingKeepsTheOldWindowUntilTheTargetDraws() {
        let session = TmuxSession(previewSessionName: "raemote")
        session.refreshSurfaceVisibility()
        #expect(session.displayedWindowId == "@0")
        #expect(session.panes["%0"]!.state.isSurfaceVisible)
        #expect(!session.panes["%1"]!.state.isSurfaceVisible)
        #expect(!session.panes["%2"]!.state.isSurfaceVisible)

        session.selectWindow("@1")
        #expect(session.activeWindowId == "@1")
        #expect(session.displayedWindowId == "@0")
        #expect(session.panes["%0"]!.state.isSurfaceVisible)
        #expect(session.panes["%1"]!.state.isSurfaceVisible)
        #expect(session.panes["%2"]!.state.isSurfaceVisible)
    }

    @Test func draggingDividerAndTogglingZoomSendCommands() {
        let session = TmuxSession(previewSessionName: "raemote")
        let layout = TmuxLayout.parse("bb62,80x24,0,0{40x24,0,0,0,39x24,41,0,1}")
        let divider = layout?.dividers.first
        #expect(divider != nil)
        session.resizePane(divider!, by: 2)
        session.resizePane(divider!, by: -1)
        session.resizePane(divider!, by: 0)
        session.toggleZoom()
        #expect(session.debugSentCommands == [
            "resize-pane -t %0 -R 2",
            "resize-pane -t %0 -L 1",
            "resize-pane -Z -t %0",
        ])
    }
}

@MainActor
struct RecentSSHTmuxTests {
    @Test func remembersTmuxKindAndSessionName() {
        let suite = "RecentSSHTmuxTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = RecentSSHStore(defaults: defaults)
        store.record(nodeId: "server-a", username: "alice", kind: .tmux, tmuxSession: "work")

        let reloaded = RecentSSHStore(defaults: defaults)
        let entry = reloaded.entry(nodeId: "server-a", username: "alice")
        #expect(entry?.kind == "tmux")
        #expect(entry?.tmuxSession == "work")

        store.record(nodeId: "server-a", username: "alice")
        #expect(store.entry(nodeId: "server-a", username: "alice")?.kind == "shell")
    }
}

/// Terminal query answers Ghostty writes back must never be typed into a tmux
/// pane as user input.
struct TmuxTerminalResponseTests {
    private func strip(_ text: String) -> (kept: String, dropped: String) {
        let result = TmuxTerminalResponses.stripping(from: Data(text.utf8))
        return (
            String(decoding: result.kept, as: UTF8.self),
            String(decoding: result.dropped, as: UTF8.self)
        )
    }

    @Test func dropsDeviceAttributeResponses() {
        #expect(strip("\u{1B}[?62;22;52c").kept.isEmpty)
        #expect(strip("\u{1B}[>0;10;1c").kept.isEmpty)
        #expect(strip("abc\u{1B}[?62;22;52cdef").kept == "abcdef")
    }

    @Test func dropsModeCursorAndKeyboardReplies() {
        #expect(strip("\u{1B}[?2004;2$y").kept.isEmpty)
        #expect(strip("\u{1B}[12;40R").kept.isEmpty)
        #expect(strip("\u{1B}[?12;40R").kept.isEmpty)
        #expect(strip("\u{1B}[0n").kept.isEmpty)
        #expect(strip("\u{1B}[?1u").kept.isEmpty)
        #expect(strip("\u{1B}]11;rgb:0000/0000/0000\u{07}").kept.isEmpty)
        #expect(strip("\u{1B}]4;1;rgb:ffff/ffff/ffff\u{1B}\\").kept.isEmpty)
        #expect(strip("\u{1B}P>|ghostty 1.0\u{1B}\\").kept.isEmpty)
        #expect(strip("\u{1B}P1$r0m\u{1B}\\").kept.isEmpty)
    }

    @Test func keepsTypedInputAndEscapeKeys() {
        #expect(strip("man ls\r").kept == "man ls\r")
        #expect(strip("\u{1B}[A").kept == "\u{1B}[A")
        #expect(strip("\u{1B}").kept == "\u{1B}")
        #expect(strip("\u{1B}[200~paste\u{1B}[201~").kept == "\u{1B}[200~paste\u{1B}[201~")
    }
}
