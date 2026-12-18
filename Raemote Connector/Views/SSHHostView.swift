import GhosttyTerminal
import SwiftUI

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

    @State private var showingFontSheet = false

    private var session: SSHSession? { store.sessions[key] }

    var body: some View {
        ZStack {
            if let session {
                switch session.state {
                case .connected:
                    ConnectedTerminal(session: session)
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
        .navigationTitle(session?.displayName ?? "SSH")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingFontSheet = true
                } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Terminal Font")

                Button("Disconnect", systemImage: "power") {
                    close()
                }
            }
        }
        .sheet(isPresented: $showingFontSheet) {
            TerminalFontSheet(settings: TerminalFontStore.settings) { settings in
                // Persist first, then push it to the live sessions: a session
                // created while the sheet is open (there is none, but the store
                // outlives this screen) must not read a stale value.
                TerminalFontStore.settings = settings
                store.applyFontSettings(settings)
            }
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
/// `.ignoresSafeArea(.keyboard)` is what keeps the `GeometryReader` at its
/// resting height while the keyboard covers the screen; the lift itself comes
/// from `keyboardWillChangeFrameNotification` and is animated with the
/// keyboard's own duration and curve so the two move together. The slid-up
/// window is clipped to the safe area, so rows that would land behind the
/// navigation bar simply disappear instead of drawing over it.
private struct ConnectedTerminal: View {
    let session: SSHSession

    /// Top edge of the keyboard in screen coordinates. `.infinity` while the
    /// keyboard is down (no overlap, no lift).
    @State private var keyboardTop: CGFloat = .infinity

    /// Bottom edge of the cursor cell in the terminal view's own coordinates.
    /// `nil` while the surface has no cursor to measure.
    @State private var caretBottom: CGFloat?

    var body: some View {
        ZStack {
            // Paints the terminal's own background over the whole screen, so
            // the strips the grid cannot use (behind the status bar, around
            // the home indicator) still read as part of the terminal.
            TerminalBackdrop(surface: session.surface)
                .ignoresSafeArea()
            GeometryReader { proxy in
                let lift = TerminalLift.amount(
                    frame: proxy.frame(in: .global),
                    keyboardTop: keyboardTop,
                    caretBottom: caretBottom
                )
                TerminalSurfaceView(context: session.surface)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .offset(y: -lift)
                    .clipped()
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
        ) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            else { return }
            guard Self.isSoftwareKeyboard(frame) else {
                caretBottom = nil
                withAnimation(Self.animation(from: note.userInfo)) {
                    keyboardTop = .infinity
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
            caretBottom = nil
            withAnimation(Self.animation(from: note.userInfo)) {
                keyboardTop = .infinity
            }
        }
        // The cursor moves as the user types and as output scrolls by, so the
        // lift is not a function of the keyboard alone. While the keyboard is
        // up, follow the cursor; `.task(id:)` stops the loop when the keyboard
        // goes away or the screen does.
        .task(id: keyboardIsUp) {
            guard keyboardIsUp else { return }
            while !Task.isCancelled {
                followCursor()
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        .onAppear { session.surface.isSurfaceVisible = true }
        .onDisappear { session.surface.isSurfaceVisible = false }
    }

    /// Whether the software keyboard covers part of the screen.
    private var keyboardIsUp: Bool { keyboardTop != .infinity }

    /// Bottom edge of the cursor cell in the terminal view's own coordinates.
    ///
    /// `UITerminalView` is a `UITextInput` and its caret rect is the cursor
    /// cell built from the surface's IME point, in view points — the same place
    /// the keyboard's own candidate bar points at.
    private func cursorBottom() -> CGFloat? {
        guard let input = session.surface.attachedPlatformView else { return nil }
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
