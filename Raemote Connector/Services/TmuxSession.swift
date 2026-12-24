import CoreGraphics
import Foundation
import GhosttyTerminal
import NIOSSH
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
    fileprivate let io = TmuxPaneIO()

    init(id: String) {
        self.id = id
        let io = self.io
        let terminal = InMemoryTerminalSession(
            write: { data in io.write?(data) },
            resize: { _ in },
            suppressesPixelOnlyResizes: true
        )
        self.terminal = terminal
        let state = TerminalViewState()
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

/// One tmux window as the UI knows it.
nonisolated struct TmuxWindow: Identifiable, Equatable, Sendable {
    let id: String
    var index: Int
    var name: String
    var layout: TmuxLayout?
    var activePaneId: String?
}

/// Serialises the byte stream through the parser off the main actor and hands
/// the resulting events back in arrival order.
private nonisolated final class TmuxStreamDecoder: @unchecked Sendable {
    private var parser = TmuxControlParser()
    private let queue = DispatchQueue(label: "raemote.tmux.parse")
    private let onEvents: @MainActor ([TmuxControlEvent]) -> Void

    init(onEvents: @escaping @MainActor ([TmuxControlEvent]) -> Void) {
        self.onEvents = onEvents
    }

    func ingest(_ data: Data) {
        queue.async { [self] in
            let events = parser.feed(data)
            guard !events.isEmpty else { return }
            // DispatchQueue.main is FIFO, so events stay in wire order (a
            // Task hop is not ordered by guarantee).
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.onEvents(events)
                }
            }
        }
    }
}

/// A tmux control-mode session (`tmux -CC`) carried over one SSH shell channel.
///
/// tmux renders nothing in control mode: it sends `%output` bytes per pane and
/// accepts commands on stdin. The session keeps one terminal emulator per pane,
/// maps tmux windows to natively drawn tabs and tmux layouts to natively placed
/// pane grids, and encodes every keypress as `send-keys`.
@MainActor
@Observable
final class TmuxSession {
    enum State {
        case connecting
        case connected
        case failed(String)
        case closed(String)
    }

    let key: SSHSessionKey
    let username: String
    let displayName: String
    let tmuxSessionName: String

    private(set) var state: State = .connecting
    private(set) var hasConnected = false

    /// Whether this session is still (or still becoming) a live tmux client
    /// that can be resumed rather than a dead one awaiting dismissal.
    var isLive: Bool {
        switch state {
        case .connecting, .connected: return true
        case .failed, .closed: return false
        }
    }
    private(set) var sessionName: String = ""
    private(set) var windows: [TmuxWindow] = []
    private(set) var activeWindowId: String?
    /// The pane that owns the keyboard and the active highlight.
    private(set) var focusedPaneId: String?
    /// Per-pane terminal models keyed by tmux pane id (`%3`). Observable so
    /// the view re-renders when panes appear or disappear.
    private(set) var panes: [String: TmuxPane] = [:]

    /// The cell size reported by the most recently measured pane surface, in
    /// device pixels. Frames are laid out from this so each pane's emulator
    /// grid is exactly the pane's tmux cols×rows.
    private(set) var cellWidthPixels: Int?
    private(set) var cellHeightPixels: Int?

    private var transport: SSHTransport?
    private var decoder: TmuxStreamDecoder?
    private let onFinished: (SSHSessionKey) -> Void
    private var failureReason: String?
    private var isAttached = false
    private var strayText: String = ""

    private struct PendingCommand {
        let handler: (([String], Bool) -> Void)?
        let sentAt: Date
    }
    private var pendingCommands: [PendingCommand] = []
    private var commandWatchdog: Task<Void, Never>?
    private static let commandTimeout: TimeInterval = 30
    private static let maxPendingCommands = 4096

    private var captureRequested: Set<String> = []
    private var capturedPanes: Set<String> = []
    private var pendingInput: [String: Data] = [:]
    private var inputFlushScheduled = false

