import Foundation

/// What the client is doing on the way to `connected`, and how long it has been
/// doing it.
///
/// Connecting to a server means finding a path between two devices through
/// NATs, relays and the odd sleeping laptop: seconds (sometimes tens of them)
/// in which nothing at all is visible. Silence is what makes that wait feel
/// like a hang, so every attempt carries its stage and start time, and the UI
/// narrates them (see `ConnectionCopy`) instead of showing one frozen
/// "Connecting…".
///
/// Deliberately dumb: the monitor records it, the views read it, and nothing
/// here owns a timer. The copy is a pure function of `(stage, elapsed)`, so a
/// `TimelineView` tick makes the screen move and the whole narration stays
/// unit-testable.
nonisolated struct ConnectionProgress: Equatable, Sendable {
    /// The phases of one connection attempt, in the order they happen.
    enum Stage: Equatable, Sendable {
        /// Binding this device's iroh endpoint. Quick, but not instant.
        case waking
        /// Dialing the server: address discovery, relay, NAT traversal and the
        /// QUIC handshake all live inside this one call. The long one.
        case knocking
        /// Dialed; now confirming the server actually answers a request.
        case greeted
    }

    var stage: Stage
    /// When this attempt began. Kept across quick retries, so the elapsed clock
    /// climbs steadily instead of snapping back to zero on every attempt.
    var startedAt: Date

    /// Seconds since the attempt began (never negative, so a clock skew can't
    /// render "-2s").
    func elapsed(now: Date = .now) -> TimeInterval {
        max(0, now.timeIntervalSince(startedAt))
    }
}

/// The words for a connection attempt in flight.
///
/// Two jobs: keep the line changing while the client works (a rotating phrase
/// advances with elapsed time, so it is never a still frame), and stop being
/// cute once the wait stops being ordinary (a hint at 20 s, the likely cause at
/// 45 s). Everything here is pure, hence trivially testable — no view, no
/// clock, no timer.
nonisolated enum ConnectionCopy {
    /// How long one line stays on screen before the next takes over.
    static let lineDuration: TimeInterval = 2.6
    /// After this long the wait is no longer "normal", and a hint appears.
    static let patienceAfter: TimeInterval = 20
    /// After this long, name the most likely reason.
    static let stuckAfter: TimeInterval = 45

    /// The phrases for a stage, in the order they play. `.knocking` gets the
    /// most: it is where the whole wait actually happens.
    static func lines(for stage: ConnectionProgress.Stage) -> [String] {
        switch stage {
        case .waking:
            [
                String(localized: "Waking up…"),
                String(localized: "Gearing up…"),
                String(localized: "Stretching the network legs…"),
                String(localized: "Finding our bearings…"),
            ]
        case .knocking:
            [
                String(localized: "Working it out with the network…"),
                String(localized: "Punching through…"),
                String(localized: "Looking for your server…"),
                String(localized: "Poking a few NATs, politely…"),
                String(localized: "Asking a relay for directions…"),
                String(localized: "Knocking on your server’s door…"),
                String(localized: "Opening a tunnel…"),
                String(localized: "Shaking hands…"),
            ]
        case .greeted:
            [
                String(localized: "Saying hello…"),
                String(localized: "Waiting for a nod…"),
                String(localized: "Confirming your server is home…"),
                String(localized: "Making sure it’s really awake…"),
            ]
        }
    }

    /// The line to show `elapsed` seconds into an attempt.
    ///
    /// Deterministic on purpose: re-rendering (a `TimelineView` tick, a state
    /// change) advances the phrase rather than shuffling it, so the copy can
    /// never flicker back and forth.
    static func line(for stage: ConnectionProgress.Stage, elapsed: TimeInterval) -> String {
        let lines = lines(for: stage)
        let step = Int(max(0, elapsed) / lineDuration)
        return lines[step % lines.count]
    }

    /// The second line — only once the wait has gone on long enough to deserve
    /// an explanation. `nil` while things are still ordinary.
    static func hint(elapsed: TimeInterval) -> String? {
        if elapsed >= stuckAfter {
            return String(localized: "Still trying. Make sure the computer is awake and online — a sleeping laptop is the usual reason this takes this long.")
        }
        if elapsed >= patienceAfter {
            return String(localized: "Some networks take a while to find a path between two devices. This part is normal.")
        }
        return nil
    }

    /// "7s", "1m 04s" — shown in a monospaced font, so it never reflows the row
    /// while it counts up.
    static func elapsedText(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        if total < 60 { return "\(total)s" }
        return String(format: "%dm %02ds", total / 60, total % 60)
    }
}
