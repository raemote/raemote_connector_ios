import Foundation

/// FIFO correlation for tmux commands awaiting their `%begin`/`%end` block.
///
/// tmux answers commands strictly in order, so each completed response belongs
/// to the oldest pending command. Kept free of transport and UI so ordering,
/// overflow and timeout rules can be tested directly.
nonisolated struct TmuxCommandQueue {
    struct Pending {
        let handler: (([String], Bool) -> Void)?
        let sentAt: Date
    }

    static let defaultTimeout: TimeInterval = 30
    static let defaultLimit = 4096

    let timeout: TimeInterval
    let limit: Int
    private(set) var pending: [Pending] = []

    init(timeout: TimeInterval = TmuxCommandQueue.defaultTimeout, limit: Int = TmuxCommandQueue.defaultLimit) {
        self.timeout = timeout
        self.limit = limit
    }

    var isEmpty: Bool { pending.isEmpty }
    var count: Int { pending.count }
    var oldestSentAt: Date? { pending.first?.sentAt }

    /// Enqueue one command's handler. Returns false without changing the queue
    /// when the bounded queue is already full.
    mutating func enqueue(handler: (([String], Bool) -> Void)?, at sentAt: Date = Date()) -> Bool {
        guard pending.count < limit else { return false }
        pending.append(Pending(handler: handler, sentAt: sentAt))
        return true
    }

    /// Consume the oldest pending command for a completed response.
    /// `matched` is false for the startup block tmux emits before any command
    /// of ours was sent.
    mutating func complete(
        lines: [String],
        isError: Bool
    ) -> (matched: Bool, handler: (([String], Bool) -> Void)?) {
        guard !pending.isEmpty else { return (false, nil) }
        return (true, pending.removeFirst().handler)
    }

    /// True when the oldest command has waited at least `timeout` seconds.
    func isTimedOut(at now: Date) -> Bool {
        guard let oldestSentAt else { return false }
        return now.timeIntervalSince(oldestSentAt) >= timeout
    }

    /// Remove every pending command and return their handlers in order so the
    /// caller can fail them.
    mutating func drain() -> [(([String], Bool) -> Void)?] {
        let handlers = pending.map(\.handler)
        pending.removeAll()
        return handlers
    }

    mutating func removeAll() {
        pending.removeAll()
    }
}
