import Foundation

/// One tmux window as the UI knows it.
nonisolated struct TmuxWindow: Identifiable, Equatable, Sendable {
    let id: String
    var index: Int
    var name: String
    /// The window's stored layout (all panes, even while zoomed).
    var layout: TmuxLayout?
    var activePaneId: String?
    /// What this client should display; differs from `layout` while zoomed.
    var visibleLayout: TmuxLayout? = nil
    var isZoomed = false

    /// The layout to draw and fit panes to.
    var displayLayout: TmuxLayout? { visibleLayout ?? layout }
}

/// Something the session must do after applying a protocol event, expressed
/// without touching terminal surfaces or UIKit.
nonisolated enum TmuxControlEffect: Equatable, Sendable {
    case focusPane(String)
}

/// Pure tmux control-mode state: windows, layouts, the active window and the
/// focused pane — including the pending focus hand-off when a window or pane
/// notification arrives before its layout.
///
/// No transport, terminal emulator or responder chain lives here, so the
/// ordering rules can be tested directly. `hadFocus` is supplied by the
/// session, which is the only layer that can inspect the keyboard owner.
nonisolated struct TmuxControlState: Equatable, Sendable {
    var sessionName: String
    /// The tmux session this control client is attached to (`$0`). Window
    /// notifications name their session; another session's active-window
    /// change must not move ours.
    private(set) var sessionId: String?
    private(set) var windows: [TmuxWindow]
    private(set) var activeWindowId: String?
    private(set) var focusedPaneId: String?
    private var pendingWindowFocus = false
    private var pendingFocusPaneId: String?

    init(
        sessionName: String = "",
        sessionId: String? = nil,
        windows: [TmuxWindow] = [],
        activeWindowId: String? = nil,
        focusedPaneId: String? = nil
    ) {
        self.sessionName = sessionName
        self.sessionId = sessionId
        self.windows = windows
        self.activeWindowId = activeWindowId
        self.focusedPaneId = focusedPaneId
    }

    /// Apply a protocol event. Events with external side effects (`%output`,
    /// command responses, `%exit`, stray text) are handled by the session and
    /// return no effects here.
    mutating func apply(_ event: TmuxControlEvent, hadFocus: Bool) -> [TmuxControlEffect] {
        switch event {
        case .windowAdd(let windowId):
            addWindowIfMissing(windowId)
            return []
        case .windowClose(let windowId):
            windows.removeAll { $0.id == windowId }
            if activeWindowId == windowId
                || !windows.contains(where: { $0.id == activeWindowId }) {
                return activateWindow(windows.first?.id, hadFocus: hadFocus)
            }
            return ensureFocusedPane(hadFocus: hadFocus)
        case .windowRenamed(let windowId, let name):
            updateWindow(windowId) { $0.name = name }
            return []
        case .windowPaneChanged(let windowId, let paneId):
            updateWindow(windowId) { $0.activePaneId = paneId }
            guard windowId == activeWindowId, paneId != focusedPaneId else {
                return []
            }
            focusedPaneId = paneId
            pendingFocusPaneId = hadFocus ? paneId : nil
            if hadFocus { pendingWindowFocus = false }
            return applyPendingWindowFocus()
        case .sessionWindowChanged(let sessionId, let windowId):
            if let attached = self.sessionId, attached != sessionId {
                return []
            }
            return activateWindow(windowId, hadFocus: hadFocus)
        case .sessionChanged(let sessionId, let name):
            self.sessionId = sessionId
            sessionName = name
            return []
        case .sessionRenamed(let name):
            sessionName = name
            return []
        case .layoutChange(let windowId, let layout, let visibleLayout, let zoomed):
            guard let stored = TmuxLayout.parse(layout) else { return [] }
            let visible = TmuxLayout.parse(visibleLayout) ?? stored
            return applyLayout(
                stored,
                visible: visible,
                zoomed: zoomed,
                windowId: windowId,
                hadFocus: hadFocus
            )
        default:
            return []
        }
    }

    /// Apply the result of `list-windows`. The format is fixed as
    /// `id \t index \t active \t zoomed \t layout \t visible-layout \t name`,
    /// with the name last so a name containing tabs cannot shift fields.
    mutating func applyWindowList(_ lines: [String], hadFocus: Bool) -> [TmuxControlEffect] {
        var parsed: [TmuxWindow] = []
        var active: String?
        for line in lines {
            let parts = line.split(separator: "\t", maxSplits: 6, omittingEmptySubsequences: false)
                .map(String.init)
            guard parts.count >= 7, parts[0].hasPrefix("@") else { continue }
            let id = parts[0]
            let existing = windows.first { $0.id == id }
            let layout = TmuxLayout.parse(parts[4]) ?? existing?.layout
            let visible = TmuxLayout.parse(parts[5]) ?? layout
            var window = TmuxWindow(
                id: id,
                index: Int(parts[1]) ?? 0,
                name: parts[6],
                layout: layout,
                activePaneId: existing?.activePaneId,
                visibleLayout: visible,
                isZoomed: parts[3] == "1"
            )
            if parts[2] == "1" { active = id }
            window = withActivePane(window)
            parsed.append(window)
        }
        guard !parsed.isEmpty else { return [] }
        windows = parsed.sorted { lhs, rhs in
            lhs.index != rhs.index ? lhs.index < rhs.index : lhs.id < rhs.id
        }
        if let active {
            return activateWindow(active, hadFocus: hadFocus)
        }
        if activeWindowId == nil || !windows.contains(where: { $0.id == activeWindowId }) {
            return activateWindow(windows.first?.id, hadFocus: hadFocus)
        }
        return ensureFocusedPane(hadFocus: hadFocus)
    }

    /// Apply the result of `list-panes -a`, remembering each window's active
    /// pane. The format is `window_id \t pane_id \t pane_active`.
    mutating func applyPaneList(_ lines: [String], hadFocus: Bool) -> [TmuxControlEffect] {
        for line in lines {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map(String.init)
            guard parts.count >= 3, parts[1].hasPrefix("%") else { continue }
            if parts[2] == "1" {
                updateWindow(parts[0]) { $0.activePaneId = parts[1] }
            }
        }
        return ensureFocusedPane(hadFocus: hadFocus)
    }

    /// A user tap on a pane: focus immediately, clearing any pending
    /// hand-off. Returns whether the focused pane changed (so the caller sends
    /// `select-pane`).
    mutating func focusPane(_ paneId: String) -> Bool {
        pendingWindowFocus = false
        pendingFocusPaneId = nil
        guard focusedPaneId != paneId else { return false }
        focusedPaneId = paneId
        return true
    }

    // MARK: - Mutations

    private mutating func addWindowIfMissing(_ windowId: String) {
        guard !windows.contains(where: { $0.id == windowId }) else { return }
        windows.append(TmuxWindow(
            id: windowId,
            index: windows.count,
            name: "",
            layout: nil,
            activePaneId: nil
        ))
    }

    private mutating func updateWindow(_ id: String, _ mutate: (inout TmuxWindow) -> Void) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        mutate(&windows[index])
    }

    private mutating func applyLayout(
        _ layout: TmuxLayout,
        visible: TmuxLayout,
        zoomed: Bool,
        windowId: String,
        hadFocus: Bool
    ) -> [TmuxControlEffect] {
        if let index = windows.firstIndex(where: { $0.id == windowId }) {
            windows[index].layout = layout
            windows[index].visibleLayout = visible
            windows[index].isZoomed = zoomed
        } else {
            windows.append(TmuxWindow(
                id: windowId,
                index: windows.count,
                name: "",
                layout: layout,
                activePaneId: nil,
                visibleLayout: visible,
                isZoomed: zoomed
            ))
        }
        return ensureFocusedPane(hadFocus: hadFocus)
    }

    private func withActivePane(_ window: TmuxWindow) -> TmuxWindow {
        var copy = window
        if copy.activePaneId == nil,
           let layout = copy.displayLayout,
           layout.panes.count == 1 {
            copy.activePaneId = layout.panes.first?.paneId
        }
        return copy
    }

    mutating func activateWindow(
        _ windowId: String?,
        hadFocus: Bool
    ) -> [TmuxControlEffect] {
        let previous = activeWindowId
        if previous != windowId {
            pendingWindowFocus = windowId != nil && hadFocus
            pendingFocusPaneId = nil
        }
        activeWindowId = windowId
        return ensureFocusedPane(hadFocus: hadFocus)
    }

    private mutating func ensureFocusedPane(hadFocus: Bool) -> [TmuxControlEffect] {
        guard let active = activeWindowId,
              let window = windows.first(where: { $0.id == active }) else {
            focusedPaneId = nil
            return []
        }
        let paneIds = window.displayLayout?.panes.map(\.paneId) ?? []
        if let focused = focusedPaneId, paneIds.contains(focused) {
            return applyPendingWindowFocus()
        }
        let previous = focusedPaneId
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
        return applyPendingWindowFocus()
    }

    private mutating func applyPendingWindowFocus() -> [TmuxControlEffect] {
        guard let active = activeWindowId,
              let focused = focusedPaneId,
              pendingWindowFocus || pendingFocusPaneId == focused,
              let window = windows.first(where: { $0.id == active }),
              let layout = window.displayLayout,
              layout.panes.contains(where: { $0.paneId == focused }) else {
            return []
        }
        pendingWindowFocus = false
        pendingFocusPaneId = nil
        return [.focusPane(focused)]
    }
}
