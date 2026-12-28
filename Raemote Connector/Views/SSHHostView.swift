import GhosttyTerminal
import Observation
import SwiftUI
import UIKit

/// The full-screen SSH terminal.
///
/// The shell itself lives in `SSHSessionStore`, not here: leaving this screen
/// (to open a web app or another shell) hides the terminal surface but keeps
/// the iroh stream and the SSH channel alive. Coming back reattaches to the
/// same in-memory terminal, with its scrollback intact.
struct SSHHostView: View {
    let key: SSHSessionKey
    let store: SSHSessionStore

    @Environment(\.dismiss) private var dismiss

    @State private var showingSettings = false
    @State private var showingShortcuts = true

    private var session: SSHSession? { store.sessions[key] }

    var body: some View {
        ZStack {
            if let session {
                switch session.state {
                case .connected:
                    ConnectedTerminal(surface: session.surface, showingShortcuts: $showingShortcuts)
                case .connecting:
                    VStack(spacing: RaemoteMetrics.spacing) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Starting SSH session…")
                            .font(.headline)
                        Text(session.username)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                case .failed(let reason):
                    ScrollView {
                        VStack(spacing: RaemoteMetrics.spacing) {
                            RaemoteIcon(
                                systemName: "terminal",
                                color: .orange,
                                size: RaemoteMetrics.iconSizeLarge
                            )
                            Text(session.hasConnected ? "SSH session failed" : "SSH login failed")
                                .font(.headline)
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 24)
                            RaemotePrimaryButton("Close") { close() }
                                .frame(maxWidth: 200)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    }
                case .closed(let reason):
                    VStack(spacing: RaemoteMetrics.spacing) {
                        RaemoteIcon(
                            systemName: "terminal",
                            color: .orange,
                            size: RaemoteMetrics.iconSizeLarge
                        )
                        Text("SSH session ended")
                            .font(.headline)
                        Text(reason.isEmpty ? String(localized: "The server closed the connection.") : reason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 32)
                        RaemotePrimaryButton("Close") { close() }
                            .frame(maxWidth: 200)
                    }
                    .padding()
                }
            } else {
                VStack(spacing: RaemoteMetrics.spacing) {
                    RaemoteIcon(
                        systemName: "terminal",
                        color: .orange,
                        size: RaemoteMetrics.iconSizeLarge
                    )
                    Text("SSH session closed")
                        .foregroundStyle(.secondary)
                    RaemoteSecondaryButton("Done") { dismiss() }
                        .frame(maxWidth: 200)
                }
            }
        }
        // The terminal manages keyboard avoidance itself (it slides the
        // viewport instead of resizing the grid); keep the whole destination
        // at its resting height rather than letting the navigation stack
        // shrink it to the visible area when the keyboard comes up.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .navigationTitle(session?.displayName ?? "SSH")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Terminal Settings")

                Button {
                    showingShortcuts.toggle()
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(showingShortcuts ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel(
                    showingShortcuts
                        ? String(localized: "Hide shortcut bar")
                        : String(localized: "Show shortcut bar")
                )
            }
        }
        .sheet(isPresented: $showingSettings) {
            TerminalSettingsSheet(
                settings: TerminalFontStore.settings,
                appearanceMode: TerminalAppearanceStore.shared.mode,
                onFontChange: { settings in
                    // Persist first, then push it to the live sessions: a session
                    // created while the sheet is open (there is none, but the store
                    // outlives this screen) must not read a stale value.
                    TerminalFontStore.settings = settings
                    store.applyFontSettings(settings)
                },
                onAppearanceChange: { mode in
                    TerminalAppearanceStore.shared.mode = mode
                }
            )
        }
    }

    private func close() {
        store.close(key)
        dismiss()
    }
}

