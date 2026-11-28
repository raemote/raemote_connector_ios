import Testing
import Foundation
@testable import Raemote_Connector

@MainActor
struct RecentAppStoreTests {
    private func freshStore() -> (RecentAppStore, UserDefaults, String) {
        let suite = "RecentAppStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (RecentAppStore(defaults: defaults), defaults, suite)
    }

    private func key(_ node: String, _ app: String) -> AppKey {
        AppKey(nodeId: node, app: app)
    }

    @Test func recordsMostRecentFirst() {
        let (store, _, _) = freshStore()
        store.record(key("server-a", "one"), at: Date(timeIntervalSince1970: 100))
        store.record(key("server-a", "two"), at: Date(timeIntervalSince1970: 200))

        #expect(store.entries.map(\.app) == ["two", "one"])
    }

    @Test func reRecordingMovesAnAppToTheFrontWithoutDuplicating() {
        let (store, _, _) = freshStore()
        store.record(key("server-a", "one"), at: Date(timeIntervalSince1970: 100))
        store.record(key("server-a", "two"), at: Date(timeIntervalSince1970: 200))
        store.record(key("server-a", "one"), at: Date(timeIntervalSince1970: 300))

        #expect(store.entries.map(\.app) == ["one", "two"])
        #expect(store.entries.count == 2)
    }

    /// A recent is history, not live state: nothing about opening an app twice
    /// creates a second row, and nothing about the app being gone removes it.
    @Test func reopeningMovesTheEntryToTheFrontWithoutDuplicating() {
        let (store, _, _) = freshStore()
        let jellyfin = key("server-a", "jellyfin")
        let grafana = key("server-a", "grafana")

        store.record(jellyfin, at: Date(timeIntervalSince1970: 100))
        store.record(grafana, at: Date(timeIntervalSince1970: 200))
        store.record(jellyfin, at: Date(timeIntervalSince1970: 300))

        #expect(store.entries.map(\.app) == ["jellyfin", "grafana"])
        #expect(store.entries.count == 2)
    }

    @Test func sameAppNameOnTwoServersStaysIsolated() {
        let (store, _, _) = freshStore()
        store.record(key("server-a", "jellyfin"), at: Date(timeIntervalSince1970: 100))
        store.record(key("server-b", "jellyfin"), at: Date(timeIntervalSince1970: 200))

        #expect(store.entries.count == 2)
        #expect(store.entries.map(\.nodeId) == ["server-b", "server-a"])

        store.remove(key("server-a", "jellyfin"))
        #expect(store.entries.map(\.nodeId) == ["server-b"])
    }

    /// The history is deliberately unbounded: the list scrolls, so a long
    /// history costs a longer scroll and nothing else — there is no live state
    /// that could be capped or evicted.
    @Test func keepsEveryEntryNoMatterHowLongTheHistory() {
        let (store, _, _) = freshStore()
        let count = 100
        for i in 0..<count {
            store.record(
                key("server-a", "app-\(i)"),
                at: Date(timeIntervalSince1970: TimeInterval(i))
            )
        }
        #expect(store.entries.count == count)
        #expect(store.entries.first?.app == "app-\(count - 1)")
        #expect(store.entries.last?.app == "app-0")
    }

    @Test func removeAllDropsOnlyThatServer() {
        let (store, _, _) = freshStore()
        store.record(key("server-a", "one"))
        store.record(key("server-a", "two"))
        store.record(key("server-b", "one"))

        store.removeAll(nodeId: "server-a")

        #expect(store.entries.map(\.nodeId) == ["server-b"])
    }

    @Test func historySurvivesARelaunch() {
        let (store, defaults, _) = freshStore()
        store.record(key("server-a", "one"), at: Date(timeIntervalSince1970: 100))
        store.record(key("server-a", "two"), at: Date(timeIntervalSince1970: 200))

        // A fresh store over the same defaults, as after a relaunch.
        let reloaded = RecentAppStore(defaults: defaults)
        #expect(reloaded.entries.map(\.app) == ["two", "one"])
    }
}
