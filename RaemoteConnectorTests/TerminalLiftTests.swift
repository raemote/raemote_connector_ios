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
}
