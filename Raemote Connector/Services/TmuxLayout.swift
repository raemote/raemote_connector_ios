import Foundation

/// One pane placed inside a tmux window, in tmux cell coordinates.
nonisolated struct TmuxPaneRect: Equatable, Sendable, Identifiable {
    let paneId: String
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    var id: String { paneId }
}

/// A parsed tmux window layout string (the `#{window_layout}` format).
///
/// Example: `bb62,159x48,0,0{79x48,0,0,0,79x48,80,0,1}` is a window of
/// 159x48 cells with two side-by-side panes `%0` (79x48 at 0,0) and `%1`
/// (79x48 at 80,0). `{…}` means side by side, `[…]` means stacked.
nonisolated struct TmuxLayout: Equatable, Sendable {
    enum Axis: Equatable, Sendable {
        case horizontal
        case vertical
    }

    indirect enum Node: Equatable, Sendable {
        case pane(TmuxPaneRect)
        case split(axis: Axis, children: [Node])
    }

    let width: Int
    let height: Int
    let root: Node

    /// Pane geometry in layout order (the order tmux reports them).
    var panes: [TmuxPaneRect] {
        var result: [TmuxPaneRect] = []
        func collect(_ node: Node) {
            switch node {
            case .pane(let rect): result.append(rect)
            case .split(_, let children): children.forEach(collect)
            }
        }
        collect(root)
        return result
    }

    static func parse(_ string: String) -> TmuxLayout? {
        var scanner = Scanner(text: string.trimmingCharacters(in: .whitespacesAndNewlines))
        // The root layout starts with a 4-hex-digit checksum, `<checksum>,…`.
        // Nested nodes begin directly with `<width>x<height>,…`.
        if let checksum = scanner.peekToken(stop: ","), checksum.count == 4,
           !checksum.lowercased().contains("x"),
           checksum.allSatisfy({ $0.isHexDigit }) {
            _ = scanner.consume(through: ",")
        }
        guard let dimensions = scanner.consumeDimensions() else { return nil }
        guard let root = parseNodeBody(&scanner, dimensions: dimensions) else { return nil }
        guard scanner.isAtEnd else { return nil }
        return TmuxLayout(width: dimensions.width, height: dimensions.height, root: root)
    }

    // MARK: - Parsing

    private static func parseNode(_ scanner: inout Scanner) -> Node? {
        guard let dimensions = scanner.consumeDimensions() else { return nil }
        return parseNodeBody(&scanner, dimensions: dimensions)
    }

    private static func parseNodeBody(
        _ scanner: inout Scanner,
        dimensions: (width: Int, height: Int, x: Int, y: Int)
    ) -> Node? {
        guard !scanner.isAtEnd else { return nil }
        let marker = scanner.peekCharacter()
        if marker == "," {
            _ = scanner.consume(through: ",")
            guard let number = scanner.consumeNumber() else { return nil }
            // Pane ids in layout strings omit their leading '%'.
            let paneId = number.hasPrefix("%") ? number : "%\(number)"
            return .pane(TmuxPaneRect(
                paneId: paneId,
                x: dimensions.x,
                y: dimensions.y,
                width: dimensions.width,
                height: dimensions.height
            ))
        }
        var axis: Axis?
        var closing: Character?
        if marker == "{" {
            axis = .horizontal
            closing = "}"
        } else if marker == "[" {
            axis = .vertical
            closing = "]"
        }
        guard let axis, let closing else { return nil }
        scanner.advance()
        var children: [Node] = []
        guard let first = parseNode(&scanner) else { return nil }
        children.append(first)
        while scanner.peekCharacter() == "," {
            scanner.advance()
            guard let next = parseNode(&scanner) else { return nil }
            children.append(next)
        }
        guard scanner.peekCharacter() == closing else { return nil }
        scanner.advance()
        return .split(axis: axis, children: children)
    }

    /// A cursor over the layout string. All layout tokens are ASCII, but the
    /// scanner indexes `Character`s to keep the parser readable.
    private struct Scanner {
        private let characters: [Character]
        private var index = 0

        init(text: String) {
            characters = Array(text)
        }

        var isAtEnd: Bool { index >= characters.count }

        func peekCharacter() -> Character? {
            isAtEnd ? nil : characters[index]
        }

        func peekToken(stop: Character) -> String? {
            var cursor = index
            var token = ""
            while cursor < characters.count, characters[cursor] != stop {
                token.append(characters[cursor])
                cursor += 1
            }
            return cursor > index ? token : nil
        }

        @discardableResult
        mutating func consume(through character: Character) -> String {
            var result = ""
            while index < characters.count {
                let current = characters[index]
                index += 1
                if current == character { break }
                result.append(current)
            }
            return result
        }

        mutating func advance() {
            if index < characters.count { index += 1 }
        }

        mutating func consumeNumber() -> String? {
            let start = index
            if peekCharacter() == "%" { index += 1 }
            while let character = peekCharacter(), character.isNumber {
                index += 1
            }
            guard index > start else { return nil }
            return String(characters[start..<index])
        }

        mutating func consumeDimensions() -> (width: Int, height: Int, x: Int, y: Int)? {
            let start = index
            guard let widthText = consumeNumber(),
                  let width = Int(widthText),
                  peekCharacter() == "x" else {
                index = start
                return nil
            }
            advance()
            guard let heightText = consumeNumber(),
                  let height = Int(heightText),
                  peekCharacter() == "," else {
                index = start
                return nil
            }
            advance()
            guard let xText = consumeNumber(),
                  let x = Int(xText),
                  peekCharacter() == "," else {
                index = start
                return nil
            }
            advance()
            guard let yText = consumeNumber(),
                  let y = Int(yText) else {
                index = start
                return nil
            }
            return (width, height, x, y)
        }
    }
}

extension TmuxLayout {
    /// Panes in `stored` that this (displayed) layout does not show, such as
    /// the siblings hidden while a tmux window is zoomed.
    func hiddenPaneRects(comparedTo stored: TmuxLayout) -> [TmuxPaneRect] {
        let visible = Set(panes.map(\.paneId))
        return stored.panes.filter { !visible.contains($0.paneId) }
    }
}
