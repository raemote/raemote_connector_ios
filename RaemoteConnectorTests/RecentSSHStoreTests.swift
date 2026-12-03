import Testing
import Foundation
@testable import Raemote_Connector

@MainActor
struct RecentSSHStoreTests {
    private func freshStore() -> (RecentSSHStore, UserDefaults) {
        let suite = "RecentSSHStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (RecentSSHStore(defaults: defaults), defaults)
    }

    @Test func recordsMostRecentFirst() {
        let (store, _) = freshStore()
        store.record(nodeId: "server-a", username: "alice")
        store.record(nodeId: "server-b", username: "bob")

        #expect(store.entries.map(\.username) == ["bob", "alice"])
    }

    /// Two servers with the same username must never share a Recent row: the
    /// destination is a pair, not a bare name.
    @Test func sameUsernameOnTwoServersStaysIsolated() {
        let (store, _) = freshStore()
        store.record(nodeId: "server-a", username: "alice")
        store.record(nodeId: "server-b", username: "alice")

        #expect(store.entries.count == 2)
        #expect(store.entries.map(\.nodeId) == ["server-b", "server-a"])
        #expect(store.username(for: "server-a") == "alice")

        store.removeAll(nodeId: "server-a")
        #expect(store.entries.map(\.nodeId) == ["server-b"])
    }

    @Test func reRecordingMovesTheDestinationToTheFrontWithoutDuplicating() {
        let (store, _) = freshStore()
        store.record(nodeId: "server-a", username: "alice")
        store.record(nodeId: "server-b", username: "bob")
        store.record(nodeId: "server-a", username: "alice")

        #expect(store.entries.count == 2)
        #expect(store.entries.first?.nodeId == "server-a")
    }

    @Test func historySurvivesARelaunch() {
        let (store, defaults) = freshStore()
        store.record(nodeId: "server-a", username: "alice")

        let reloaded = RecentSSHStore(defaults: defaults)
        #expect(reloaded.entries.first?.username == "alice")
    }

    /// The login sheet's username memory: newest first, one entry per name,
    /// and strictly scoped to the server that was logged in to.
    @Test func rememberedUsernamesAreOrderedAndScopedToTheirServer() {
        let (store, _) = freshStore()
        store.record(nodeId: "server-a", username: "alice")
        store.record(nodeId: "server-a", username: "root")
        store.record(nodeId: "server-b", username: "bob")
        store.record(nodeId: "server-a", username: "alice")

        #expect(store.usernames(for: "server-a") == ["alice", "root"])
        #expect(store.usernames(for: "server-b") == ["bob"])
        #expect(store.usernames(for: "server-c").isEmpty)
    }

    /// The session key — like every other server-scoped resource — carries the
    /// node id in its identity, so the store can never confuse two servers.
    @Test func sessionKeyCarriesTheNodeId() {
        let a = SSHSessionKey(nodeId: "server-a", sessionId: "shared")
        let b = SSHSessionKey(nodeId: "server-b", sessionId: "shared")
        let aAgain = SSHSessionKey(nodeId: "server-a", sessionId: "shared")

        #expect(a != b)
        #expect(a == aAgain)
        #expect(a.id == "server-a/shared")
    }
}
