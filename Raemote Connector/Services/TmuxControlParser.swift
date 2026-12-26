import Foundation

/// One event decoded from tmux control mode (`tmux -CC`).
///
/// The protocol is line-oriented: notifications start with `%` and arrive
/// asynchronously, while a command's output is wrapped in `%begin` … `%end`
/// (or `%error`). No notification ever appears inside a command block.
nonisolated enum TmuxControlEvent: Equatable, Sendable {
    case response(cmdNum: Int, lines: [String], isError: Bool)
    case output(paneId: String, data: Data)
    case windowAdd(windowId: String)
    case windowClose(windowId: String)
    case windowRenamed(windowId: String, name: String)
    case windowPaneChanged(windowId: String, paneId: String)
    case sessionWindowChanged(sessionId: String, windowId: String)
    case sessionChanged(sessionId: String, name: String)
    case sessionRenamed(name: String)
    case layoutChange(windowId: String, layout: String, visibleLayout: String, zoomed: Bool)
    case paneModeChanged(paneId: String)
    case exit(reason: String)
    case sessionsChanged
    case unknown(line: String)
    /// A plain line outside any command block (for example a shell error when
    /// `tmux` is not installed).
    case stray(line: String)
}

/// Parses tmux's control-mode byte stream into events.
///
/// Pure and synchronous (no actor, no I/O) so the wire protocol can be tested
/// without a transport. Bytes are kept as `Data` until the end: `%output`
/// values are octal escapes mixed with raw UTF-8 pane bytes, which a lossy
/// `String` round-trip would corrupt.
nonisolated struct TmuxControlParser: Sendable {
    private var buffer = Data()
    private var didStripPreamble = false
    private var pending: (cmdNum: Int, lines: [String])?

    init() {}

    /// Feed newly received bytes and return the events they complete (zero or
    /// more; a line split across reads is buffered until its newline arrives).
    mutating func feed(_ data: Data) -> [TmuxControlEvent] {
        buffer.append(data)
        if !didStripPreamble {
            guard stripPreambleIfNeeded() else { return [] }
        }
        var events: [TmuxControlEvent] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            buffer.removeSubrange(buffer.startIndex...newline)
            if let event = processLine(line) {
                events.append(event)
            }
        }
        return events
    }

    /// Drop the DCS prefix `ESC P 1000 p` tmux writes before its first `%`.
    /// Returns false while the prefix is incomplete (waiting for more bytes).
    private mutating func stripPreambleIfNeeded() -> Bool {
        guard !buffer.isEmpty else { return false }
        if buffer[buffer.startIndex] != 0x1B {
            didStripPreamble = true
            return true
        }
        guard buffer.count >= 2 else { return false }
        guard buffer[buffer.startIndex + 1] == 0x50 else {
            didStripPreamble = true
            return true
        }
        // DCS ends with a final byte 'p' (0x70) for tmux's control prefix.
        guard let end = buffer.dropFirst(2).firstIndex(of: 0x70) else {
            return false
        }
        buffer.removeSubrange(buffer.startIndex...end)
        didStripPreamble = true
        return true
    }

    private mutating func processLine(_ line: Data) -> TmuxControlEvent? {
        // Inside a command block every line is command output until the
        // block's own `%end`/`%error` arrives. Pane text can start with `%`
        // (`capture-pane` happily returns lines beginning `%end 1 2 0` or
        // `%output %0 ...`), so only a terminator carrying the open block's
        // command number closes it; anything else stays in the response.
        if let current = pending {
            if let isError = responseTerminator(line, cmdNum: current.cmdNum) {
                pending = nil
                return .response(cmdNum: current.cmdNum, lines: current.lines, isError: isError)
            }
            pending?.lines.append(String(decoding: line, as: UTF8.self))
            return nil
        }

        guard line.first == 0x25 else { // '%'
            let text = String(decoding: line, as: UTF8.self)
            return text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : .stray(line: text)
        }

        // `%output` and `%extended-output` carry raw pane bytes and are parsed
        // byte-wise. Everything else is ASCII header text.
        if hasPrefix(line, "%output ") {
            return parseOutput(line, extended: false)
        }
        if hasPrefix(line, "%extended-output ") {
            return parseOutput(line, extended: true)
        }

        let text = String(decoding: line, as: UTF8.self)
        let name = text.prefix(while: { $0 != " " })
        let args = String(text.dropFirst(name.count).drop(while: { $0 == " " }))
        switch name {
        case "%begin":
            let parts = args.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2, let cmd = Int(parts[1]) else { return nil }
            pending = (cmd, [])
        case "%end", "%error":
            // Terminators are handled by the open block above.
            return nil
        case "%layout-change":
            let parts = args.split(separator: " ", maxSplits: 3).map { String($0) }
            guard parts.count >= 2 else { return nil }
            let visible = parts.count >= 3 ? parts[2] : parts[1]
            let flags = parts.count >= 4 ? parts[3] : ""
            return .layoutChange(
                windowId: parts[0],
                layout: parts[1],
                visibleLayout: visible,
                zoomed: flags.contains("Z")
            )
        case "%window-add":
            return .windowAdd(windowId: String(args))
        case "%window-close":
            return .windowClose(windowId: String(args))
        case "%window-renamed":
            return splitFirst(args).map { .windowRenamed(windowId: $0.0, name: $0.1) }
        case "%window-pane-changed":
            let parts = args.split(separator: " ", maxSplits: 1).map { String($0) }
            guard parts.count == 2 else { return nil }
            return .windowPaneChanged(windowId: parts[0], paneId: parts[1])
        case "%session-window-changed":
            let parts = args.split(separator: " ", maxSplits: 1).map { String($0) }
            guard parts.count == 2 else { return nil }
            return .sessionWindowChanged(sessionId: parts[0], windowId: parts[1])
        case "%session-changed":
            return splitFirst(args).map { .sessionChanged(sessionId: $0.0, name: $0.1) }
        case "%session-renamed":
            return .sessionRenamed(name: String(args))
        case "%pane-mode-changed":
            return .paneModeChanged(paneId: String(args))
        case "%exit":
            return .exit(reason: String(args))
        case "%sessions-changed":
            return .sessionsChanged
        default:
            return .unknown(line: text)
        }
        return nil
    }

    /// Whether `line` closes the open command block. tmux writes
    /// `%end <time> <number> <flags>` (or `%error …`) with the number from
    /// `%begin`; a captured pane line that merely looks like a terminator
    /// carries a different number and stays payload.
    private func responseTerminator(_ line: Data, cmdNum: Int) -> Bool? {
        guard line.first == 0x25 else { return nil }
        let text = String(decoding: line, as: UTF8.self)
        let isError: Bool
        if text == "%end" || text.hasPrefix("%end ") {
            isError = false
        } else if text == "%error" || text.hasPrefix("%error ") {
            isError = true
        } else {
            return nil
        }
        let parts = text.split(separator: " ", omittingEmptySubsequences: true)
        if parts.count >= 3, let number = Int(parts[2]) {
            guard number == cmdNum else { return nil }
        }
        return isError
    }

    private func hasPrefix(_ line: Data, _ prefix: String) -> Bool {
        let bytes = Array(prefix.utf8)
        guard line.count >= bytes.count else { return false }
        return Array(line.prefix(bytes.count)) == bytes
    }

    private func splitFirst(_ args: String) -> (String, String)? {
        guard let space = args.firstIndex(of: " ") else {
            return args.isEmpty ? nil : (args, "")
        }
        return (String(args[..<space]), String(args[args.index(after: space)...]))
    }

    /// `%output %3 <escaped>` or
    /// `%extended-output %3 <age> ... : <escaped>`.
    private func parseOutput(_ line: Data, extended: Bool) -> TmuxControlEvent? {
        let bytes = Array(line)
        guard let firstSpace = bytes.firstIndex(of: 0x20) else { return nil }
        var cursor = firstSpace + 1
        guard let paneEnd = bytes[cursor...].firstIndex(of: 0x20) else { return nil }
        let paneId = String(decoding: bytes[cursor..<paneEnd], as: UTF8.self)
        cursor = paneEnd + 1
        var value: ArraySlice<UInt8>
        if extended {
            // extended format ends its header at " : " before the value
            guard let colon = bytes[cursor...].firstIndex(of: UInt8(ascii: ":")) else {
                return nil
            }
            cursor = colon + 1
            if cursor < bytes.count, bytes[cursor] == 0x20 { cursor += 1 }
            value = bytes[cursor...]
        } else {
            value = bytes[cursor...]
        }
        return .output(paneId: paneId, data: Self.unescape(Array(value)))
    }

    /// Undo tmux's `%output` escaping: non-printable bytes and backslash are
    /// written as octal `\ooo`; everything else passes through untouched.
    nonisolated static func unescape(_ bytes: [UInt8]) -> Data {
        var out = Data(capacity: bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x5C, index + 3 < bytes.count,
               let first = octalDigit(bytes[index + 1]),
               let second = octalDigit(bytes[index + 2]),
               let third = octalDigit(bytes[index + 3]) {
                let value = (first << 6) | (second << 3) | third
                out.append(value)
                index += 4
            } else {
                out.append(byte)
                index += 1
            }
        }
        return out
    }

    private nonisolated static func octalDigit(_ byte: UInt8) -> UInt8? {
        guard byte >= 0x30, byte <= 0x37 else { return nil }
        return byte - 0x30
    }
}
