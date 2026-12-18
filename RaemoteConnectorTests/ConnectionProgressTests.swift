import Foundation
import Testing
@testable import Raemote_Connector

/// The narration that turns "Connecting…" into something that visibly moves
/// while two devices find each other. All of it is a pure function of
/// `(stage, elapsed)`, which is the point: the views only tick a clock, so the
/// wording can be tested here instead of being trapped in a `View`.
struct ConnectionCopyTests {
    @Test func linesAdvanceWithElapsedTime() {
        // One phrase per interval, so the screen is never a still frame.
        let first = ConnectionCopy.line(for: .knocking, elapsed: 0)
        let second = ConnectionCopy.line(
            for: .knocking,
            elapsed: ConnectionCopy.lineDuration + 0.1
        )
        #expect(first != second)
    }

    @Test func lineIsDeterministicSoARedrawCannotShuffleIt() {
        // The same elapsed time must always render the same phrase: the row is
        // re-evaluated on every tick and every unrelated state change.
        for elapsed in [0.0, 3.0, 11.5, 42.0] {
            let a = ConnectionCopy.line(for: .knocking, elapsed: elapsed)
            let b = ConnectionCopy.line(for: .knocking, elapsed: elapsed)
            #expect(a == b)
        }
    }

    @Test func linesWrapAroundInsteadOfRunningOut() {
        let lines = ConnectionCopy.lines(for: .knocking)
        let wrapped = ConnectionCopy.line(
            for: .knocking,
            elapsed: ConnectionCopy.lineDuration * Double(lines.count)
        )
        #expect(wrapped == lines[0])
    }

    @Test func everyStageHasSeveralLines() {
        // A stage with one line would go back to being a still frame.
        for stage in [ConnectionProgress.Stage.waking, .knocking, .greeted] {
            #expect(ConnectionCopy.lines(for: stage).count >= 4)
            #expect(ConnectionCopy.lines(for: stage).allSatisfy { !$0.isEmpty })
        }
    }

    @Test func negativeElapsedIsClampedInsteadOfCrashingOrShowingMinus() {
        #expect(ConnectionProgress(stage: .knocking, startedAt: .now).elapsed(now: .distantPast) == 0)
        #expect(ConnectionCopy.elapsedText(-5) == "0s")
        #expect(ConnectionCopy.line(for: .waking, elapsed: -5) == ConnectionCopy.lines(for: .waking)[0])
    }

    @Test func noHintWhileTheWaitIsStillOrdinary() {
        // The first seconds are normal; explaining them would only worry people.
        #expect(ConnectionCopy.hint(elapsed: 0) == nil)
        #expect(ConnectionCopy.hint(elapsed: ConnectionCopy.patienceAfter - 1) == nil)
    }

    @Test func hintAppearsOnceTheWaitDragsOn() {
        let patient = ConnectionCopy.hint(elapsed: ConnectionCopy.patienceAfter)
        #expect(patient != nil)

        let stuck = ConnectionCopy.hint(elapsed: ConnectionCopy.stuckAfter)
        #expect(stuck != nil)
        // Late in the wait, name the usual cause rather than staying vague.
        let expectedStuck = String(
            localized: "Still trying. Make sure the computer is awake and online — a sleeping laptop is the usual reason this takes this long.",
            bundle: .main
        )
        #expect(stuck == expectedStuck)
        // And the two hints say different things, so the screen keeps developing.
        #expect(patient != stuck)
    }

    @Test func elapsedTextReadsLikeATimer() {
        #expect(ConnectionCopy.elapsedText(0) == "0s")
        #expect(ConnectionCopy.elapsedText(7.9) == "7s")
        #expect(ConnectionCopy.elapsedText(59) == "59s")
        #expect(ConnectionCopy.elapsedText(64) == "1m 04s")
        #expect(ConnectionCopy.elapsedText(125) == "2m 05s")
    }
}

/// The monitor owns the live stage, and must never show one for a connection
/// that is not actually in flight — a state/progress drift would narrate a
/// wait that is not happening.
@MainActor
struct ConnectionProgressMonitorTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test func progressExistsOnlyWhileConnecting() {
        let monitor = IrohConnectionMonitor()
        #expect(monitor.progress(for: "server") == nil)

        monitor.setState(.connecting, for: "server", now: start)
        #expect(monitor.progress(for: "server")?.stage == .waking)
        #expect(monitor.progress(for: "server")?.startedAt == start)

