import Foundation
import Testing
@testable import Raemote_Connector

struct TmuxPaneStateTests {
    @Test func queryAsksForCursorAndAllRestoredModes() {
        #expect(
            TmuxCommands.paneStateCommand(paneId: "%3")
                == "display-message -p -t %3 '#{cursor_x} #{cursor_y} #{cursor_flag} #{alternate_on} #{bracket_paste_flag} #{mouse_standard_flag} #{mouse_button_flag} #{mouse_all_flag} #{mouse_utf8_flag} #{mouse_sgr_flag} #{keypad_cursor_flag} #{keypad_flag} #{insert_flag}'"
        )
    }

    @Test func parsesARealTmux38Reply() {
        // Captured from tmux 3.8a with alternate screen, bracketed paste,
        // mouse 1000 + SGR 1006 and application cursor keys enabled, cursor
        // hidden at column 11 row 0.
        let state = TmuxPaneState.parse(["11 0 0 1 1 1 0 0 0 1 1 0 0"])
        #expect(state?.cursor == TmuxPaneCursor(x: 11, y: 0, visible: false))
        #expect(state?.modes.alternateScreen == true)
        #expect(state?.modes.bracketedPaste == true)
        #expect(state?.modes.mouseStandard == true)
        #expect(state?.modes.mouseButton == false)
        #expect(state?.modes.mouseAll == false)
        #expect(state?.modes.mouseUTF8 == false)
        #expect(state?.modes.mouseSGR == true)
        #expect(state?.modes.cursorKeysApplication == true)
        #expect(state?.modes.keypadApplication == false)
        #expect(state?.modes.insertMode == false)
    }

    @Test func snapshotSelectsAlternateScreenBeforePaintingAndRestoresModesAfter() {
        let state = TmuxPaneState.parse(["2 6 0 1 1 1 0 0 0 1 1 1 0"])
        #expect(state != nil)
        let expected = "\u{1B}[?1049h\u{1B}[2J\u{1B}[Halpha\u{1B}[2;1Hbeta\u{1B}[0m"
            + "\u{1B}[7;3H\u{1B}[?25l"
            + "\u{1B}[?2004h"
            + "\u{1B}[?1000h\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1005l\u{1B}[?1006h"
            + "\u{1B}[?1h\u{1B}=\u{1B}[4l"
        #expect(state?.snapshotSequence(lines: ["alpha", "beta"]) == Data(expected.utf8))
    }

    @Test func primaryScreenSnapshotLeavesAlternateModeAndClearsStaleModes() {
        let state = TmuxPaneState.parse(["0 0 1 0 0 0 0 0 0 0 0 0 0"])
        let expected = "\u{1B}[?1049l\u{1B}[2J\u{1B}[H$ \u{1B}[0m"
            + "\u{1B}[1;1H\u{1B}[?25h"
            + "\u{1B}[?2004l"
            + "\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1005l\u{1B}[?1006l"
            + "\u{1B}[?1l\u{1B}>\u{1B}[4l"
        #expect(state?.snapshotSequence(lines: ["$ "]) == Data(expected.utf8))
    }

    @Test func rejectsIncompleteOrMalformedReplies() {
        #expect(TmuxPaneState.parse([]) == nil)
        #expect(TmuxPaneState.parse(["1 2 1 1 1"]) == nil)
        #expect(TmuxPaneState.parse(["bad 2 1 1 1 1 0 0 0 1 1 0 0"]) == nil)
        #expect(TmuxPaneModes.parse(tokens: ["1", "1"]) == nil)
    }
}
