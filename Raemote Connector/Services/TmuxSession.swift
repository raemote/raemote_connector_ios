import CoreGraphics
import Foundation
import GhosttyTerminal
import NIOSSH
import ObjectiveC
import Observation
import UIKit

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
    /// Pure control-mode state (windows, layouts, focus hand-off). Keeping it
    /// as one stored observable value lets the computed views below track it.
    private(set) var control = TmuxControlState()
    var sessionName: String { control.sessionName }
    var windows: [TmuxWindow] { control.windows }
    var activeWindowId: String? { control.activeWindowId }
    /// The window whose pane surfaces are currently shown. During a window
    /// switch this stays on the outgoing window until the target has drawn a
    /// fresh frame, then follows `activeWindowId`.
    private(set) var displayedWindowId: String?
    /// The pane that owns the keyboard and the active highlight.
    var focusedPaneId: String? { control.focusedPaneId }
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

    private var commandQueue = TmuxCommandQueue()
    private var commandWatchdog: Task<Void, Never>?

    private struct PaneGeometry: Equatable {
        let width: Int
        let height: Int
    }

    /// What a target pane's renderer layer held before we forced a redraw.
    private struct FrameBaseline {
        let contents: AnyObject?
    }

    private var captureRequested: Set<String> = []
    private var capturedPanes: Set<String> = []
    /// Tmux grid size each pane is drawn at. A capture taken for an older
    /// geometry is stale: once the initial `refresh-client -C` resizes the
    /// window, restoring an old-width snapshot wraps every padded row into
    /// the new grid and can scroll the prompt off screen (a blank pane with
    /// input still working).
    private var paneSizes: [String: PaneGeometry] = [:]
    /// Bumped whenever a pane's displayed geometry changes, so in-flight
    /// captures can tell they are stale.
    private var paneGenerations: [String: Int] = [:]
    /// Bytes delivered through `%output` per pane, for health diagnostics.
    private var paneOutputBytes: [String: Int] = [:]
    /// Bounded automatic re-captures when a pane surface shows an empty
    /// viewport after the snapshot should have painted it.
    private var contentRetries: [String: Int] = [:]
    private var healthTasks: [String: Task<Void, Never>] = [:]
    private var pendingInput: [String: Data] = [:]
    private var inputFlushScheduled = false

    private var revealTask: Task<Void, Never>?
    private var revealTargetId: String?
    private var revealGeneration = 0

    private var availableSize: CGSize = .zero
    private var displayScale: CGFloat = 0
    private var lastCanvasNote = ""
    private var lastViewportNote = ""
    private var lastClientSize: (columns: Int, rows: Int)?
    private var resizeTask: Task<Void, Never>?