/// The live terminal, laid out inside the safe area and slid up as a whole
/// when the software keyboard appears.
///
/// Two rules shape this:
///
/// 1. The grid never touches the work area the system overlays. Its top row
///    starts below the status bar/notch and the navigation bar, so output is
///    always legible — that is what a bare `TerminalSurfaceView` with
///    `.ignoresSafeArea()` got wrong.
/// 2. The keyboard must not resize the grid. A smaller frame makes
///    `UITerminalView` call `fitToSize()`, which reports new rows over SSH and
///    forces the remote program to redraw (full-screen apps flicker, vim
///    re-wraps, the shell reprints its prompt). Instead the terminal keeps its
///    resting height and slides up, and the program on the other end is never
///    told the window changed. How far it slides is decided by the cursor, not
///    by the keyboard: only the line being typed has to stay visible, so a
///    shell whose prompt sits at the top (right after `clear`) does not move
///    at all.
///
/// `.ignoresSafeArea(.keyboard)` keeps the destination at its resting height
/// while the keyboard covers the screen, and the measured resting frame is
/// frozen as well: a NavigationStack can still propose a shorter height when
/// the keyboard comes up, and letting that reach `UITerminalView` would
/// resize the grid after all. The lift itself comes from
/// `keyboardWillChangeFrameNotification` and is animated with the keyboard's
/// own duration and curve so the two move together. The slid-up window is
/// clipped to the safe area, so rows that would land behind the navigation bar
/// simply disappear instead of drawing over it.
struct ConnectedTerminal: View {
    let surface: TerminalViewState
    @Binding var showingShortcuts: Bool

    /// Top edge of the keyboard in screen coordinates. `.infinity` while the
    /// keyboard is down (no overlap, no lift).
    @State private var keyboardTop: CGFloat = .infinity

    /// Bottom edge of the cursor cell in the terminal view's own coordinates.
    /// `nil` while the surface has no cursor to measure.
    @State private var caretBottom: CGFloat?

    /// Two-finger pan position override; nil follows the caret.
    @State private var pan = TerminalPanController()

    /// The terminal's resting frame in screen coordinates, kept while the
    /// keyboard is over the screen. Rotation and split-view resizes change the
    /// width and update it; a height-only shrink is the keyboard and must not.
    @State private var restingFrame: CGRect = .zero

