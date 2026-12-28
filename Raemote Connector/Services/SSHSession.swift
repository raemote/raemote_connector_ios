import CoreGraphics
import Foundation
import GhosttyTerminal
import NIOSSH
import SwiftUI

/// Thread-safe hand-off between libghostty's input callbacks (which can fire on
/// its own IO thread) and the transport. A small box avoids capturing `self`
/// inside `InMemoryTerminalSession`'s closures before initialization finishes.
private final class SSHIOHandlers: @unchecked Sendable {
    private let lock = NSLock()
    private var inputHandler: ((Data) -> Void)?
    private var resizeHandler: ((Int, Int) -> Void)?

    var input: ((Data) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return inputHandler
    }

    var resize: ((Int, Int) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return resizeHandler
    }

    func set(input: ((Data) -> Void)?, resize: ((Int, Int) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        inputHandler = input
        resizeHandler = resize
    }
}

/// One live SSH session, created when the user logs in and destroyed when the
/// session ends, the user disconnects, or the app leaves the foreground.
///
/// It owns the terminal model (an `InMemoryTerminalSession`, whose bytes are
/// delivered by `SSHTransport`) and the transport. The terminal model is kept
/// by this object, not by the SwiftUI view, so going back (or switching to
/// another app/server) hides the screen without killing the shell — that is
/// what makes returning to it resume the same session with scrollback intact.
@MainActor
@Observable
final class SSHSession {
    enum State {
        case connecting
        case connected
        case failed(String)
        case closed(String)
    }

    let key: SSHSessionKey
    /// The terminal's view state lives here, not in the SwiftUI view, so
    /// leaving the screen can hide the surface without destroying its grid,
    /// scrollback or in-memory session.
    let surface = TerminalViewState(theme: .raemote)
    let username: String
    let displayName: String
    private(set) var state: State = .connecting
    /// Whether the shell ever reached the connected state, so the UI can say
    /// "login failed" rather than "session ended".
    private(set) var hasConnected = false

    /// Whether this session is still (or still becoming) a live shell that can
    /// be resumed rather than a dead one awaiting dismissal.
    var isLive: Bool {
        switch state {
        case .connecting, .connected: return true
        case .failed, .closed: return false
        }
    }

    /// Bytes from sshd go into the terminal model. The SwiftUI surface calls
    /// `receive` through this closure before it is mounted, so nothing is lost.
    let onOutput: (Data) -> Void
    /// Bytes typed by the user go out over the transport.
    var onInput: ((Data) -> Void)?
    var onResize: ((Int, Int) -> Void)?

    private var transport: SSHTransport?
    /// A specific auth/transport error must survive the stream teardown that
    /// follows it; otherwise the generic "server closed the connection" would
    /// replace the one message that explains what actually went wrong.
    private var failureReason: String?
    private let onFinished: (SSHSessionKey) -> Void

