import GhosttyTerminal
import Observation
import UIKit

/// One live tmux pane: its own terminal emulator (fed by `%output` bytes) and
/// the input box that turns typed bytes into tmux `send-keys` commands.
@MainActor
@Observable
final class TmuxPane: Identifiable {
    nonisolated let id: String
    let state: TerminalViewState
    let terminal: InMemoryTerminalSession
    private let io = TmuxPaneIO()

    init(id: String) {
        self.id = id
        let io = self.io
        let terminal = InMemoryTerminalSession(
            write: { data in io.write?(data) },
            resize: { _ in },
            suppressesPixelOnlyResizes: true
        )
        self.terminal = terminal
        let state = TerminalViewState(theme: .raemote)
        state.configuration = TerminalSurfaceOptions(backend: .inMemory(terminal))
        // The floating shortcut bar (owned by the screen) replaces UIKit's
        // keyboard accessory, exactly as in the single-shell SSH screen.
        state.inputAccessoryItems = []
        // The same view as the single SSH screen: no pinch-to-zoom (which
        // would change one pane's font size and desync its grid from tmux).
        state.makePlatformView = { SSHTerminalView(frame: .zero) }
        state.setTerminalConfiguration(TerminalFontStore.settings.configuration())
        state.performBindingAction("reset_font_size")
        self.state = state
    }

    /// Install the session's input sink for bytes typed into this pane.
    func setInputHandler(_ handler: @escaping (Data) -> Void) {
        io.set(handler)
    }
}

/// Thread-safe hand-off from the terminal view's input callback to the session.
/// Mirrors `SSHIOHandlers` in SSHSession.swift.
private nonisolated final class TmuxPaneIO: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((Data) -> Void)?

    var write: ((Data) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return handler
    }

    func set(_ handler: @escaping (Data) -> Void) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
    }
}
