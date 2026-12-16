import Foundation
import Testing
@testable import Raemote_Connector

struct NotificationHistoryTests {
    private func makeStore() throws -> (RaemoteNotificationHistoryStore, UserDefaults, String) {
        let suite = "raemote-history-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (RaemoteNotificationHistoryStore(defaults: defaults), defaults, suite)
    }

    private func entry(
        id: String,
        at time: TimeInterval,
        nodeId: String = "node-a",
        target: RaemoteNotificationTarget? = nil
    ) -> RaemoteNotificationHistoryEntry {
        RaemoteNotificationHistoryEntry(
            id: id,
            title: "Title \(id)",
            body: "Body \(id)",
            nodeId: nodeId,
            target: target ?? .server(nodeId: nodeId),
            receivedAt: Date(timeIntervalSince1970: time),
            isGeneric: false
        )
    }

    @Test func historyAppendsNewestFirstDeduplicatesAndStaysBounded() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(store.append(entry(id: "a", at: 100)))
        #expect(store.append(entry(id: "b", at: 200)))
        #expect(store.entries().map(\.id) == ["b", "a"])

        #expect(!store.append(entry(id: "a", at: 300)))
        #expect(store.entries().map(\.id) == ["b", "a"])

        for index in 0..<(RaemoteNotificationHistoryStore.maximumEntries + 20) {
            store.append(entry(id: "extra-\(index)", at: TimeInterval(400 + index)))
        }
        let entries = store.entries()
        #expect(entries.count == RaemoteNotificationHistoryStore.maximumEntries)
        #expect(entries.first?.id == "extra-\(RaemoteNotificationHistoryStore.maximumEntries + 19)")
        #expect(!entries.contains { $0.id == "a" })
    }

    @Test func historyRecordsProcessedPushAndSkipsBlockedOrDuplicateResults() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let target = RaemoteNotificationTarget.app(nodeId: "node-a", appName: "jellyfin", path: "/")
        let processed = RaemotePushProcessedNotification(
            title: "Hello",
            body: "world",
            target: target,
            nodeId: "node-a",
            isGeneric: false,
            messageId: "message-1",
            isDuplicate: false
        )
        #expect(store.record(processed: processed, now: Date(timeIntervalSince1970: 10)))
        #expect(store.entries().count == 1)
        #expect(store.entries().first?.target == target)

        // Same message id again (for example a foreground preview followed by
        // a tap) collapses to the existing row.
        #expect(!store.record(processed: processed, now: Date(timeIntervalSince1970: 11)))
        #expect(store.entries().count == 1)

        let duplicate = RaemotePushProcessedNotification(
            title: RaemotePushProcessedNotification.genericTitle,
            body: RaemotePushProcessedNotification.genericBody,
            target: .server(nodeId: "node-a"),
            nodeId: "node-a",
            isGeneric: true,
            messageId: "message-2",
            isDuplicate: true
        )
        #expect(!store.record(processed: duplicate))
        #expect(store.entries().count == 1)

        let blocked = RaemotePushProcessedNotification(
            title: RaemotePushProcessedNotification.genericTitle,
            body: RaemotePushProcessedNotification.genericBody,
            target: nil,
            nodeId: "removed-node",
            isGeneric: true,
            messageId: nil,
            isDuplicate: false
        )
        #expect(!store.record(processed: blocked))
        #expect(store.entries().count == 1)
    }

    @Test func historyIsolatesServersAndRemovalIsPerServer() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        store.append(entry(id: "a1", at: 1, nodeId: "node-a"))
        store.append(entry(id: "b1", at: 2, nodeId: "node-b"))
        store.append(entry(id: "a2", at: 3, nodeId: "node-a"))

        store.removeAll(nodeId: "NODE-A")
        #expect(store.entries().map(\.id) == ["b1"])

        store.remove(id: "b1")
        #expect(store.entries().isEmpty)
    }

    @Test func notificationTargetRoundTripsThroughCodable() throws {
        let targets: [RaemoteNotificationTarget] = [
            .server(nodeId: "node"),
            .app(nodeId: "node", appName: "jellyfin", path: "/home?x=1"),
            .ssh(nodeId: "node", username: "leo"),
            .ssh(nodeId: "node", username: nil),
        ]
        for target in targets {
            let data = try JSONEncoder().encode(target)
            let decoded = try JSONDecoder().decode(RaemoteNotificationTarget.self, from: data)
            #expect(decoded == target)
        }
    }
}
