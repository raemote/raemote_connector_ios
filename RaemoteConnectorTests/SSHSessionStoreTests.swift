import Foundation
import Testing
@testable import Raemote_Connector

/// The resume rule for hidden SSH shells, kept pure so it can be tested
/// without opening a real transport.
struct SSHSessionStoreTests {
    private func candidate(
        _ nodeId: String,
        session: String = "s",
        username: String = "alice",
        live: Bool = true
    ) -> SSHSessionStore.ResumeCandidate {
        SSHSessionStore.ResumeCandidate(
            key: SSHSessionKey(nodeId: nodeId, sessionId: session),
            username: username,
            isLive: live
        )
    }

    /// Two servers can keep live shells at once, and resuming one never picks
    /// the other (NodeId-isolation).
    @Test func twoServersStayLiveAndResolveIndependently() {
        let a = candidate("server-a")
        let b = candidate("server-b")
        let candidates = [a, b]
        let opened: [SSHSessionKey: Date] = [
            a.key: Date(timeIntervalSince1970: 100),
            b.key: Date(timeIntervalSince1970: 200),
        ]

        #expect(
            SSHSessionStore.selectSession(
                from: candidates, lastOpened: opened, nodeId: "server-a", username: nil
            ) == a.key
        )
        #expect(
            SSHSessionStore.selectSession(
                from: candidates, lastOpened: opened, nodeId: "server-b", username: nil
            ) == b.key
        )
    }

    @Test func picksTheMostRecentlyOpenedLiveSessionForAServer() {
        let older = candidate("server-a", session: "older")
        let newer = candidate("server-a", session: "newer")
        let opened: [SSHSessionKey: Date] = [
            older.key: Date(timeIntervalSince1970: 100),
            newer.key: Date(timeIntervalSince1970: 200),
        ]

        #expect(
            SSHSessionStore.selectSession(
                from: [older, newer], lastOpened: opened, nodeId: "server-a", username: nil
            ) == newer.key
        )
    }

    @Test func usernameScopesTheResumeChoice() {
        let alice = candidate("server-a", session: "alice", username: "alice")
        let bob = candidate("server-a", session: "bob", username: "bob")
        let opened: [SSHSessionKey: Date] = [
            alice.key: Date(timeIntervalSince1970: 100),
            bob.key: Date(timeIntervalSince1970: 200),
        ]

        #expect(
            SSHSessionStore.selectSession(
                from: [alice, bob], lastOpened: opened, nodeId: "server-a", username: "alice"
            ) == alice.key
        )
        #expect(
            SSHSessionStore.selectSession(
                from: [alice, bob], lastOpened: opened, nodeId: "server-a", username: "carol"
            ) == nil
        )
    }

    @Test func deadSessionsAreNeverResumed() {
        let dead = candidate("server-a", session: "dead", live: false)
        let live = candidate("server-a", session: "live")

        #expect(
            SSHSessionStore.selectSession(
                from: [dead], lastOpened: [:], nodeId: "server-a", username: nil
            ) == nil
        )
        #expect(
            SSHSessionStore.selectSession(
                from: [dead, live], lastOpened: [:], nodeId: "server-a", username: nil
            ) == live.key
        )
    }
}
