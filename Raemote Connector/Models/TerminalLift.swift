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
    ///   - unknownLift: what an unknown caret means. The single SSH screen
    ///     lifts by the whole overlap so a prompt can never be hidden while
    ///     the surface is still measuring. A newly created tmux pane is
    ///     mounted behind the active window, so assuming the full lift would
    ///     snap the view down by the keyboard height once its top-row prompt
    ///     is measured; tmux instead waits for a real caret.
    static func amount(
        frame: CGRect,
        keyboardTop: CGFloat,
        caretBottom: CGFloat?,
        unknownLift: Bool = true
    ) -> CGFloat {
        let overlap = maximum(frame: frame, keyboardTop: keyboardTop)
        guard overlap > 0 else { return 0 }
        guard let caretBottom, caretBottom > 0 else { return unknownLift ? overlap : 0 }
        return min(overlap, max(0, frame.minY + caretBottom - keyboardTop))
    }

    /// The furthest the terminal can usefully slide up: bring its bottom row
    /// to the keyboard's top edge. Past that the lifted view only opens a
    /// blank gap; zero while the keyboard is down.
    static func maximum(frame: CGRect, keyboardTop: CGFloat) -> CGFloat {
        guard keyboardTop.isFinite else { return 0 }
        return max(0, frame.maxY - keyboardTop)
    }
}

/// The SSH view's lift while the keyboard is up.
///
/// Normally the lift follows the caret (``TerminalLift/amount``). A two-finger
/// pan freezes that automatic lift and lets the user slide the view anywhere
/// between its resting top and the keyboard edge; the frozen position stops
/// changing with the caret until the keyboard hides, which resets it for the
/// next keyboard presentation.
struct TerminalPanState: Equatable {
    private(set) var manualLift: CGFloat?

    var isManual: Bool { manualLift != nil }

    func lift(autoLift: CGFloat) -> CGFloat {
        manualLift ?? autoLift
    }

    /// Freeze at the lift currently on screen. A no-op after a pan has already
    /// frozen the position.
    mutating func begin(autoLift: CGFloat) {
        guard manualLift == nil else { return }
        manualLift = autoLift
    }

    /// Move the view by a finger translation: dragging up (negative `delta`)
    /// slides the view further up. Clamped between the resting top and the
    /// keyboard edge so no blank gap opens.
    mutating func pan(by delta: CGFloat, maxLift: CGFloat) {
        guard let current = manualLift else { return }
        manualLift = min(max(current - delta, 0), max(0, maxLift))
    }

    mutating func reset() {
        manualLift = nil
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
