import Foundation

/// The tmux command lines Raemote sends in control mode, and the pure encoding
/// helpers behind them. Kept apart so command construction can be unit-tested
/// without a transport.
nonisolated enum TmuxCommands {
    /// The shell line that turns this SSH shell into a tmux control client.
    ///
    /// `new-session -A` attaches to the named session if it exists and creates
    /// it otherwise, so reconnecting after the app was backgrounded lands back
    /// in the same tmux session. `-u` forces UTF-8 regardless of the server's
    /// `LC_CTYPE` (otherwise tmux replaces non-ASCII output with underscores).
    /// `exec` replaces the shell, so leaving tmux also ends the SSH channel.
    static func launchCommand(sessionName: String) -> String {
        "exec tmux -u -CC new-session -A -s \(shellSingleQuoted(sanitizedSessionName(sessionName)))"
    }

    /// A tmux session name without line breaks or control characters. tmux
    /// itself rejects `.` and `:` in session names; strip those too so the
    /// attach cannot fail on an innocent-looking default.
    static func sanitizedSessionName(_ raw: String) -> String {
        let allowed = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
                && scalar != "."
                && scalar != ":"
                && scalar != " "
        }
        let cleaned = String(String.UnicodeScalarView(allowed))
        return cleaned.isEmpty ? "raemote" : String(cleaned.prefix(48))
    }

    static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Hex `send-keys -H` commands carrying `data` to one pane.
    ///
    /// `-H` takes one hexadecimal byte per argument and bypasses tmux's key
    /// name parser, so UTF-8 text, control bytes, escape sequences and
    /// bracketed-paste markers all travel unchanged. Long pastes are split into
    /// bounded command lines; splitting is safe at any byte because ordering
    /// inside the pane's pty is preserved.
    static func sendKeysCommands(
        paneId: String,
        data: Data,
        maxBytesPerCommand: Int = 512
    ) -> [String] {
        guard !data.isEmpty else { return [] }
        let limit = max(1, maxBytesPerCommand)
        let bytes = [UInt8](data)
        var commands: [String] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + limit, bytes.count)
            let hex = bytes[offset..<end]
                .map { String(format: "%02x", $0) }
                .joined(separator: " ")
            commands.append("send-keys -t \(sanitizedTarget(paneId)) -H \(hex)")
            offset = end
        }
        return commands
    }

    /// The snapshot used to paint a pane that already has content when the
    /// client attaches. `-e` keeps SGR colour, `-N` keeps trailing spaces so
    /// background colour reaches the pane edge.
    static func capturePaneCommand(paneId: String) -> String {
        "capture-pane -p -e -N -t \(sanitizedTarget(paneId))"
    }

    /// Where the pane's cursor is, whether it is visible, and the terminal
    /// modes the running program has enabled. The snapshot carries only
    /// cells, so without this the cursor stays at the end of the last
    /// captured line and full-screen programs lose their input modes.
    static func paneStateCommand(paneId: String) -> String {
        "display-message -p -t \(sanitizedTarget(paneId)) '#{cursor_x} #{cursor_y} #{cursor_flag} #{alternate_on} #{bracket_paste_flag} #{mouse_standard_flag} #{mouse_button_flag} #{mouse_all_flag} #{mouse_utf8_flag} #{mouse_sgr_flag} #{keypad_cursor_flag} #{keypad_flag} #{insert_flag}'"
    }

    /// One tab-separated row per window. Fixed fields come first; the window
    /// name is last so a name containing a tab cannot shift anything else.
    /// Move one tmux split border. tmux changes the boundary adjacent to the
    /// target pane in the given direction, growing the leading sibling for
    /// positive directions and shrinking it for negative ones.
    static func resizePaneCommand(
        paneId: String,
        direction: TmuxResizeDirection,
        cells: Int
    ) -> String? {
        guard cells > 0 else { return nil }
        return "resize-pane -t \(sanitizedTarget(paneId)) \(direction.rawValue) \(cells)"
    }

    static let listWindowsCommand =
        "list-windows -F '#{window_id}\t#{window_index}\t#{window_active}\t#{window_zoomed_flag}\t#{window_layout}\t#{window_visible_layout}\t#{window_name}'"

    static let listPanesCommand =
        "list-panes -a -F '#{window_id}\t#{pane_id}\t#{pane_active}'"

    /// A tmux command must be a single line: a newline would inject a second
    /// command. Targets and arguments here are internal (`%3`, `@1`) or
    /// sanitized, and this guard keeps that true if a caller is added later.
    static func singleLine(_ command: String) -> String {
        command
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func sanitizedTarget(_ target: String) -> String {
        let safe = target.filter { $0.isASCII && !$0.isWhitespace && $0 != ";" && $0 != "'" }
        return safe.isEmpty ? target : safe
    }
}

