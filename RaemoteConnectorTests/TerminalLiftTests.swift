import CoreGraphics
import Testing
@testable import Raemote_Connector

/// The terminal is 700 pt tall with its bottom edge at 800; the keyboard's top
/// edge is at 500, so the overlap is 300 pt.
struct TerminalLiftTests {
    private let frame = CGRect(x: 0, y: 100, width: 400, height: 700)
    private let keyboardTop: CGFloat = 500

    @Test func keyboardDownNeverLifts() {
        #expect(TerminalLift.amount(frame: frame, keyboardTop: .infinity, caretBottom: 700) == 0)
        #expect(TerminalLift.amount(frame: frame, keyboardTop: 800, caretBottom: 700) == 0)
    }

    @Test func cursorOnTheBottomRowLiftsByTheWholeOverlap() {
        #expect(TerminalLift.amount(frame: frame, keyboardTop: keyboardTop, caretBottom: 700) == 300)
    }

    @Test func cursorAboveTheKeyboardDoesNotMove() {
        // The prompt sits on the top row after `clear`.
        #expect(TerminalLift.amount(frame: frame, keyboardTop: keyboardTop, caretBottom: 20) == 0)
    }

    @Test func cursorInTheMiddleLiftsJustEnough() {
        // Cursor cell bottom on screen: 100 + 450 = 550, i.e. 50 pt too low.
        #expect(TerminalLift.amount(frame: frame, keyboardTop: keyboardTop, caretBottom: 450) == 50)
    }

    @Test func unknownCursorFallsBackToTheWholeOverlap() {
        #expect(TerminalLift.amount(frame: frame, keyboardTop: keyboardTop, caretBottom: nil) == 300)
        #expect(TerminalLift.amount(frame: frame, keyboardTop: keyboardTop, caretBottom: 0) == 300)
    }

    @Test func tmuxWaitsForAKnownCaretInsteadOfLiftingBlindly() {
        #expect(TerminalLift.amount(
            frame: frame,
            keyboardTop: keyboardTop,
            caretBottom: nil,
            unknownLift: false
        ) == 0)
        #expect(TerminalLift.amount(
            frame: frame,
            keyboardTop: keyboardTop,
            caretBottom: 450,
            unknownLift: false
        ) == 50)
    }

    @Test func maximumLiftIsTheKeyboardOverlap() {
        #expect(TerminalLift.maximum(frame: frame, keyboardTop: keyboardTop) == 300)
        #expect(TerminalLift.maximum(frame: frame, keyboardTop: .infinity) == 0)
    }
}

/// A two-finger pan freezes the automatic caret lift, moves the view within
/// its useful range, and is cleared only by the keyboard going away.
struct TerminalPanStateTests {
    @Test func withoutPanTheCaretLiftIsUsed() {
        let state = TerminalPanState()
        #expect(!state.isManual)
        #expect(state.lift(autoLift: 42) == 42)
        #expect(state.lift(autoLift: 0) == 0)
    }

    @Test func panFreezesTheCurrentLiftAndStopsFollowingTheCaret() {
        var state = TerminalPanState()
        state.begin(autoLift: 100)
        #expect(state.isManual)
        #expect(state.lift(autoLift: 250) == 100)
        state.begin(autoLift: 250) // already frozen; a later began cannot move it
        #expect(state.lift(autoLift: 0) == 100)
    }

    @Test func draggingUpMovesTheViewUpAndDraggingDownMovesItDown() {
        var state = TerminalPanState()
        state.begin(autoLift: 100)
        state.pan(by: -40, maxLift: 300)
        #expect(state.lift(autoLift: 0) == 140)
        state.pan(by: 60, maxLift: 300)
        #expect(state.lift(autoLift: 0) == 80)
    }

    @Test func panStaysBetweenTheRestingTopAndTheKeyboardEdge() {
        var state = TerminalPanState()
        state.begin(autoLift: 100)
        state.pan(by: -1000, maxLift: 300)
        #expect(state.lift(autoLift: 0) == 300)
        state.pan(by: 1000, maxLift: 300)
        #expect(state.lift(autoLift: 0) == 0)
    }

    @Test func resetRestoresAutomaticCaretFollowing() {
        var state = TerminalPanState()
        state.begin(autoLift: 100)
        state.pan(by: -40, maxLift: 300)
        state.reset()
        #expect(!state.isManual)
        #expect(state.lift(autoLift: 60) == 60)
    }
}

/// Telling a real software keyboard from iPadOS's accessory-only bar with a
/// hardware keyboard attached.
struct TerminalKeyboardTests {
    private let screen = CGRect(x: 0, y: 0, width: 1180, height: 820)

    @Test func accessoryOnlyBarIsNotASoftwareKeyboard() {
        // An external keyboard on iPad leaves a ~52 pt bar (plus padding) at
        // the bottom, which must not reserve room or show the accessory bar.
        let bar = CGRect(x: 0, y: 740, width: 1180, height: 80)
        #expect(!TerminalKeyboard.isVisible(frame: bar, screenBounds: screen))
    }

    @Test func aRealSoftwareKeyboardIsVisible() {
        let keyboard = CGRect(x: 0, y: 490, width: 1180, height: 330)
        #expect(TerminalKeyboard.isVisible(frame: keyboard, screenBounds: screen))
        #expect(TerminalKeyboard.isVisible(height: 216))
    }

    @Test func aHidingKeyboardFrameBelowTheScreenIsNotVisible() {
        // keyboardWillChangeFrame on hide can keep the height while moving
        // the frame off the bottom edge.
        let offscreen = CGRect(x: 0, y: 820, width: 1180, height: 330)
        #expect(!TerminalKeyboard.isVisible(frame: offscreen, screenBounds: screen))
    }
}
