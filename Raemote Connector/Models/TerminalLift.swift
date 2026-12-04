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