    var body: some View {
        ZStack {
            // Paints the terminal's own background over the whole screen, so
            // the strips the grid cannot use (behind the status bar, around
            // the home indicator) still read as part of the terminal.
            TerminalBackdrop(surface: surface)
                .ignoresSafeArea()
            GeometryReader { proxy in
                let currentFrame = proxy.frame(in: .global)
                let frame = restingFrame == .zero ? currentFrame : restingFrame
                let autoLift = TerminalLift.amount(
                    frame: frame,
                    keyboardTop: keyboardTop,
                    caretBottom: caretBottom
                )
                let maxLift = TerminalLift.maximum(frame: frame, keyboardTop: keyboardTop)
                let lift = pan.state.lift(autoLift: autoLift)
                let metrics = TerminalPanMetrics(autoLift: autoLift, maxLift: maxLift)
                TerminalSurfaceView(context: surface)
                    .frame(width: frame.width, height: frame.height)
                    .offset(y: -lift)
                    .clipped()
                    .onAppear {
                        settleRestingFrame(currentFrame)
                        pan.update(autoLift: metrics.autoLift, maxLift: metrics.maxLift)
                        attachTwoFingerPan()
                    }
                    .onChange(of: currentFrame) { _, new in
                        settleRestingFrame(new)
                    }
                    .onChange(of: metrics) { _, new in
                        pan.update(autoLift: new.autoLift, maxLift: new.maxLift)
                        // SwiftUI may deliver onAppear before the platform
                        // view is attached; retry once the keyboard metrics
                        // exist so the gesture callback is never left unset.
                        attachTwoFingerPan()
                    }
            }
            if showingShortcuts {
                TerminalShortcutBar(surface: surface) {
                    showingShortcuts = false
                }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.easeInOut(duration: 0.18), value: showingShortcuts)
        .onChange(of: keyboardTop) { _, new in
            // A manual pan position lasts only for this keyboard presentation:
            // hiding the keyboard puts following-the-caret back in charge for
            // the next time it opens.
            if new == .infinity { pan.reset() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
        ) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            else { return }
            guard Self.isSoftwareKeyboard(frame) else {
                // Change both in one animation transaction. Clearing the caret
                // while the old keyboardTop is still finite makes
                // TerminalLift.amount treat the unknown caret as the full
                // overlap, which flashes the view upward before it settles.
                withAnimation(Self.animation(from: note.userInfo)) {
                    keyboardTop = .infinity
                    caretBottom = nil
                }
                return
            }
            caretBottom = cursorBottom()
            withAnimation(Self.animation(from: note.userInfo)) {
                keyboardTop = frame.minY
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
        ) { note in
            // Same one-transaction rule as the non-software frame above: never
            // leave a nil caret paired with a finite keyboard top.
            withAnimation(Self.animation(from: note.userInfo)) {
                keyboardTop = .infinity
                caretBottom = nil
            }
        }
        // The cursor moves as the user types and as output scrolls by, so the
        // lift is not a function of the keyboard alone. While the keyboard is
        // up, follow the cursor; `.task(id:)` stops the loop when the keyboard
        // goes away or the screen does.
        .task(id: keyboardIsUp) {
            guard keyboardIsUp else { return }
            attachTwoFingerPan()
            while !Task.isCancelled {
                followCursor()
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        .onAppear { surface.isSurfaceVisible = true }
        .onDisappear { surface.isSurfaceVisible = false }
    }

    /// Whether the software keyboard covers part of the screen.
    private var keyboardIsUp: Bool { keyboardTop != .infinity }

    /// Record a full-size resting frame, ignoring the keyboard's height-only
    /// shrink (and its animated return) so the terminal grid never resizes.
    private func settleRestingFrame(_ frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        if restingFrame == .zero
            || frame.width != restingFrame.width
            || frame.height > restingFrame.height
        {
            restingFrame = frame
        }
    }

    private func attachTwoFingerPan() {
        guard let terminal = surface.attachedPlatformView else { return }
        pan.attach(to: terminal)
    }

    /// Bottom edge of the cursor cell in the terminal view's own coordinates.
    ///
    /// `UITerminalView` is a `UITextInput` and its caret rect is the cursor
    /// cell built from the surface's IME point, in view points — the same place
    /// the keyboard's own candidate bar points at.
    private func cursorBottom() -> CGFloat? {
        guard let input = surface.attachedPlatformView else { return nil }
        let rect = input.caretRect(for: input.endOfDocument)
        return rect.height > 0 ? rect.maxY : nil
    }

    /// Keeps `caretBottom` in step with a terminal that scrolls or redraws.
    /// Only an actual change animates, so standing still costs no layout.
    private func followCursor() {
        let bottom = cursorBottom()
        guard bottom != caretBottom else { return }
        withAnimation(.easeOut(duration: 0.12)) {
            caretBottom = bottom
        }
    }

    /// The accessory-only bar of a hardware keyboard is not a keyboard the
    /// grid should make room for; only a real software keyboard is.
    private static func isSoftwareKeyboard(_ frame: CGRect) -> Bool {
        let screenBounds = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.bounds
        if let screenBounds {
            return TerminalKeyboard.isVisible(frame: frame, screenBounds: screenBounds)
        }
        return TerminalKeyboard.isVisible(height: frame.height)
    }

    /// The keyboard's own animation, so the terminal slides in step with it.
    private static func animation(from info: [AnyHashable: Any]?) -> Animation? {
        guard let info,
              let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
              duration > 0
        else { return nil }
        let rawCurve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? 7
        switch UIView.AnimationCurve(rawValue: rawCurve) {
        case .easeIn: return .easeIn(duration: duration)
        case .easeOut: return .easeOut(duration: duration)
        case .linear: return .linear(duration: duration)
        // Curve 7 (the keyboard's private one) and anything unknown: the
        // documented keyboard timing reads as an ease-in-out in practice.
        case .easeInOut, .none: return .easeInOut(duration: duration)
        @unknown default: return .easeInOut(duration: duration)
        }
    }
}

/// Fills the screen with the terminal's own background color — the effective
/// config background, or the one a program set with OSC 11 — so the areas the
/// grid is not allowed to use (behind the status bar, around the home
/// indicator) read as part of the terminal rather than as the window.
private struct TerminalBackdrop: View {
    @ObservedObject var surface: TerminalViewState

    var body: some View {
        Color(
            red: Double(surface.backgroundColor.red) / 255,
            green: Double(surface.backgroundColor.green) / 255,
            blue: Double(surface.backgroundColor.blue) / 255
        )
    }
}