    private var availableSize: CGSize = .zero
    private var displayScale: CGFloat = 0
    private var lastClientSize: (columns: Int, rows: Int)?
    private var resizeTask: Task<Void, Never>?
    /// A window change arrived while an active pane owned the keyboard.
    /// The new window's layout can lag behind `%session-window-changed`
    /// (a newly created window only arrives via `list-windows`), so remember
    /// to hand focus to the first pane it resolves instead of leaving the
    /// keyboard on the old, now-hidden window.
    private var pendingWindowFocus = false
    /// A specific pane became tmux's active pane while an old pane owned the
    /// keyboard. `%window-pane-changed` precedes the layout that creates the
    /// new pane, so wait until that pane exists before moving first responder.
    private var pendingFocusPaneId: String?

#if DEBUG
    /// Test hooks for driving control-mode events and focus hand-off without
    /// a live transport or UIKit responder chain.
    var debugAssumePaneHasFocus = false
    private(set) var debugFocusRequests: [String] = []

    func debugHandle(_ events: [TmuxControlEvent]) {
        handle(events)
    }
#endif

    init(
        key: SSHSessionKey,
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        displayName: String,
        tmuxSessionName: String,
        stream: IrohService.SSHStream,
        onFinished: @escaping (SSHSessionKey) -> Void
    ) async throws {
        self.key = key
        self.username = username
        self.displayName = displayName
        self.tmuxSessionName = TmuxCommands.sanitizedSessionName(tmuxSessionName)
        self.onFinished = onFinished

        let decoder = TmuxStreamDecoder { [weak self] events in
            self?.handle(events)
        }
        self.decoder = decoder

        do {
            let transport = try await SSHTransport(
                stream: stream,
                username: username,
                password: password,
                privateKey: privateKey,
                columns: 80,
                rows: 24,
                initialCommand: TmuxCommands.launchCommand(sessionName: self.tmuxSessionName),
                onData: { data in decoder.ingest(data) },
                onStatus: { [weak self] status in
                    Task { @MainActor in self?.handle(status) }
                }
            )
            self.transport = transport
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

#if DEBUG
    /// In-memory session for the simulator UI harness (`-uiPreview tmux`).
    /// There is no SSH transport, so tmux commands are dropped and window
    /// switching updates only the local model.
    init(previewSessionName: String) {
        self.key = SSHSessionKey(nodeId: "preview", sessionId: "tmux")
        self.username = "preview"
        self.displayName = "tmux preview"
        self.tmuxSessionName = previewSessionName
        self.onFinished = { _ in }
        self.state = .connected
        self.sessionName = previewSessionName
        self.isAttached = true

        let first = TmuxPane(id: "%0")
        var firstText = ""
        for index in 1 ... 60 {
            firstText += "window one line \(index)\r\n"
        }
        firstText += "\u{1B}[32mleo@host\u{1B}[0m ~ % "
        first.terminal.receive(firstText)

        let left = TmuxPane(id: "%1")
        var leftText = ""
        for index in 1 ... 28 {
            leftText += "window two left \(index)\r\n"
        }
        leftText += "\u{1B}[32mleo@host\u{1B}[0m ~ % "
        left.terminal.receive(leftText)
        let right = TmuxPane(id: "%2")
        var rightText = ""
        for index in 1 ... 28 {
            rightText += "window two right \(index)\r\n"
        }
        rightText += "$ "
        right.terminal.receive(rightText)

        self.panes = ["%0": first, "%1": left, "%2": right]
        self.windows = [
            TmuxWindow(
                id: "@0",
                index: 0,
                name: "one",
                layout: TmuxLayout.parse("bb62,80x24,0,0,0"),
                activePaneId: "%0"
            ),
            TmuxWindow(
                id: "@1",
                index: 1,
                name: "two",
                layout: TmuxLayout.parse("bb62,120x30,0,0{60x30,0,0,0,59x30,61,0,1}"),
                activePaneId: "%1"
            ),
        ]
        self.activeWindowId = "@0"
        self.focusedPaneId = "%0"
    }
#endif

    // MARK: - Status and teardown

    private func handle(_ status: SSHTransport.Status) {
        switch status {
        case .connected:
            ConnectionLog.shared.append(
                "tmux control client starting (session \(tmuxSessionName))",
                nodeId: key.nodeId
            )
        case .failed(let reason):
            clearCommandQueue()
            let resolved = failureReason ?? reason
            failureReason = resolved
            state = .failed(resolved)
            ConnectionLog.shared.append("tmux failed: \(resolved)", nodeId: key.nodeId)
        case .closed(let reason):
            clearCommandQueue()
            if let failureReason {
                state = .failed(failureReason)
            } else if !isAttached && !hasConnected {
                let detail = strayText.trimmingCharacters(in: .whitespacesAndNewlines)
                let message = detail.isEmpty
                    ? String(localized: "tmux did not start in control mode. Check that tmux is installed on the server and that the login shell can run it.")
                    : String(format: String(localized: "tmux did not start: %@"), detail)
                failureReason = message
                state = .failed(message)
            } else {
                state = .closed(reason)
            }
            ConnectionLog.shared.append("tmux closed: \(reason)", nodeId: key.nodeId)
        }
    }

    /// Close the transport and forget the session. Idempotent.
    func end() {
        resizeTask?.cancel()
        clearCommandQueue()
        transport?.close()
        transport = nil
        onFinished(key)
    }

    private func clearCommandQueue() {
        commandWatchdog?.cancel()
        commandWatchdog = nil
        pendingCommands.removeAll()
    }

    func applyFontSettings(_ settings: TerminalFontSettings) {
        let configuration = settings.configuration()
        for pane in panes.values {
            pane.state.setTerminalConfiguration(configuration)
            pane.state.performBindingAction("reset_font_size")
        }
    }

    // MARK: - Event loop

    private func handle(_ events: [TmuxControlEvent]) {
        for event in events {
            switch event {
            case .response(let cmdNum, let lines, let isError):
                guard !pendingCommands.isEmpty else {
                    // The startup block tmux emits before any command of ours.
                    _ = cmdNum
                    continue
                }
                let pending = pendingCommands.removeFirst()
                if pendingCommands.isEmpty {
                    commandWatchdog?.cancel()
                    commandWatchdog = nil
                }
                pending.handler?(lines, isError)
            case .output(let paneId, let data):
                let pane = ensurePane(paneId)
                requestCapture(paneId)
                pane.terminal.receive(data)
            case .windowAdd(let windowId):
                if !windows.contains(where: { $0.id == windowId }) {
                    windows.append(TmuxWindow(
                        id: windowId,
                        index: windows.count,
                        name: "",
                        layout: nil,
                        activePaneId: nil
                    ))
                }
                refreshWindows()
            case .windowClose(let windowId):
                windows.removeAll { $0.id == windowId }
                if activeWindowId == windowId
                    || !windows.contains(where: { $0.id == activeWindowId }) {
                    activateWindow(windows.first?.id)
                } else {
                    ensureFocusedPane()
                }
                prunePanes()
            case .windowRenamed(let windowId, let name):
                updateWindow(windowId) { $0.name = name }
            case .windowPaneChanged(let windowId, let paneId):
                updateWindow(windowId) { $0.activePaneId = paneId }
                if windowId == activeWindowId, paneId != focusedPaneId {
                    let hadFocus = paneHasFocus()
                    focusedPaneId = paneId
                    pendingFocusPaneId = hadFocus ? paneId : nil
                    if hadFocus { pendingWindowFocus = false }
                    applyPendingWindowFocus()
                }
            case .sessionWindowChanged(_, let windowId):
                activateWindow(windowId)
            case .sessionChanged(_, let name):
                sessionName = name
                if !isAttached {
                    isAttached = true
                    hasConnected = true
                    state = .connected
                    ConnectionLog.shared.append(
                        "tmux attached to \(name)",
                        nodeId: key.nodeId
                    )
                    bootstrap()
                }
            case .sessionRenamed(let name):
                sessionName = name
            case .layoutChange(let windowId, let layout, _):
                guard let parsed = TmuxLayout.parse(layout) else { return }
                if let index = windows.firstIndex(where: { $0.id == windowId }) {
                    windows[index].layout = parsed
                } else {
                    windows.append(TmuxWindow(
                        id: windowId,
                        index: windows.count,
                        name: "",
                        layout: parsed,
                        activePaneId: nil
                    ))
                }
                registerPanes(parsed)
                prunePanes()
                ensureFocusedPane()
            case .paneModeChanged:
                break
            case .exit(let reason):
                if failureReason == nil {
                    failureReason = reason.isEmpty ? nil : reason
                    state = .closed(reason)
                }
                ConnectionLog.shared.append("tmux exited \(reason)", nodeId: key.nodeId)
            case .sessionsChanged, .unknown:
                break
            case .stray(let line):
                strayText += (strayText.isEmpty ? "" : "\n") + line
                if strayText.count > 600 {
                    strayText = String(strayText.suffix(600))
                }
            }
        }
        refreshSurfaceVisibility()
    }

    private func updateWindow(_ id: String, _ mutate: (inout TmuxWindow) -> Void) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        mutate(&windows[index])
    }

    // MARK: - Bootstrap and commands

    private func bootstrap() {
        refreshWindows()
    }

    private func refreshWindows() {
        send(TmuxCommands.listWindowsCommand) { [weak self] lines, isError in
            guard let self, !isError else { return }
            self.applyWindowList(lines)
        }
        send(TmuxCommands.listPanesCommand) { [weak self] lines, isError in
            guard let self, !isError else { return }
            self.applyPaneList(lines)
        }
    }

    private func applyWindowList(_ lines: [String]) {
        var parsed: [TmuxWindow] = []
        var active: String?
        for line in lines {
            let parts = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
                .map(String.init)
            guard parts.count >= 5, parts[0].hasPrefix("@") else { continue }
            let id = parts[0]
            let existing = windows.first { $0.id == id }
            let layout = TmuxLayout.parse(parts[4]) ?? existing?.layout
            var window = TmuxWindow(
                id: id,
                index: Int(parts[1]) ?? 0,
                name: parts[2],
                layout: layout,
                activePaneId: existing?.activePaneId
            )
            if let layout { registerPanes(layout) }
            if parts[3] == "1" { active = id }
            window = withActivePane(window)
            parsed.append(window)
        }
        guard !parsed.isEmpty else { return }
        windows = parsed.sorted { lhs, rhs in
            lhs.index != rhs.index ? lhs.index < rhs.index : lhs.id < rhs.id
        }
        if let active {
            activateWindow(active)
        } else if activeWindowId == nil || !windows.contains(where: { $0.id == activeWindowId }) {
            activateWindow(windows.first?.id)
        } else {
            ensureFocusedPane()
        }
        prunePanes()
    }

    private func withActivePane(_ window: TmuxWindow) -> TmuxWindow {
        var copy = window
        if copy.activePaneId == nil,
           let layout = copy.layout,
           layout.panes.count == 1 {
            copy.activePaneId = layout.panes.first?.paneId
        }
        return copy
    }

    private func applyPaneList(_ lines: [String]) {
        for line in lines {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map(String.init)
            guard parts.count >= 3, parts[1].hasPrefix("%") else { continue }
            ensurePane(parts[1])
            if parts[2] == "1" {
                updateWindow(parts[0]) { $0.activePaneId = parts[1] }
            }
        }
        ensureFocusedPane()
        refreshSurfaceVisibility()
    }

    /// Send one tmux command. Every command consumes a `%begin`/`%end` block,
    /// in order, so the queue pairs responses with the command that asked.
    private func send(
        _ command: String,
        onResult: (([String], Bool) -> Void)? = nil
    ) {
        guard let transport else { return }
        guard pendingCommands.count < Self.maxPendingCommands else {
            failControlLink("tmux command queue overflowed")
            return
        }
        let line = TmuxCommands.singleLine(command)
        pendingCommands.append(PendingCommand(handler: onResult, sentAt: Date()))
        armCommandWatchdog()
        transport.send(Data((line + "\n").utf8))
    }

    /// Every tmux command consumes one `%begin`/`%end` block. If the server
    /// stops answering, the FIFO can no longer trust which reply belongs to
    /// which command, so a stalled oldest request ends the link with a clear
    /// failure instead of leaving input silently frozen.
    private func armCommandWatchdog() {
        guard commandWatchdog == nil, !pendingCommands.isEmpty else { return }
        commandWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard let oldest = self.pendingCommands.first else {
                    self.commandWatchdog = nil
                    return
                }
                if Date().timeIntervalSince(oldest.sentAt) >= Self.commandTimeout {
                    self.commandWatchdog = nil
                    self.failControlLink("tmux stopped responding")
                    return
                }
            }
        }
    }

    private func failControlLink(_ reason: String) {
        commandWatchdog?.cancel()
        commandWatchdog = nil
        let pending = pendingCommands
        pendingCommands.removeAll()
        for command in pending { command.handler?([], true) }
        guard failureReason == nil else { return }
        if case .closed = state { return }
        failureReason = reason
        state = .failed(reason)
        ConnectionLog.shared.append("tmux failed: \(reason)", nodeId: key.nodeId)
        transport?.close()
    }

    // MARK: - Panes

    @discardableResult
    private func ensurePane(_ paneId: String) -> TmuxPane {
        if let pane = panes[paneId] { return pane }
        let pane = TmuxPane(id: paneId)
        pane.io.set { [weak self] data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.sendInput(paneId: paneId, data: data)
                }
            }
        }
        panes[paneId] = pane
        return pane
    }

    private func registerPanes(_ layout: TmuxLayout) {
        for rect in layout.panes {
            ensurePane(rect.paneId)
            requestCapture(rect.paneId)
        }
    }

    private func prunePanes() {
        var live = Set<String>()
        for window in windows {
            if let layout = window.layout {
                for rect in layout.panes { live.insert(rect.paneId) }
            }
        }
        for id in panes.keys where !live.contains(id) {
            panes[id] = nil
            captureRequested.remove(id)
            capturedPanes.remove(id)
        }
        if let focused = focusedPaneId, panes[focused] == nil {
            focusedPaneId = nil
        }
    }

    private func ensureFocusedPane() {
        guard let active = activeWindowId,
              let window = windows.first(where: { $0.id == active }) else {
            focusedPaneId = nil
            return
        }
        let paneIds = window.layout?.panes.map(\.paneId) ?? []
        if let focused = focusedPaneId, paneIds.contains(focused) {
            applyPendingWindowFocus()
            return
        }
        let previous = focusedPaneId
        let hadFocus = paneHasFocus()
        if let preferred = window.activePaneId, paneIds.contains(preferred) {
            focusedPaneId = preferred
        } else if let first = paneIds.first {
            focusedPaneId = first
        } else {
            focusedPaneId = nil
        }
        if focusedPaneId != previous, let next = focusedPaneId {
            pendingFocusPaneId = hadFocus ? next : nil
            if hadFocus { pendingWindowFocus = false }
        }
        applyPendingWindowFocus()
    }

    /// Finish a focus hand-off once the target pane exists in the active
    /// window. The pane's `requestFocus()` carries its own pending state
    /// until a surface attaches, and the guarded retry covers SwiftUI
    /// applying the new window's visibility a turn after the model change.
    private func applyPendingWindowFocus() {
        guard let active = activeWindowId,
              let focused = focusedPaneId,
              pendingWindowFocus || pendingFocusPaneId == focused,
              let pane = panes[focused],
              let window = windows.first(where: { $0.id == active }),
              let layout = window.layout,
              layout.panes.contains(where: { $0.paneId == focused }) else { return }
        pendingWindowFocus = false
        pendingFocusPaneId = nil
        requestFocus(pane)
        DispatchQueue.main.async { [weak self, weak pane] in
            DispatchQueue.main.async {
                guard let self, let pane,
                      self.activeWindowId == active,
                      self.focusedPaneId == focused else { return }
                self.requestFocus(pane)
            }
        }
    }

    private func requestFocus(_ pane: TmuxPane) {
#if DEBUG
        debugFocusRequests.append(pane.id)
#endif
        pane.state.requestFocus()
    }

    /// Ask tmux for a pane's current screen once, so an attaching client sees
    /// what is already there. `%output` only carries future bytes.
    private func requestCapture(_ paneId: String) {
        guard isAttached, panes[paneId] != nil,
              !capturedPanes.contains(paneId),
              !captureRequested.contains(paneId) else { return }
        captureRequested.insert(paneId)
        sendCapture(paneId, preserveTrailingSpaces: true)
    }

    private func sendCapture(_ paneId: String, preserveTrailingSpaces: Bool) {
        let command = preserveTrailingSpaces
            ? TmuxCommands.capturePaneCommand(paneId: paneId)
            : "capture-pane -p -e -t \(TmuxCommands.singleLine(paneId))"
        send(command) { [weak self] lines, isError in
            guard let self else { return }
            if isError {
                // Older tmux without `-N`: retry once without preserving
                // trailing spaces rather than leaving the pane blank.
                if preserveTrailingSpaces {
                    self.sendCapture(paneId, preserveTrailingSpaces: false)
                } else {
                    self.captureRequested.remove(paneId)
                }
                return
            }
            self.captureRequested.remove(paneId)
            guard let pane = self.panes[paneId] else { return }
            self.capturedPanes.insert(paneId)
            self.applySnapshot(to: pane, lines: lines)
            self.restoreCursor(paneId: paneId, pane: pane)
        }
    }

    /// `capture-pane` paints cells but does not report where the cursor is.
    /// Query it separately after the snapshot so the cursor lands on the
    /// pane's real cell instead of the end of the last captured line.
    private func restoreCursor(paneId: String, pane: TmuxPane) {
        send(TmuxCommands.paneCursorCommand(paneId: paneId)) { [weak self, weak pane] lines, isError in
            guard !isError, let self, let pane,
                  self.panes[paneId] === pane,
                  let cursor = TmuxPaneCursor.parse(lines) else { return }
            pane.terminal.receive(cursor.restoreSequence())
        }
    }

    private func applySnapshot(to pane: TmuxPane, lines: [String]) {
        var data = Data("\u{1B}[2J\u{1B}[H".utf8)
        for (index, line) in lines.enumerated() {
            if index > 0 { data.append(Data("\r\n".utf8)) }
            data.append(Data(line.utf8))
        }
        pane.terminal.receive(data)
    }

    // MARK: - Input

    /// The user's terminal bytes for one pane, encoded as tmux `send-keys`.
    func sendInput(paneId: String, data: Data) {
        guard !data.isEmpty, panes[paneId] != nil else { return }
        pendingInput[paneId, default: Data()].append(data)
        guard !inputFlushScheduled else { return }
        inputFlushScheduled = true
        Task { @MainActor in
            await Task.yield()
            self.flushInput()
        }
    }

    private func flushInput() {
        inputFlushScheduled = false
        let batch = pendingInput
        pendingInput.removeAll()
        for (paneId, data) in batch {
            for command in TmuxCommands.sendKeysCommands(paneId: paneId, data: data) {
                send(command)
            }
        }
    }

    // MARK: - User actions

    func focusPane(_ paneId: String) {
        guard let pane = panes[paneId] else { return }
        pendingWindowFocus = false
        pendingFocusPaneId = nil
        requestFocus(pane)
        guard focusedPaneId != paneId else { return }
        focusedPaneId = paneId
        send("select-pane -t \(paneId)")
    }

    func selectWindow(_ windowId: String) {
        guard windowId != activeWindowId else { return }
        activateWindow(windowId)
        send("select-window -t \(windowId)")
    }

    /// Changes the visible window, moves keyboard focus to its focused pane
    /// (only if a pane already owned it, so switching tabs never opens the
    /// keyboard on its own), and stops hidden windows from drawing.
    private func activateWindow(_ windowId: String?) {
        let previous = activeWindowId
        let hadFocus = paneHasFocus()
        if previous != windowId {
            pendingWindowFocus = windowId != nil && hadFocus
            pendingFocusPaneId = nil
        }
        activeWindowId = windowId
        ensureFocusedPane()
        refreshSurfaceVisibility()
    }

    private func paneHasFocus() -> Bool {
#if DEBUG
        if debugAssumePaneHasFocus { return true }
#endif
        return panes.values.contains { $0.state.attachedPlatformView?.isFirstResponder == true }
    }

    /// Keeps every window's surface mounted but only the active window's
    /// surfaces drawing. The hidden surfaces keep their grid and scrollback.
    func refreshSurfaceVisibility() {
        let activeId = activeWindowId ?? windows.first?.id
        let activePanes = Set(
            windows.first(where: { $0.id == activeId })?.layout?.panes.map(\.paneId) ?? []
        )
        for (id, pane) in panes {
            let visible = activePanes.contains(id)
            if pane.state.isSurfaceVisible != visible {
                pane.state.isSurfaceVisible = visible
            }
        }
    }

    func newWindow() {
        send("new-window")
    }

    func splitPane(horizontal: Bool) {
        guard let target = focusedPaneId else {
            send(horizontal ? "split-window -h" : "split-window -v")
            return
        }
        send("split-window \(horizontal ? "-h" : "-v") -t \(target)")
    }

    func closePane(_ paneId: String? = nil) {
        guard let target = paneId ?? focusedPaneId else { return }
        send("kill-pane -t \(target)")
    }

    func closeWindow(_ windowId: String) {
        send("kill-window -t \(windowId)")
    }

    // MARK: - Adaptive sizing

    /// Called by the screen with the space available to the window canvas.
    func updateViewport(size: CGSize, scale: CGFloat) {
        guard size.width > 0, size.height > 0, scale > 0 else { return }
        availableSize = size
        displayScale = scale
        scheduleClientResize()
    }

    /// Called by a pane surface when it reports its grid metrics. Cell size is
    /// a property of the font, so every pane agrees; the first one is enough.
    func reportCellMetrics(widthPixels: Int, heightPixels: Int) {
        guard widthPixels > 0, heightPixels > 0 else { return }
        guard cellWidthPixels != widthPixels || cellHeightPixels != heightPixels else { return }
        cellWidthPixels = widthPixels
        cellHeightPixels = heightPixels
        scheduleClientResize()
    }

    /// Resize the tmux window to the screen's grid. This is what makes the
    /// native layout adaptive: tmux recomputes its splits for the available
    /// columns/rows and reports the new layout, and every pane's emulator is
    /// then sized to exactly that pane's cells.
    private func scheduleClientResize() {
        guard isAttached,
              let cellWidth = cellWidthPixels,
              let cellHeight = cellHeightPixels,
              availableSize.width > 0,
              availableSize.height > 0,
              displayScale > 0 else { return }
        let pixelWidth = availableSize.width * displayScale
        let pixelHeight = availableSize.height * displayScale
        let columns = min(400, max(20, Int(pixelWidth / CGFloat(cellWidth))))
        let rows = min(200, max(5, Int(pixelHeight / CGFloat(cellHeight))))
        if lastClientSize?.columns == columns, lastClientSize?.rows == rows {
            return
        }
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.sendClientResize(columns: columns, rows: rows)
        }
    }

    private func sendClientResize(columns: Int, rows: Int) {
        guard isAttached else { return }
        if lastClientSize?.columns == columns, lastClientSize?.rows == rows { return }
        lastClientSize = (columns, rows)
        send("refresh-client -C \(columns)x\(rows)")
    }
}
