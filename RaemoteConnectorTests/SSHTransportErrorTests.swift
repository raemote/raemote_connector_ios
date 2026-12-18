import Foundation
import NIOCore
import Testing
@testable import Raemote_Connector

/// The status gate that decides which message reaches the SSH failure screen.
struct SSHTransportErrorTests {
    private func collect() -> (SSHStatusReporter, () -> [String]) {
        let lock = NSLock()
        var events: [String] = []
        let reporter = SSHStatusReporter { status in
            let text: String
            switch status {
            case .connected: text = "connected"
            case .failed(let reason): text = "failed:\(reason)"
            case .closed(let reason): text = "closed:\(reason)"
            }
            lock.lock()
            events.append(text)
            lock.unlock()
        }
        return (reporter, {
            lock.lock(); defer { lock.unlock() }
            return events
        })
    }

    /// A rejected key used to be overwritten twice: first by NIOSSH's sentinel
    /// `authenticationFailed`, then by the pending channel promise failing with
    /// `ChannelError.eof` ("End of file"). The specific reason must win.
    @Test func firstFailureSurvivesTeardownErrors() {
        let (reporter, events) = collect()
        reporter.failed("sshd rejected this device's SSH key for username 'alice'.")
        reporter.failed("sshd rejected the login. Check the username and credentials.")
        reporter.failed("sshd closed the SSH connection before a shell started (End of file).")
        reporter.ended(userInitiated: false)

        #expect(events() == ["failed:sshd rejected this device's SSH key for username 'alice'."])
    }

    @Test func cleanConnectedSessionEndsAsClosed() {
        let (reporter, events) = collect()
        reporter.markConnected()
        reporter.ended(userInitiated: false)
        reporter.failed("late error")
        reporter.ended(userInitiated: true)

        #expect(events() == ["connected", "closed:"])
    }

    @Test func endingBeforeLoginWithoutFailureStillExplainsItself() {
        let (reporter, events) = collect()
        reporter.ended(userInitiated: false)
        reporter.failed("late error")

        let recorded = events()
        let expected = String(
            localized: "The SSH connection closed before login completed. sshd sent no error detail; check the server's SSH log (for example `log show --last 2m --predicate 'process == \"sshd\"' on macOS).",
            bundle: .main
        )
        #expect(recorded.count == 1)
        #expect(recorded.first == "failed:\(expected)")
    }

    @Test func userCloseDuringLoginIsCleanAndIgnoresLaterErrors() {
        let (reporter, events) = collect()
        reporter.ended(userInitiated: true)
        reporter.failed("End of file")
        reporter.markConnected()

        #expect(events() == ["closed:"])
    }

    @Test func eofAloneIsExplainedInsteadOfJustEndOfFile() {
        let message = sshErrorDescription(ChannelError.eof)
        #expect(message != "End of file")
        #expect(message == String(
            localized: "sshd closed the SSH connection before a shell started (End of file). If this followed a login attempt, sshd likely refused authentication without sending a reason; check the server's SSH log for the refusal.",
            bundle: .main
        ))
    }

    @Test func sentinelAuthErrorHasAReadableFallback() {
        let message = sshErrorDescription(SSHClientError.authenticationFailed)
        #expect(message == String(
            localized: "sshd rejected the login. Check the username and credentials.",
            bundle: .main
        ))
    }
}
