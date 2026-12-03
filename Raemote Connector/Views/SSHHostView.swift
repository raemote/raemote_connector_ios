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

    private var session: SSHSession? { store.sessions[key] }

    var body: some View {
        ZStack {
            if let session {
                switch session.state {
                case .connected:
                    ConnectedTerminal(session: session)
                case .connecting:
                    VStack(spacing: 16) {
                        ProgressView()
                        Text("Starting SSH session as \(session.username)…")
                            .foregroundStyle(.secondary)
                        Text("Waiting for the shell to answer.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                case .failed(let reason), .closed(let reason):
                    VStack(spacing: 12) {
                        Image(systemName: "terminal")
                            .font(.largeTitle)
                        Text("SSH session ended")
                            .font(.headline)
                        Text(reason.isEmpty ? "The server closed the connection." : reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Close") { close() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "terminal")
                        .font(.largeTitle)
                    Text("SSH session closed")
                        .foregroundStyle(.secondary)
                    Button("Done") { dismiss() }
                }
            }
        }
        .navigationTitle(session?.displayName ?? "SSH")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Disconnect", systemImage: "power") {
                    close()
                }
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
///    resting height and slides up by exactly the keyboard overlap, so the
///    line being typed sits just above the keyboard and the program on the
///    other end is never told the window changed.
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

    var body: some View {
        ZStack {
            // Paints the terminal's own background over the whole screen, so
            // the strips the grid cannot use (behind the status bar, around
            // the home indicator) still read as part of the terminal.
            TerminalBackdrop(surface: session.surface)
                .ignoresSafeArea()
            GeometryReader { proxy in
                let lift = max(0, proxy.frame(in: .global).maxY - keyboardTop)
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
            withAnimation(Self.animation(from: note.userInfo)) {
                keyboardTop = frame.minY
            }
        }
        .onAppear { session.surface.isSurfaceVisible = true }
        .onDisappear { session.surface.isSurfaceVisible = false }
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