#if DEBUG
    /// Test hooks for driving control-mode events and focus hand-off without
    /// a live transport or UIKit responder chain.
    var debugAssumePaneHasFocus = false
    private(set) var debugFocusRequests: [String] = []
    private(set) var debugSentCommands: [String] = []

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
        self.control = TmuxControlState(
            sessionName: previewSessionName,
            windows: [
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
                    layout: TmuxLayout.parse("bb62,120x30,0,0{60x30,0,0,1,59x30,61,0,2}"),
                    activePaneId: "%1"
                ),
            ],
            activeWindowId: "@0",
            focusedPaneId: "%0"
        )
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
        cancelHealthTasks()
        clearCommandQueue()
        transport?.close()
        transport = nil
        onFinished(key)
    }

    private func clearCommandQueue() {
        commandWatchdog?.cancel()
        commandWatchdog = nil
        commandQueue.removeAll()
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
            case .response(_, let lines, let isError):
                // The startup block tmux emits before any command of ours
                // has no matching pending entry and is ignored.
                let completion = commandQueue.complete(lines: lines, isError: isError)
                guard completion.matched else { continue }
                if commandQueue.isEmpty {
                    commandWatchdog?.cancel()
                    commandWatchdog = nil
                }
                completion.handler?(lines, isError)
            case .output(let paneId, let data):
                let pane = ensurePane(paneId)
                requestCapture(paneId)
                paneOutputBytes[paneId, default: 0] += data.count
                pane.terminal.receive(data)
            case .windowAdd:
                applyControlEvent(event)
                refreshWindows()
            case .layoutChange(let windowId, let layout, let visibleLayout, let zoomed):
                note("layout-change \(windowId) zoomed=\(zoomed) stored=\(layout) visible=\(visibleLayout)")
                applyControlEvent(event)
            case .windowClose, .windowRenamed, .windowPaneChanged,
                 .sessionWindowChanged, .sessionRenamed:
                applyControlEvent(event)
            case .sessionChanged(_, let name):
                applyControlEvent(event)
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

    /// Apply one state event through the pure control model, then materialise
    /// the pane objects and execute the focus effects it produced.
    private func applyControlEvent(_ event: TmuxControlEvent) {
        let hadFocus = paneHasFocus()
        let effects = control.apply(event, hadFocus: hadFocus)
        syncPanes()
        execute(effects)
    }

    /// Keeps the terminal pane dictionary in step with the pure window/layout
    /// state: every layout pane gets an emulator and a one-time capture, and
    /// panes no layout mentions anymore are dropped.
    private func syncPanes() {
        var live = Set<String>()
        for window in control.windows {
            guard let layout = window.layout else { continue }
            for rect in layout.panes {
                live.insert(rect.paneId)
                ensurePane(rect.paneId)
            }
        }
        for id in panes.keys where !live.contains(id) {
            panes[id] = nil
            captureRequested.remove(id)
            capturedPanes.remove(id)
            paneSizes[id] = nil
            paneGenerations[id] = nil
            paneOutputBytes[id] = nil
            contentRetries[id] = nil
            healthTasks[id]?.cancel()
            healthTasks[id] = nil
        }
        // The geometry each pane's emulator grid takes is what TmuxCanvas
        // draws: the displayed layout when it holds the pane (zoomed pane =
        // whole window), otherwise its rect in the stored layout (hidden by
        // zoom).
        var geometries: [String: PaneGeometry] = [:]
        for window in control.windows {
            for rect in window.displayLayout?.panes ?? [] {
                geometries[rect.paneId] = PaneGeometry(width: rect.width, height: rect.height)
            }
            for rect in window.layout?.panes ?? [] where geometries[rect.paneId] == nil {
                geometries[rect.paneId] = PaneGeometry(width: rect.width, height: rect.height)
            }
        }
        for id in live {
            guard let geometry = geometries[id] else { continue }
            if paneSizes[id] != geometry {
                paneSizes[id] = geometry
                paneGenerations[id, default: 0] += 1
            }
        }
        for id in live {
            requestCapture(id)
        }
    }

    private func execute(_ effects: [TmuxControlEffect]) {
        for effect in effects {
            switch effect {
            case .focusPane(let paneId):
                guard let pane = panes[paneId] else { continue }
                requestFocus(pane)
                // The pane's `requestFocus()` carries its own pending state
                // until a surface attaches; the guarded retry covers SwiftUI
                // applying the new window's visibility a turn after the model
                // change.
                let active = activeWindowId
                let focused = paneId
                DispatchQueue.main.async { [weak self, weak pane] in
                    DispatchQueue.main.async {
                        guard let self, let pane,
                              self.activeWindowId == active,
                              self.focusedPaneId == focused else { return }
                        self.requestFocus(pane)
                    }
                }
            }
        }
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
        let hadFocus = paneHasFocus()
        let effects = control.applyWindowList(lines, hadFocus: hadFocus)
        syncPanes()
        execute(effects)
        refreshSurfaceVisibility()
        let summary = control.windows.map { window -> String in
            let size = window.displayLayout.map { "\($0.width)x\($0.height)" } ?? "none"
            return "\(window.id):\(size)\(window.isZoomed ? "Z" : "")"
        }.joined(separator: " ")
        note("windows [\(summary)] active=\(activeWindowId ?? "-") focused=\(focusedPaneId ?? "-") panes=\(panes.keys.sorted().joined(separator: ","))")
    }

    private func applyPaneList(_ lines: [String]) {
        let hadFocus = paneHasFocus()
        let effects = control.applyPaneList(lines, hadFocus: hadFocus)
        syncPanes()
        execute(effects)
        refreshSurfaceVisibility()
    }

    /// Send one tmux command. Every command consumes a `%begin`/`%end` block,
    /// in order, so the queue pairs responses with the command that asked.
    private func send(
        _ command: String,
        onResult: (([String], Bool) -> Void)? = nil
    ) {
        let line = TmuxCommands.singleLine(command)
#if DEBUG
        debugSentCommands.append(line)
#endif
        guard let transport else { return }
        guard commandQueue.enqueue(handler: onResult) else {
            failControlLink("tmux command queue overflowed")
            return
        }
        armCommandWatchdog()
        transport.send(Data((line + "\n").utf8))
    }

    /// Every tmux command consumes one `%begin`/`%end` block. If the server
    /// stops answering, the FIFO can no longer trust which reply belongs to
    /// which command, so a stalled oldest request ends the link with a clear
    /// failure instead of leaving input silently frozen.
    private func armCommandWatchdog() {
        guard commandWatchdog == nil, !commandQueue.isEmpty else { return }
        commandWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard !self.commandQueue.isEmpty else {
                    self.commandWatchdog = nil
                    return
                }
                if self.commandQueue.isTimedOut(at: Date()) {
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
        for handler in commandQueue.drain() { handler?([], true) }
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
        pane.setInputHandler { [weak self] data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.sendInput(paneId: paneId, data: data)
                }
            }
        }
        panes[paneId] = pane
        return pane
    }

    private func requestFocus(_ pane: TmuxPane) {
#if DEBUG
        debugFocusRequests.append(pane.id)
#endif
        pane.state.requestFocus()
    }

    /// Whether the active window is currently showing one zoomed pane.
    var isZoomed: Bool {
        guard let activeWindowId else { return false }
        return windows.first { $0.id == activeWindowId }?.isZoomed ?? false
    }

    /// Ask tmux for a pane's current screen once, so an attaching client sees
    /// what is already there. `%output` only carries future bytes.
    private func requestCapture(_ paneId: String) {
        guard isAttached, panes[paneId] != nil,
              !capturedPanes.contains(paneId),
              !captureRequested.contains(paneId) else { return }
        captureRequested.insert(paneId)
        sendCapture(
            paneId,
            preserveTrailingSpaces: true,
            generation: paneGenerations[paneId] ?? 0
        )
    }

    private func sendCapture(
        _ paneId: String,
        preserveTrailingSpaces: Bool,
        generation: Int
    ) {
        let command = preserveTrailingSpaces
            ? TmuxCommands.capturePaneCommand(paneId: paneId)
            : "capture-pane -p -e -t \(TmuxCommands.singleLine(paneId))"
        send(command) { [weak self] lines, isError in
            guard let self else { return }
            if isError {
                // Older tmux without `-N`: retry once without preserving
                // trailing spaces rather than leaving the pane blank.
                if preserveTrailingSpaces {
                    self.sendCapture(
                        paneId,
                        preserveTrailingSpaces: false,
                        generation: generation
                    )
                } else {
                    self.captureRequested.remove(paneId)
                    self.note("capture \(paneId) failed: \(lines.first ?? "error")")
                    self.schedulePaneHealthCheck(paneId)
                }
                return
            }
            self.captureRequested.remove(paneId)
            guard let pane = self.panes[paneId] else { return }
            guard (self.paneGenerations[paneId] ?? 0) == generation else {
                self.note("capture \(paneId) stale (gen \(generation) -> \(self.paneGenerations[paneId] ?? 0)), recapturing")
                self.requestCapture(paneId)
                return
            }
            self.capturedPanes.insert(paneId)
            self.restorePaneState(
                paneId: paneId,
                pane: pane,
                snapshotLines: lines,
                generation: generation
            )
        }
    }

    /// `capture-pane` paints cells but does not report the cursor or terminal
    /// modes. Query both in one command so the snapshot, cursor and input
    /// modes are applied together, with alternate screen selected first.
    private func restorePaneState(
        paneId: String,
        pane: TmuxPane,
        snapshotLines: [String],
        generation: Int
    ) {
        send(TmuxCommands.paneStateCommand(paneId: paneId)) { [weak self, weak pane] lines, isError in
            guard let self, let pane,
                  self.panes[paneId] === pane else { return }
            guard (self.paneGenerations[paneId] ?? 0) == generation else {
                self.capturedPanes.remove(paneId)
                self.note("restore \(paneId) stale (gen \(generation) -> \(self.paneGenerations[paneId] ?? 0)), recapturing")
                self.requestCapture(paneId)
                return
            }
            let nonBlank = snapshotLines.contains { line in
                line.contains { !$0.isWhitespace }
            }
            if !isError, let state = TmuxPaneState.parse(lines) {
                pane.terminal.receive(state.snapshotSequence(lines: snapshotLines))
                self.note("restored \(paneId): lines=\(snapshotLines.count) text=\(nonBlank) alt=\(state.modes.alternateScreen) gen=\(generation)")
            } else {
                // Keep the snapshot legible even if an older tmux rejects the
                // mode query; a later capture can retry the full restoration.
                self.applyPlainSnapshot(to: pane, lines: snapshotLines)
                self.note("restored \(paneId) plain: lines=\(snapshotLines.count) text=\(nonBlank) gen=\(generation)")
            }
            self.schedulePaneHealthCheck(paneId)
        }
    }

    // MARK: - Content health

    /// Called by a pane's view once its surface is mounted or resized.
    func paneSurfaceDidMount(_ paneId: String) {
        schedulePaneHealthCheck(paneId)
    }

    /// After a snapshot or a surface mount, verify the emulator really holds
    /// text. A missing/empty snapshot can leave a pane blank while its keys
    /// still reach tmux; re-request the capture a bounded number of times,
    /// and log enough to tell an empty grid from a rendering problem.
    private func schedulePaneHealthCheck(
        _ paneId: String,
        delay: Duration = .milliseconds(800)
    ) {
        guard panes[paneId] != nil, isAttached else { return }
        healthTasks[paneId]?.cancel()
        healthTasks[paneId] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.checkPaneContent(paneId)
        }
    }

    private func checkPaneContent(_ paneId: String) {
        guard let pane = panes[paneId] else { return }
        let view = pane.state.attachedPlatformView
        let viewport = view == nil ? nil : pane.terminal.readViewportText()
        let hasText = viewport?.contains { !$0.isWhitespace } ?? false
        let pending = captureRequested.contains(paneId)
        let captured = capturedPanes.contains(paneId)
        let retries = contentRetries[paneId, default: 0]
        let bounds = view?.bounds.size
        let size = bounds.map { "\(Int($0.width))x\(Int($0.height))" } ?? "none"
        note(
            "pane \(paneId) health visible=\(pane.state.isSurfaceVisible) surface=\(size) "
                + "viewport=\(viewport?.count ?? -1) text=\(hasText) capture=\(captured)/\(pending) "
                + "bytes=\(paneOutputBytes[paneId, default: 0]) retry=\(retries)"
        )
        if hasText {
            contentRetries[paneId] = 0
            return
        }
        guard view != nil, isAttached, !pending, retries < 2 else { return }
        contentRetries[paneId] = retries + 1
        capturedPanes.remove(paneId)
        note("pane \(paneId) viewport empty; recapturing (attempt \(retries + 1))")
        requestCapture(paneId)
    }

    private func cancelHealthTasks() {
        for task in healthTasks.values { task.cancel() }
        healthTasks.removeAll()
    }

    private func note(_ message: String) {
        ConnectionLog.shared.append("tmux: \(message)", nodeId: key.nodeId)
    }

    private func applyPlainSnapshot(to pane: TmuxPane, lines: [String]) {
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
        let filtered = TmuxTerminalResponses.stripping(from: data)
        guard !filtered.kept.isEmpty else { return }
        pendingInput[paneId, default: Data()].append(filtered.kept)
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
        requestFocus(pane)
        if control.focusPane(paneId) {
            send("select-pane -t \(paneId)")
        }
    }

    func selectWindow(_ windowId: String) {
        guard windowId != activeWindowId else { return }
        note("select-window \(windowId) (from \(activeWindowId ?? "-"))")
        let effects = control.activateWindow(windowId, hadFocus: paneHasFocus())
        syncPanes()
        execute(effects)
        refreshSurfaceVisibility()
        send("select-window -t \(windowId)")
    }

    private func paneHasFocus() -> Bool {
#if DEBUG
        if debugAssumePaneHasFocus { return true }
#endif
        return panes.values.contains { $0.state.attachedPlatformView?.isFirstResponder == true }
    }

    /// The active window id, falling back to the first window when tmux
    /// reports a stale one.
    private var resolvedActiveWindowId: String? {
        if let id = activeWindowId, windows.contains(where: { $0.id == id }) { return id }
        return windows.first?.id
    }

    private func paneIds(in windowId: String?) -> Set<String> {
        guard let windowId, let window = windows.first(where: { $0.id == windowId }) else {
            return []
        }
        return Set(window.displayLayout?.panes.map(\.paneId) ?? [])
    }

    /// Keeps every window's surface mounted but only the displayed and
    /// incoming windows' surfaces drawing. The hidden surfaces keep their
    /// grid and scrollback.
    func refreshSurfaceVisibility() {
        let activeId = resolvedActiveWindowId
        if displayedWindowId == nil {
            displayedWindowId = activeId
        }
        let activePanes = paneIds(in: activeId)
        let displayedPanes = paneIds(in: displayedWindowId)
        for (id, pane) in panes {
            let visible = activePanes.contains(id) || displayedPanes.contains(id)
            if pane.state.isSurfaceVisible != visible {
                pane.state.isSurfaceVisible = visible
            }
        }
        guard let activeId, activeId != displayedWindowId else {
            revealTask?.cancel()
            revealTask = nil
            revealTargetId = nil
            return
        }
        if revealTargetId != activeId || revealTask == nil {
            beginReveal(to: activeId)
        }
    }

    // MARK: - Window reveal

    /// A hidden surface has released its GPU resources; un-occluding it makes
    /// the core update its frame data, but the immediate main-thread draw can
    /// race ahead of that and present a blank frame. Keep showing the previous
    /// window until the target has a fresh frame, forcing main-thread draws in
    /// the meantime so no async present can be lost.
    private func beginReveal(to targetId: String) {
        revealTask?.cancel()
        revealTargetId = targetId
        revealGeneration += 1
        let generation = revealGeneration
        revealTask = Task { [weak self] in
            await self?.runReveal(to: targetId, generation: generation)
        }
    }

    private func runReveal(to targetId: String, generation: Int) async {
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled, revealGeneration == generation,
              resolvedActiveWindowId == targetId else { return }
        let targetIds = paneIds(in: targetId)
        let baselines = frameBaselines(for: targetIds)
        var observed: [String: AnyObject] = [:]
        kickRedraw(for: targetIds)
        let deadline = ContinuousClock.now + .milliseconds(1200)
        var nextKick = ContinuousClock.now + .milliseconds(100)
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, revealGeneration == generation,
                  resolvedActiveWindowId == targetId else { return }
            if hasFreshFrame(for: targetIds, baselines: baselines, observed: &observed) {
                reveal(targetId, generation: generation)
                return
            }
            if ContinuousClock.now >= nextKick {
                kickRedraw(for: targetIds)
                nextKick = ContinuousClock.now + .milliseconds(100)
            }
        }
        note("window \(targetId) drew no fresh frame; forcing a redraw")
        recoverSurfaces(for: targetIds)
        reveal(targetId, generation: generation)
    }

    private func reveal(_ targetId: String, generation: Int) {
        guard revealGeneration == generation else { return }
        displayedWindowId = targetId
        revealTask = nil
        revealTargetId = nil
        // Keep the outgoing window's last frame on screen while SwiftUI
        // switches canvases, then release its GPU resources.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, self.displayedWindowId == targetId else { return }
            self.occludeNonDisplayedSurfaces()
        }
    }

    private func occludeNonDisplayedSurfaces() {
        let visiblePanes = paneIds(in: displayedWindowId)
        for (id, pane) in panes {
            let visible = visiblePanes.contains(id)
            if pane.state.isSurfaceVisible != visible {
                pane.state.isSurfaceVisible = visible
            }
        }
    }

    private func kickRedraw(for ids: Set<String>) {
        for id in ids {
            guard let view = panes[id]?.state.attachedPlatformView else { continue }
            view.fitToSize()
        }
    }

    private func recoverSurfaces(for ids: Set<String>) {
        for id in ids {
            guard let view = panes[id]?.state.attachedPlatformView else { continue }
            view.setSurfaceVisible(false)
            view.setSurfaceVisible(true)
            view.fitToSize()
        }
    }

    private func frameRendererLayer(for paneId: String) -> CALayer? {
        guard let view = panes[paneId]?.state.attachedPlatformView else { return nil }
        return view.layer.sublayers?.first {
            String(cString: object_getClassName($0)) == "IOSurfaceLayer"
        }
    }

    private func frameBaselines(for ids: Set<String>) -> [String: FrameBaseline] {
        var result: [String: FrameBaseline] = [:]
        for id in ids {
            let contents = frameRendererLayer(for: id)?.contents.map { $0 as AnyObject }
            result[id] = FrameBaseline(contents: contents)
        }
        return result
    }

    private func hasFreshFrame(
        for ids: Set<String>,
        baselines: [String: FrameBaseline],
        observed: inout [String: AnyObject]
    ) -> Bool {
        guard !ids.isEmpty else { return true }
        for id in ids {
            guard let layer = frameRendererLayer(for: id),
                  let contents = layer.contents else { return false }
            let current = contents as AnyObject
            if let baseline = baselines[id]?.contents {
                if current !== baseline { continue }
            } else if let seen = observed[id] {
                if current !== seen { continue }
            } else {
                observed[id] = current
            }
            return false
        }
        return true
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

    /// Toggle tmux's zoom for the focused pane. tmux keeps the stored layout
    /// and sends the single-pane visible layout; unzooming restores the split.
    func toggleZoom() {
        if let target = focusedPaneId
            ?? windows.first(where: { $0.id == activeWindowId })?.activePaneId {
            send("resize-pane -Z -t \(target)")
        } else {
            send("resize-pane -Z")
        }
    }

    /// Move one split border by `cells`. The command is relative to the
    /// divider's current position, matching the incremental drag steps.
    func resizePane(_ divider: TmuxDivider, by cells: Int) {
        guard let command = divider.command(cells: cells) else { return }
        send(command)
    }

    // MARK: - Adaptive sizing

    /// Called by the screen with the space available to the window canvas.
    func updateViewport(size: CGSize, scale: CGFloat) {
        guard size.width > 0, size.height > 0, scale > 0 else { return }
        let noteKey = "\(Int(size.width))x\(Int(size.height))@\(scale)"
        if noteKey != lastViewportNote {
            lastViewportNote = noteKey
            note("viewport \(noteKey)")
        }
        availableSize = size
        displayScale = scale
        scheduleClientResize()
    }

    /// Called by a pane surface when it reports its grid metrics. Cell size is
    /// a property of the font, so every pane agrees; the first one is enough.
    func reportCellMetrics(paneId: String, widthPixels: Int, heightPixels: Int) {
        guard widthPixels > 0, heightPixels > 0 else { return }
        guard cellWidthPixels != widthPixels || cellHeightPixels != heightPixels else { return }
        note("cell metrics \(paneId): \(cellWidthPixels ?? 0)x\(cellHeightPixels ?? 0) -> \(widthPixels)x\(heightPixels)")
        cellWidthPixels = widthPixels
        cellHeightPixels = heightPixels
        scheduleClientResize()
    }

    /// Called by a tmux canvas when its fit scale or content size changes.
    func noteCanvasFit(
        windowId: String?,
        fit: CGFloat,
        content: CGSize,
        available: CGSize
    ) {
        let key = String(
            format: "%@ fit=%.3f content=%.1fx%.1f available=%.1fx%.1f cell=%@%@",
            windowId ?? "-",
            Double(fit),
            Double(content.width), Double(content.height),
            Double(available.width), Double(available.height),
            cellWidthPixels.map(String.init) ?? "-",
            cellHeightPixels.map(String.init) ?? "-"
        )
        guard key != lastCanvasNote else { return }
        lastCanvasNote = key
        note("canvas \(key)")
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
        // Always cancel a pending resize: a transient viewport (navigation
        // transition, keyboard or safe-area settle) can schedule a larger
        // grid than the settled viewport, and the older task must not send it
        // after the settled size turns out to equal the last sent one.
        resizeTask?.cancel()
        if lastClientSize?.columns == columns, lastClientSize?.rows == rows {
            return
        }
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.sendClientResize(columns: columns, rows: rows)
        }
    }

    private func sendClientResize(columns: Int, rows: Int) {
        guard isAttached else { return }
        if lastClientSize?.columns == columns, lastClientSize?.rows == rows { return }
        note("refresh-client -C \(columns)x\(rows) (was \(lastClientSize.map { "\($0.columns)x\($0.rows)" } ?? "-"))")
        lastClientSize = (columns, rows)
        send("refresh-client -C \(columns)x\(rows)")
    }
}