        monitor.setState(.connected, for: "server", now: start.addingTimeInterval(2))
        #expect(monitor.progress(for: "server") == nil)
    }

    @Test func stageMovesForwardWhileConnecting() {
        let monitor = IrohConnectionMonitor()
        monitor.setState(.connecting, for: "server", now: start)
        monitor.setStage(.knocking, for: "server", now: start.addingTimeInterval(0.4))
        #expect(monitor.progress(for: "server")?.stage == .knocking)
        monitor.setStage(.greeted, for: "server", now: start.addingTimeInterval(1.2))
        #expect(monitor.progress(for: "server")?.stage == .greeted)
        // The clock is about the attempt, not the stage: advancing it must not
        // restart the elapsed count.
        #expect(monitor.progress(for: "server")?.startedAt == start)
    }

    @Test func lateStageReportCannotResurrectAFinishedAttempt() {
        let monitor = IrohConnectionMonitor()
        monitor.setState(.connecting, for: "server", now: start)
        monitor.setState(.connected, for: "server", now: start.addingTimeInterval(2))

        monitor.setStage(.greeted, for: "server", now: start.addingTimeInterval(2.1))

        #expect(monitor.progress(for: "server") == nil)
    }

    @Test func quickRetryContinuesTheSameWait() {
        // A failed dial that is immediately retried is one wait, not two: the
        // elapsed clock must not snap back to zero in front of the user.
        let monitor = IrohConnectionMonitor()
        monitor.setState(.connecting, for: "server", now: start)
        monitor.setStage(.knocking, for: "server", now: start.addingTimeInterval(1))
        monitor.setState(.disconnected("timed out"), for: "server", now: start.addingTimeInterval(3))
        monitor.setState(.connecting, for: "server", now: start.addingTimeInterval(4))

        #expect(monitor.progress(for: "server")?.startedAt == start)
    }

    @Test func retryAfterAWhileStartsAFreshAttempt() {
        let monitor = IrohConnectionMonitor()
        monitor.setState(.connecting, for: "server", now: start)
        monitor.setState(.disconnected("offline"), for: "server", now: start.addingTimeInterval(2))

        let later = start.addingTimeInterval(IrohConnectionMonitor.retryWindow + 5)
        monitor.setState(.connecting, for: "server", now: later)

        #expect(monitor.progress(for: "server")?.startedAt == later)
        // A new attempt begins at the first stage, not wherever the old one got.
        #expect(monitor.progress(for: "server")?.stage == .waking)
    }

    @Test func progressIsIsolatedPerServer() {
        // The NodeId-isolation rule: server A's narration must never appear on
        // server B's screen.
        let monitor = IrohConnectionMonitor()
        monitor.setState(.connecting, for: "server-a", now: start)
        #expect(monitor.progress(for: "server-b") == nil)

        monitor.setState(.connecting, for: "server-b", now: start.addingTimeInterval(10))
        #expect(monitor.progress(for: "server-a")?.startedAt == start)
        #expect(monitor.progress(for: "server-b")?.startedAt == start.addingTimeInterval(10))
    }

    @Test func resetForgetsProgressToo() {
        let monitor = IrohConnectionMonitor()
        monitor.setState(.connecting, for: "server", now: start)
        monitor.reset()
        #expect(monitor.progress(for: "server") == nil)
        // A fresh connect after a reset starts its own clock.
        monitor.setState(.connecting, for: "server", now: start.addingTimeInterval(60))
        #expect(monitor.progress(for: "server")?.startedAt == start.addingTimeInterval(60))
    }
}

/// The alert copy for an app tapped on a server that is not connected.
@MainActor
struct AppOpenFailureMessageTests {
    @Test func passesTheServersOwnReasonThrough() {
        let message = ContentView.failureMessage(
            for: .disconnected("timed out after 5s"),
            serverName: "Studio Mac"
        )
        #expect(message.contains("Studio Mac"))
        #expect(message.contains("timed out after 5s"))
        #expect(message.contains("awake"))
    }

    @Test func staysUsefulWithoutAReason() {
        let message = ContentView.failureMessage(for: .unknown, serverName: "Studio Mac")
        #expect(message.contains("Studio Mac"))
        #expect(!message.contains("\n\n\n"))
    }
}
