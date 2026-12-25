import GhosttyTerminal
import UIKit

/// The SSH terminal's platform view. Its one host addition is a two-finger
/// pan recognizer: while the keyboard is up, the screen can be slid anywhere
/// between its top and the keyboard edge to inspect output, without resizing
/// the surface or telling the remote program its window changed.
final class SSHTerminalView: UITerminalView {
    /// Vertical finger translation in view points and the recognizer phase.
    /// Translation is incremental: each `.changed` is the movement since the
    /// previous callback.
    var onTwoFingerPan: ((CGFloat, UIGestureRecognizer.State) -> Void)?

    private var twoFingerPan: UIPanGestureRecognizer?
    private let panDelegate = TwoFingerPanDelegate()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, twoFingerPan == nil else { return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = panDelegate
        addGestureRecognizer(pan)
        twoFingerPan = pan
        // SSH font size comes from the font controls, not two-finger pinch;
        // reserve the two-finger gesture for panning the view.
        for case let pinch as UIPinchGestureRecognizer in gestureRecognizers ?? [] {
            removeGestureRecognizer(pinch)
        }
    }

    @objc private func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            onTwoFingerPan?(0, .began)
        case .changed:
            let translation = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            onTwoFingerPan?(translation.y, .changed)
        case .ended, .cancelled, .failed:
            onTwoFingerPan?(0, gesture.state)
        default:
            break
        }
    }
}

/// Lets the two-finger pan run alongside any other recognizer that accepts
/// two touches. The view itself is already the delegate for the library's own
/// recognizers, so this one travels with the pan recognizer.
private final class TwoFingerPanDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
