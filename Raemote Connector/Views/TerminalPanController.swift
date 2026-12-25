import GhosttyTerminal
import Observation
import UIKit

/// The auto-lift inputs recomputed by the geometry reader, mirrored onto the
/// pan controller so the gesture callback freezes from the current position.
struct TerminalPanMetrics: Equatable {
    var autoLift: CGFloat
    var maxLift: CGFloat
}

/// Owns the lift override for one mounted terminal (the single SSH screen) or
/// one tmux workspace. The state is observable so a two-finger pan immediately
/// moves the view; resetting it on keyboard hide makes the next keyboard
/// presentation follow the caret again.
@MainActor
@Observable
final class TerminalPanController {
    private(set) var state = TerminalPanState()
    @ObservationIgnored private var autoLift: CGFloat = 0
    @ObservationIgnored private var maxLift: CGFloat = 0

    func update(autoLift: CGFloat, maxLift: CGFloat) {
        self.autoLift = autoLift
        self.maxLift = maxLift
    }

    func handlePan(delta: CGFloat, phase: UIGestureRecognizer.State) {
        guard maxLift > 0 || state.isManual else { return }
        switch phase {
        case .began:
            state.begin(autoLift: autoLift)
        case .changed:
            state.pan(by: delta, maxLift: maxLift)
        default:
            break
        }
    }

    func reset() {
        state.reset()
    }

    /// Route a terminal view's two-finger pan into this controller. The
    /// surface view can be created before SwiftUI mounts its wrapper, so
    /// callers retry this whenever the platform view becomes attached.
    func attach(to terminal: TerminalView) {
        guard let terminal = terminal as? SSHTerminalView else { return }
        terminal.onTwoFingerPan = { [weak self] delta, phase in
            self?.handlePan(delta: delta, phase: phase)
        }
    }
}
