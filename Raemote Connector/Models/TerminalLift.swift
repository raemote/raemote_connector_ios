import CoreGraphics

/// How far the SSH terminal slides up when the software keyboard covers part
/// of the screen.
///
/// The keyboard overlap is the ceiling, never the amount: lifting by the whole
/// overlap assumes the cursor sits on the bottom row. Right after `clear` the
/// shell leaves its prompt on the top row instead, and a full lift carried the
/// only line being typed behind the navigation bar. Only the cursor has to stay
/// visible, so the lift is whatever brings the cursor cell just above the
/// keyboard — nothing when it is already there.
///
/// Pure on purpose: the view measures, this decides.
enum TerminalLift {
    /// - Parameters:
    ///   - frame: the terminal's resting frame in screen coordinates.
    ///   - keyboardTop: the keyboard's top edge in screen coordinates,
    ///     `.infinity` while it is down.
    ///   - caretBottom: the cursor cell's bottom edge in terminal-local points,
    ///     or `nil` when the surface has no cursor to measure.
    static func amount(frame: CGRect, keyboardTop: CGFloat, caretBottom: CGFloat?) -> CGFloat {
        let overlap = max(0, frame.maxY - keyboardTop)
        guard overlap > 0, let caretBottom, caretBottom > 0 else { return overlap }
        return min(overlap, max(0, frame.minY + caretBottom - keyboardTop))
    }
}

/// Distinguishes a real on-screen software keyboard from the accessory-only
/// bar iPadOS shows at the bottom when an external keyboard is connected.
///
/// The terminal's input accessory bar is only useful above a software
/// keyboard. Left behind on its own — the hardware-keyboard case — it covers
/// the bottom of the terminal for nothing, so the view hides it unless the
/// keyboard frame is software-keyboard height. Pure so the cutoff is testable
/// without a live keyboard notification.
enum TerminalKeyboard {
    /// The shortest real software keyboard (even floating/split on iPad) is
    /// well over 120 pt; an accessory-only bar is around 50–90 pt including
    /// its bottom padding.
    static let minimumVisibleHeight: CGFloat = 120

    static func isVisible(height: CGFloat) -> Bool {
        height >= minimumVisibleHeight
    }

    /// A keyboard notification frame is in screen coordinates; a hiding
    /// keyboard sits outside the screen even though its height is unchanged,
    /// so intersect before deciding.
    static func isVisible(frame: CGRect, screenBounds: CGRect) -> Bool {
        isVisible(height: frame.intersection(screenBounds).height)
    }
}