    init(
        key: SSHSessionKey,
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        displayName: String,
        stream: IrohService.SSHStream,
        columns: Int,
        rows: Int,
        onFinished: @escaping (SSHSessionKey) -> Void
    ) async throws {
        self.key = key
        self.username = username
        self.displayName = displayName
        self.onFinished = onFinished
        self.onInput = nil
        self.onResize = nil
        self.transport = nil

        // The terminal emulator is created first: NIOSSH can start emitting
        // output (a banner, or an error) before the SwiftUI surface exists.
        // Its closures capture only the handler box, never `self` mid-init.
        let handlers = SSHIOHandlers()
        let terminal = InMemoryTerminalSession { data in
            handlers.input?(data)
        } resize: { viewport in
            handlers.resize?(Int(viewport.columns), Int(viewport.rows))
        }
        onOutput = { data in terminal.receive(data) }
        surface.configuration = TerminalSurfaceOptions(backend: .inMemory(terminal))
        // The saved font is applied before the surface exists, so the first
        // paint already has it: the emulator reads the controller's config when
        // it builds the grid (a surface-level font size would instead be
        // re-applied on every reattach).
        applyFontSettings(TerminalFontStore.settings)
        // The shortcut bar is a floating overlay owned by the SSH screen, not
        // UIKit's keyboard accessory. Hiding the accessory bar keeps it from
        // covering the terminal and from collapsing with the keyboard.
        surface.inputAccessoryItems = []
        // The host view only adds the two-finger pan that slides the view
        // while the keyboard is up; keyboard avoidance still never resizes
        // the terminal surface.
        surface.makePlatformView = { SSHTerminalView(frame: .zero) }

        do {
            let transport = try await SSHTransport(
                stream: stream,
                username: username,
                password: password,
                privateKey: privateKey,
                columns: columns,
                rows: rows,
                onData: { [weak self] data in
                    Task { @MainActor in self?.onOutput(data) }
                },
                onStatus: { [weak self] status in
                    Task { @MainActor in
                        guard let self else { return }
                        switch status {
                        case .connected:
                            self.hasConnected = true
                            self.state = .connected
                            ConnectionLog.shared.append("SSH shell connected as \(self.username)", nodeId: self.key.nodeId)
                        case .failed(let reason):
                            // The transport already picks the most specific
                            // failure; keep the first one even if a teardown
                            // status races in behind it.
                            let resolved = self.failureReason ?? reason
                            self.failureReason = resolved
                            self.state = .failed(resolved)
                            ConnectionLog.shared.append("SSH failed: \(resolved)", nodeId: self.key.nodeId)
                        case .closed(let reason):
                            if let failure = self.failureReason {
                                self.state = .failed(failure)
                            } else {
                                self.state = .closed(reason)
                            }
                            ConnectionLog.shared.append("SSH closed: \(reason)", nodeId: self.key.nodeId)
                        }
                    }
                }
            )
            self.transport = transport
            let input: (Data) -> Void = { data in transport.send(data) }
            let resize: (Int, Int) -> Void = { columns, rows in
                transport.resize(columns: columns, rows: rows)
            }
            onInput = input
            onResize = resize
            handlers.set(
                input: { data in Task { @MainActor in input(data) } },
                resize: { columns, rows in
                    Task { @MainActor in resize(columns, rows) }
                }
            )
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Switches every piece of this session to the given half of the terminal
    /// theme. Configuration only: the shell and scrollback stay untouched.
    func applyAppearance(_ scheme: TerminalScheme) {
        surface.adopt(colorScheme: scheme.colorScheme)
    }

    /// Applies a font choice to this session's terminal, without touching the
    /// session itself.
    ///
    /// A font is *configuration*, not part of the surface's identity: the
    /// emulator re-resolves its fonts, re-measures the cell grid and reports a
    /// new size (which the remote program hears as a window change), while the
    /// shell, the scrollback and any full-screen program keep running. That is
    /// why this is a config update rather than a rebuild — nothing is replayed
    /// and nothing is lost.
    ///
    /// Safe to call before the surface exists (the controller keeps the config
    /// and the surface is built from it) and on a hidden session.
    func applyFontSettings(_ settings: TerminalFontSettings) {
        // Ignores the "did anything change" answer: an unchanged configuration
        // still deserves the reset below.
        surface.setTerminalConfiguration(settings.configuration())
        // Pinching (or ⌘+/⌘−) sets the *surface's* own font size, which the
        // emulator prefers over the config. Clearing it is what makes the size
        // just chosen visible instead of a silent no-op — the sheet, after all,
        // shows the chosen number, so the terminal must show the same one.
        surface.performBindingAction("reset_font_size")
    }

    /// Called when the user dismisses the session: stop pumping bytes and
    /// close the iroh stream. The terminal object stays alive until the view
    /// is gone, which is fine — it is only a grid of text.
    func end() {
        transport?.close()
        transport = nil
        onFinished(key)
    }
}