/// The cursor position tmux reports for one pane, zero-based in cells.
/// Kept separate from the snapshot text because `capture-pane` does not
/// include the cursor: the client has to place it after painting the cells.
nonisolated struct TmuxPaneCursor: Equatable, Sendable {
    let x: Int
    let y: Int
    let visible: Bool

    static func parse(_ lines: [String]) -> TmuxPaneCursor? {
        guard let line = lines.first else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        return parse(tokens: parts)
    }

    static func parse(tokens parts: [String]) -> TmuxPaneCursor? {
        guard parts.count >= 2,
              let x = Int(parts[0]), x >= 0,
              let y = Int(parts[1]), y >= 0 else { return nil }
        let visible = parts.count < 3 || parts[2] != "0"
        return TmuxPaneCursor(x: x, y: y, visible: visible)
    }

    /// Moves the terminal cursor to the tmux pane's cell and matches its
    /// visibility. The terminal grid is one-based; tmux reports zero-based.
    func restoreSequence() -> Data {
        let row = y + 1
        let column = x + 1
        return Data("\u{1B}[\(row);\(column)H\u{1B}[?25\(visible ? "h" : "l")".utf8)
    }
}

/// Terminal modes the running program enabled in one tmux pane. Restoring
/// these is what lets bracketed paste, mouse reporting and application cursor
/// keys keep working after a pane is rebuilt from a snapshot.
nonisolated struct TmuxPaneModes: Equatable, Sendable {
    var alternateScreen = false
    var bracketedPaste = false
    var mouseStandard = false
    var mouseButton = false
    var mouseAll = false
    var mouseUTF8 = false
    var mouseSGR = false
    var cursorKeysApplication = false
    var keypadApplication = false
    var insertMode = false

    static func parse(tokens: [String]) -> TmuxPaneModes? {
        guard tokens.count >= 10 else { return nil }
        func enabled(_ index: Int) -> Bool { tokens[index] == "1" }
        return TmuxPaneModes(
            alternateScreen: enabled(0),
            bracketedPaste: enabled(1),
            mouseStandard: enabled(2),
            mouseButton: enabled(3),
            mouseAll: enabled(4),
            mouseUTF8: enabled(5),
            mouseSGR: enabled(6),
            cursorKeysApplication: enabled(7),
            keypadApplication: enabled(8),
            insertMode: enabled(9)
        )
    }

    /// Emit the mode flags explicitly in both directions so a stale mode from
    /// an earlier program cannot leak into the rebuilt pane.
    var restoreSequence: Data {
        var sequence = Self.decMode(2004, bracketedPaste)
        sequence += Self.decMode(1000, mouseStandard)
        sequence += Self.decMode(1002, mouseButton)
        sequence += Self.decMode(1003, mouseAll)
        sequence += Self.decMode(1005, mouseUTF8)
        sequence += Self.decMode(1006, mouseSGR)
        sequence += Self.decMode(1, cursorKeysApplication)
        sequence += keypadApplication ? "\u{1B}=" : "\u{1B}>"
        sequence += Self.insertMode(insertMode)
        return Data(sequence.utf8)
    }

    private static func decMode(_ number: Int, _ enabled: Bool) -> String {
        "\u{1B}[?\(number)\(enabled ? "h" : "l")"
    }

    private static func insertMode(_ enabled: Bool) -> String {
        "\u{1B}[4\(enabled ? "h" : "l")"
    }
}

/// Everything needed to rebuild one pane from `capture-pane` output: cursor
/// cell/visibility plus the program's active terminal modes.
nonisolated struct TmuxPaneState: Equatable, Sendable {
    let cursor: TmuxPaneCursor
    let modes: TmuxPaneModes

    static func parse(_ lines: [String]) -> TmuxPaneState? {
        guard let line = lines.first else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 13,
              let cursor = TmuxPaneCursor.parse(tokens: Array(parts.prefix(3))),
              let modes = TmuxPaneModes.parse(tokens: Array(parts.dropFirst(3).prefix(10))) else {
            return nil
        }
        return TmuxPaneState(cursor: cursor, modes: modes)
    }

    /// Build the byte stream that restores the pane. The screen buffer is
    /// selected before painting — an alternate-screen snapshot painted on the
    /// primary buffer would land on the wrong page, and entering alternate
    /// screen afterwards would clear it. Independent input modes go last.
    func snapshotSequence(lines: [String]) -> Data {
        var text = "\u{1B}[?1049\(modes.alternateScreen ? "h" : "l")\u{1B}[2J\u{1B}[H"
        for (index, line) in lines.enumerated() {
            if index > 0 { text += "\r\n" }
            text += line
        }
        var data = Data(text.utf8)
        data.append(cursor.restoreSequence())
        data.append(modes.restoreSequence)
        return data
    }
}
