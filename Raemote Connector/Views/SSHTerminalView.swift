import GhosttyTerminal
import UIKit

/// The terminal view, with one host addition: a keyboard-dismiss button in the
/// input accessory bar.
///
/// The bar's items come from a closed enum (`TerminalInputAccessoryItem`) that
/// has no "hide keyboard" case, so the button cannot be an item. It is added
/// beside the library's bar instead: this class hands UIKit a container that
/// holds the bar in a narrower slot and puts a circular chevron button in the
/// trailing gap. The bar keeps its own scrolling content, and nothing is hidden
/// behind the button because its slot — not an overlay — ends where the button
/// begins.
///
/// Tapping the terminal itself also toggles the keyboard, but that tap is a
/// real click into the remote program (vim and tmux move their cursor), so a
/// dedicated button is the only safe way to put the keyboard away.
final class SSHTerminalView: UITerminalView {
    private lazy var keyboardDismissBar = KeyboardDismissAccessoryBar(target: self)
    /// Whether the software keyboard is actually on screen. On iPad with an
    /// external keyboard iPadOS asks for an input accessory bar even though no
    /// software keyboard appears; showing ours there just covers the terminal,
    /// so it is only returned while the keyboard frame is keyboard-height.
    private var softwareKeyboardVisible = false
    private var observesSoftwareKeyboard = false

    override var inputAccessoryView: UIView? {
        guard softwareKeyboardVisible, let bar = super.inputAccessoryView else { return nil }
        keyboardDismissBar.install(bar)
        return keyboardDismissBar
    }

    /// A tap on the terminal toggles the software keyboard. With only a
    /// hardware keyboard there is no software keyboard to put away, so a tap
    /// must never resign first responder and cut the hardware keys off; it
    /// only acquires focus when the terminal does not have it yet.
    override func toggleSoftwareKeyboard() {
        if softwareKeyboardVisible {
            resignFirstResponder()
        } else if !isFirstResponder {
            becomeFirstResponder()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            observeSoftwareKeyboardIfNeeded()
        } else {
            setSoftwareKeyboardVisible(false)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func observeSoftwareKeyboardIfNeeded() {
        guard !observesSoftwareKeyboard else { return }
        observesSoftwareKeyboard = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardFrameWillChange),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    @objc private func keyboardFrameWillChange(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return }
        let visible: Bool
        if let screenBounds = window?.windowScene?.screen.bounds {
            visible = TerminalKeyboard.isVisible(frame: frame, screenBounds: screenBounds)
        } else {
            visible = TerminalKeyboard.isVisible(height: frame.height)
        }
        setSoftwareKeyboardVisible(visible)
    }

    @objc private func keyboardWillHide(_: Notification) {
        setSoftwareKeyboardVisible(false)
    }

    private func setSoftwareKeyboardVisible(_ visible: Bool) {
        guard visible != softwareKeyboardVisible else { return }
        softwareKeyboardVisible = visible
        if isFirstResponder {
            reloadInputViews()
        }
    }
}

/// Wraps the library's input accessory bar and appends one button.
///
/// Layout mirrors the bar's own chrome: the slot and the container share the
/// bar's height (52 pt, plus the 8 pt bottom padding the floating glass bar
/// adds on iOS 26), and the button is centred on the visible pill rather than
/// on the padded container. On iOS 26 the pill floats, so the button floats
/// beside it on clear background; earlier the bar is a full-bleed frosted band,
/// so the container paints the same material behind the button and the band
/// stays continuous.
private final class KeyboardDismissAccessoryBar: UIView {
    private static let barHeight: CGFloat = 52
    private static let buttonSize: CGFloat = 36
    private static let gap: CGFloat = 6
    private static let trailingInset: CGFloat = 8

    private weak var target: UIResponder?
    private weak var installedBar: UIView?

    private let slot = UIView()
    private let band = UIVisualEffectView(effect: nil)
    private let dismissButton = UIButton(type: .system)
    private var buttonCenterConstraint: NSLayoutConstraint?
    private var heightValue: CGFloat = KeyboardDismissAccessoryBar.barHeight
    private var bottomPadding: CGFloat = 0

    init(target: UIResponder) {
        self.target = target
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.barHeight))
        autoresizingMask = .flexibleWidth
        backgroundColor = .clear

        if #available(iOS 26, *) {
            // The pill floats; the gap around the button stays clear.
            band.isHidden = true
        } else {
            band.effect = UIBlurEffect(style: .systemUltraThinMaterial)
        }

        band.translatesAutoresizingMaskIntoConstraints = false
        band.isUserInteractionEnabled = false
        addSubview(band)

        slot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(slot)

        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButton.layer.cornerRadius = Self.buttonSize / 2
        dismissButton.layer.cornerCurve = .continuous
        dismissButton.clipsToBounds = true
        dismissButton.tintColor = .label
        dismissButton.backgroundColor = UIColor.systemGray5.withAlphaComponent(0.92)
        dismissButton.setImage(
            UIImage(
                systemName: "keyboard.chevron.compact.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            ),
            for: .normal
        )
        dismissButton.accessibilityLabel = String(localized: "Hide keyboard")
        dismissButton.addTarget(self, action: #selector(hideKeyboard), for: .touchUpInside)
        addSubview(dismissButton)

        let center = dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        buttonCenterConstraint = center

        NSLayoutConstraint.activate([
            // The band starts where the library's bar ends, never behind it:
            // two stacked materials in the same span read as a seam.
            band.leadingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -Self.gap),
            band.trailingAnchor.constraint(equalTo: trailingAnchor),
            band.topAnchor.constraint(equalTo: topAnchor),
            band.bottomAnchor.constraint(equalTo: bottomAnchor),

            slot.leadingAnchor.constraint(equalTo: leadingAnchor),
            slot.topAnchor.constraint(equalTo: topAnchor),
            slot.bottomAnchor.constraint(equalTo: bottomAnchor),
            slot.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -Self.gap),

            dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailingInset),
            dismissButton.widthAnchor.constraint(equalToConstant: Self.buttonSize),
            dismissButton.heightAnchor.constraint(equalToConstant: Self.buttonSize),
            center,
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: heightValue)
    }

    /// Brings the library's bar into the slot. The system asks for the
    /// accessory view repeatedly while the keyboard is up, so this only does
    /// work when the bar or its height actually changed.
    func install(_ bar: UIView) {
        let padding: CGFloat = if #available(iOS 26, *) { 8 } else { 0 }
        let reported = bar.intrinsicContentSize.height
        let height = reported > 0 ? reported : Self.barHeight
        if height != heightValue || padding != bottomPadding {
            heightValue = height
            bottomPadding = padding
            frame.size.height = height
            buttonCenterConstraint?.constant = -padding / 2
            invalidateIntrinsicContentSize()
        }

        guard installedBar !== bar else { return }
        installedBar?.removeFromSuperview()
        installedBar = bar
        bar.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            bar.topAnchor.constraint(equalTo: slot.topAnchor),
            bar.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
        ])
    }

    /// The accessory view only exists while the keyboard is up, so this is
    /// always "put it away" — never a toggle.
    @objc private func hideKeyboard() {
        target?.resignFirstResponder()
    }
}
