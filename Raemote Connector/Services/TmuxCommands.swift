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

/// Device queries whose answers Ghostty writes back through its input
/// callback. In tmux control mode tmux already answers the pane's queries;
/// the outer emulator's answer is not user input and must not be typed into
/// the pane with `send-keys` (a DA1 reply starts with `?` and puts `less`
/// into reverse-search mode).
nonisolated enum TmuxTerminalResponses {
    /// Remove complete terminal query responses from `data`, returning the
    /// bytes that remain user input plus the dropped responses.
    static func stripping(from data: Data) -> (kept: Data, dropped: Data) {
        let bytes = [UInt8](data)
        var kept: [UInt8] = []
        var dropped: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if let end = responseEnd(bytes, at: index) {
                dropped.append(contentsOf: bytes[index..<end])
                index = end
            } else {
                kept.append(bytes[index])
                index += 1
            }
        }
        return (Data(kept), Data(dropped))
    }

    private static func responseEnd(_ bytes: [UInt8], at index: Int) -> Int? {
        guard index + 1 < bytes.count, bytes[index] == 0x1B else { return nil }
        switch bytes[index + 1] {
        case 0x5B: // '[' CSI
            return csiResponseEnd(bytes, start: index)
        case 0x5D: // ']' OSC
            return oscResponseEnd(bytes, start: index)
        case 0x50: // 'P' DCS
            return dcsResponseEnd(bytes, start: index)
        default:
            return nil
        }
    }

    private static func csiResponseEnd(_ bytes: [UInt8], start: Int) -> Int? {
        var index = start + 2
        var params: [UInt8] = []
        while index < bytes.count, (0x30...0x3F).contains(bytes[index]) {
            params.append(bytes[index])
            index += 1
        }
        var intermediates: [UInt8] = []
        while index < bytes.count, (0x20...0x2F).contains(bytes[index]) {
            intermediates.append(bytes[index])
            index += 1
        }
        guard index < bytes.count, (0x40...0x7E).contains(bytes[index]) else { return nil }
        let final = bytes[index]
        let end = index + 1
        let paramText = String(decoding: params, as: UTF8.self)
        let intermediateText = String(decoding: intermediates, as: UTF8.self)
        let digitsAndSemicolons = paramText.allSatisfy { ($0.isASCII && ($0.isNumber || $0 == ";")) }
        switch final {
        case UInt8(ascii: "c"):
            // Primary/secondary device attributes: CSI ? … c, CSI > … c.
            guard paramText.hasPrefix("?") || paramText.hasPrefix(">") else { return nil }
            return end
        case UInt8(ascii: "y"):
            // DECRPM: CSI ? mode ; status $ y.
            guard paramText.hasPrefix("?"), intermediateText == "$" else { return nil }
            return end
        case UInt8(ascii: "R"):
            // Cursor position report: CSI row ; col R (or CSI ? row ; col R).
            let bare = paramText.hasPrefix("?") ? String(paramText.dropFirst()) : paramText
            guard bare.contains(";"), bare.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ";") }) else {
                return nil
            }
            return end
        case UInt8(ascii: "n"):
            // Device status report: CSI 0 n, CSI ? … n.
            guard digitsAndSemicolons || (paramText.hasPrefix("?") && paramText.dropFirst().allSatisfy { $0.isNumber || $0 == ";" }) else {
                return nil
            }
            return end
        case UInt8(ascii: "u"):
            // Kitty keyboard protocol query reply: CSI ? flags u.
            guard paramText.hasPrefix("?"), paramText.dropFirst().allSatisfy({ $0.isNumber || $0 == ";" }) else {
                return nil
            }
            return end
        default:
            return nil
        }
    }

    private static func oscResponseEnd(_ bytes: [UInt8], start: Int) -> Int? {
        var index = start + 2
        var content: [UInt8] = []
        while index < bytes.count {
            if bytes[index] == 0x07 { // BEL
                return isColorResponse(content) ? index + 1 : nil
            }
            if bytes[index] == 0x1B, index + 1 < bytes.count, bytes[index + 1] == 0x5C { // ST
                return isColorResponse(content) ? index + 2 : nil
            }
            content.append(bytes[index])
            index += 1
        }
        return nil
    }

    private static func isColorResponse(_ content: [UInt8]) -> Bool {
        let text = String(decoding: content, as: UTF8.self)
        guard text.hasPrefix("10;") || text.hasPrefix("11;") || text.hasPrefix("12;") || text.hasPrefix("4;") else {
            return false
        }
        return text.contains("rgb:")
    }

    private static func dcsResponseEnd(_ bytes: [UInt8], start: Int) -> Int? {
        var index = start + 2
        var content: [UInt8] = []
        while index + 1 < bytes.count {
            if bytes[index] == 0x1B, bytes[index + 1] == 0x5C { // ST
                let text = String(decoding: content, as: UTF8.self)
                let isResponse = text.hasPrefix(">|")
                    || text.hasPrefix("!|")
                    || text.hasPrefix("1+r")
                    || text.hasPrefix("1$r")
                return isResponse ? index + 2 : nil
            }
            content.append(bytes[index])
            index += 1
        }
        return nil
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
        // Address each row explicitly instead of separating rows with CRLF:
        // `capture-pane -N` pads lines to the pane width, and a full-width
        // row followed by line-feed can trip autowrap and scroll the screen
        // out from under the snapshot, leaving a blank pane. A cursor move
        // clears pending wrap and cannot scroll.
        var text = "\u{1B}[?1049\(modes.alternateScreen ? "h" : "l")\u{1B}[2J\u{1B}[H"
        for (index, line) in lines.enumerated() {
            if index > 0 { text += "\u{1B}[\(index + 1);1H" }
            text += line
        }
        text += "\u{1B}[0m"
        var data = Data(text.utf8)
        data.append(cursor.restoreSequence())
        data.append(modes.restoreSequence)
        return data
    }
}
