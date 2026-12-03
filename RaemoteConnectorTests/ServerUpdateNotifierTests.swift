import Testing
@testable import Raemote_Connector

struct ServerUpdateNotifierTests {
    @Test func makesANoticeForAnOutdatedServer() throws {
        let server = Server(
            nodeId: "abcdef0123456789",
            reportedName: "Studio Mac",
            serverVersion: "0.4.1"
        )
        let notice = try #require(
            ServerUpdateNotifier.notice(for: server, latestVersion: "0.5.0")
        )

        #expect(notice.nodeId == server.nodeId)
        #expect(notice.latestVersion == "0.5.0")
        #expect(notice.identifier.contains(server.nodeId))
        #expect(notice.identifier.contains("0.5.0"))
        #expect(notice.title.contains("Studio Mac"))
        #expect(notice.body.contains("0.4.1"))
        #expect(notice.body.contains("0.5.0"))
    }

    @Test func currentOrUnknownServersDoNotNotify() {
        let current = Server(nodeId: "a", serverVersion: "0.5.0")
        let unknown = Server(nodeId: "b", serverVersion: nil)

        #expect(ServerUpdateNotifier.notice(for: current, latestVersion: "0.5.0") == nil)
        #expect(ServerUpdateNotifier.notice(for: unknown, latestVersion: "0.5.0") == nil)
        #expect(ServerUpdateNotifier.notice(for: current, latestVersion: nil) == nil)
    }

    @Test func newReleaseGetsANewIdentifier() throws {
        let server = Server(nodeId: "abc", serverVersion: "0.4.1")
        let old = try #require(ServerUpdateNotifier.notice(for: server, latestVersion: "0.5.0"))
        let new = try #require(ServerUpdateNotifier.notice(for: server, latestVersion: "0.6.0"))

        // A new release must not silently replace the old notification with
        // the same identifier; it also must not re-notify every app launch.
        #expect(old.identifier != new.identifier)
    }
}

@MainActor
struct ServerUpdateRouterTests {
    @Test func pendingServerIsConsumedOnce() {
        let router = ServerUpdateRouter()
        router.openServer("node-a")

        #expect(router.takePendingNodeId() == "node-a")
        #expect(router.takePendingNodeId() == nil)
    }
}
