import CoreGraphics
import Foundation

/// Direction passed to `resize-pane` when a divider is dragged.
nonisolated enum TmuxResizeDirection: String, Sendable {
    case left = "-L"
    case right = "-R"
    case up = "-U"
    case down = "-D"
}

/// One draggable divider between adjacent children of a layout split.
///
/// Geometry is in tmux cells: `position` is the boundary's centre along its
/// perpendicular axis, and `start`/`length` describe the span of the border.
nonisolated struct TmuxDivider: Identifiable, Equatable, Sendable {
    enum Orientation: Equatable, Sendable {
        /// Separates side-by-side panes; a vertical line dragged left/right.
        case vertical
        /// Separates stacked panes; a horizontal line dragged up/down.
        case horizontal
    }

    let id: String
    let targetPaneId: String
    let orientation: Orientation
    let position: Double
    let start: Double
    let length: Double

    /// Encode a cumulative drag as an incremental tmux resize command.
    /// Positive cells move the divider right (vertical) or down (horizontal);
    /// negative moves it left or up.
    func command(cells: Int) -> String? {
        guard cells != 0 else { return nil }
        let direction: TmuxResizeDirection
        switch orientation {
        case .vertical:
            direction = cells > 0 ? .right : .left
        case .horizontal:
            direction = cells > 0 ? .down : .up
        }
        return TmuxCommands.resizePaneCommand(
            paneId: targetPaneId,
            direction: direction,
            cells: abs(cells)
        )
    }
}

/// Converts cumulative finger translation to incremental cell steps. Keeping
/// this pure lets the gesture send one command per crossed cell boundary and
/// stay testable without SwiftUI.
nonisolated struct TmuxDividerDrag: Equatable, Sendable {
    let cellPoints: CGFloat
    private(set) var lastRequestedCell = 0

    init(cellPoints: CGFloat) {
        self.cellPoints = max(cellPoints, 1)
    }

    mutating func update(translation: CGFloat) -> Int {
        let cell = Int((translation / cellPoints).rounded())
        let delta = cell - lastRequestedCell
        guard delta != 0 else { return 0 }
        lastRequestedCell = cell
        return delta
    }

    mutating func finish() {
        lastRequestedCell = 0
    }
}

extension TmuxLayout {
    /// Every draggable border between adjacent children in this layout tree.
    var dividers: [TmuxDivider] {
        var result: [TmuxDivider] = []
        collectDividers(root, path: "", into: &result)
        return result
    }

    private struct Bounds {
        let minX: Int
        let minY: Int
        let maxX: Int
        let maxY: Int
    }

    private func collectDividers(
        _ node: Node,
        path: String,
        into result: inout [TmuxDivider]
    ) {
        guard case .split(let axis, let children) = node else { return }
        let bounds = children.map(Self.bounds)
        let childPanes = children.map(Self.panes)
        for index in 0 ..< max(0, children.count - 1) {
            let leading = bounds[index]
            let trailing = bounds[index + 1]
            let id = "\(path)/\(index)"
            switch axis {
            case .horizontal:
                let start = max(leading.minY, trailing.minY)
                let end = min(leading.maxY, trailing.maxY)
                guard end > start,
                      let target = Self.paneTouchingRight(childPanes[index])
                        ?? childPanes[index].first else { continue }
                result.append(TmuxDivider(
                    id: id,
                    targetPaneId: target.paneId,
                    orientation: .vertical,
                    position: Double(leading.maxX + trailing.minX) / 2,
                    start: Double(start),
                    length: Double(end - start)
                ))
            case .vertical:
                let start = max(leading.minX, trailing.minX)
                let end = min(leading.maxX, trailing.maxX)
                guard end > start,
                      let target = Self.paneTouchingBottom(childPanes[index])
                        ?? childPanes[index].first else { continue }
                result.append(TmuxDivider(
                    id: id,
                    targetPaneId: target.paneId,
                    orientation: .horizontal,
                    position: Double(leading.maxY + trailing.minY) / 2,
                    start: Double(start),
                    length: Double(end - start)
                ))
            }
        }
        for (index, child) in children.enumerated() {
            collectDividers(child, path: "\(path)/\(index)", into: &result)
        }
    }

    private static func panes(_ node: Node) -> [TmuxPaneRect] {
        switch node {
        case .pane(let rect):
            return [rect]
        case .split(_, let children):
            return children.flatMap(panes)
        }
    }

    private static func bounds(_ node: Node) -> Bounds {
        let rects = panes(node)
        guard let first = rects.first else { return Bounds(minX: 0, minY: 0, maxX: 0, maxY: 0) }
        var minX = first.x
        var minY = first.y
        var maxX = first.x + first.width
        var maxY = first.y + first.height
        for rect in rects.dropFirst() {
            minX = min(minX, rect.x)
            minY = min(minY, rect.y)
            maxX = max(maxX, rect.x + rect.width)
            maxY = max(maxY, rect.y + rect.height)
        }
        return Bounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    private static func paneTouchingRight(_ panes: [TmuxPaneRect]) -> TmuxPaneRect? {
        guard let edge = panes.map({ $0.x + $0.width }).max() else { return nil }
        return panes.first { $0.x + $0.width == edge }
    }

    private static func paneTouchingBottom(_ panes: [TmuxPaneRect]) -> TmuxPaneRect? {
        guard let edge = panes.map({ $0.y + $0.height }).max() else { return nil }
        return panes.first { $0.y + $0.height == edge }
    }
}
