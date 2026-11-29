import Foundation
import GhosttyTerminal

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

/// One live SSH session, created when the user taps "SSH Shell" and destroyed
/// when they leave the session screen.
///
/// It owns the terminal model (an `InMemoryTerminalSession`, whose bytes are
/// delivered by `SSHTransport`) and the transport. The terminal model is kept
/// by this object, not by the SwiftUI view, so a view can be torn down and
/// rebuilt without killing the shell — that is what makes switching to another
/// app and back feel like a suspended session rather than a logout.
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
    let surface = TerminalViewState()
    let username: String
    let displayName: String
    private(set) var state: State = .connecting

    /// Bytes from sshd go into the terminal model. The SwiftUI surface calls
    /// `receive` through this closure before it is mounted, so nothing is lost.
    let onOutput: (Data) -> Void
    /// Bytes typed by the user go out over the transport.
    var onInput: ((Data) -> Void)?
    var onResize: ((Int, Int) -> Void)?

    private var transport: SSHTransport?
    private let onFinished: (SSHSessionKey) -> Void

    init(
        key: SSHSessionKey,
        username: String,
        password: String,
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
        surface.inputAccessoryItems = [
            .esc, .tab, .ctrl, .alt,
            .divider,
            .arrowLeft, .arrowUp, .arrowDown, .arrowRight,
            .divider,
            .symbol("|"), .symbol("/"), .symbol("~"),
            .paste,
        ]

        do {
            let transport = try await SSHTransport(
                stream: stream,
                username: username,
                password: password,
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
                            self.state = .connected
                        case .failed(let reason):
                            self.state = .failed(reason)
                        case .closed(let reason):
                            self.state = .closed(reason)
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

    /// Called when the user dismisses the session: stop pumping bytes and
    /// close the iroh stream. The terminal object stays alive until the view
    /// is gone, which is fine — it is only a grid of text.
    func end() {
        transport?.close()
        transport = nil
        onFinished(key)
    }
}
