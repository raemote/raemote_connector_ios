import Foundation
import Observation

/// Remembers the web apps the user has opened — a plain history list, like a
/// browser's.
///
/// There is no live state behind an entry: an app exists only while its screen
/// is open, so a recent is just the fact that you used it. Restarting the app
/// (or the whole daemon) leaves every entry here; only opening an app moves it
/// to the front.
///
/// Entries are keyed by **server node id + app name** (the NodeId-isolation
/// rule): two servers running an identically-named app are two distinct
/// recents, never one.
///
/// The history is deliberately **unbounded**: the list scrolls, so a long
/// history costs a longer scroll and nothing else. Nothing else remembers the
/// app either — a screen owns its proxy and dies with it — so there is nothing
/// to evict. Manual removal is always available.
@MainActor
@Observable
final class RecentAppStore {
    static let shared = RecentAppStore()

    /// One recently used app.
    struct Entry: Identifiable, Hashable {
        let nodeId: String
        let app: String
        let lastUsed: Date

        var key: AppKey { AppKey(nodeId: nodeId, app: app) }
        var id: String { key.id }
    }

    /// Most recently used first.
    private(set) var entries: [Entry] = []

    private static let storageKey = "recentApps"

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    /// Note that the user just used `key`; it moves to the front.
    func record(_ key: AppKey, at date: Date = .now) {
        entries.removeAll { $0.key == key }
        entries.insert(Entry(nodeId: key.nodeId, app: key.app, lastUsed: date), at: 0)
        save()
    }

    /// Forget one app (it may still be running).
    func remove(_ key: AppKey) {
        guard entries.contains(where: { $0.key == key }) else { return }
        entries.removeAll { $0.key == key }
        save()
    }

    /// Forget every recent app of one server (used when that server is removed).
    func removeAll(nodeId: String) {
        let before = entries.count
        entries.removeAll { $0.nodeId == nodeId }
        if entries.count != before { save() }
    }

    // MARK: - Persistence

    private func load() {
        guard let stored = defaults.dictionary(forKey: Self.storageKey) as? [String: Double] else {
            return
        }
        entries = stored
            .compactMap { id, time in
                // The key is "nodeId/app". App names are slugs without a "/",
                // but split on the first one anyway so a strange value cannot
                // corrupt another entry.
                let parts = id.split(separator: "/", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                return Entry(
                    nodeId: String(parts[0]),
                    app: String(parts[1]),
                    lastUsed: Date(timeIntervalSince1970: time)
                )
            }
            .sorted { $0.lastUsed > $1.lastUsed }
    }

    private func save() {
        var stored: [String: Double] = [:]
        for entry in entries {
            stored[entry.id] = entry.lastUsed.timeIntervalSince1970
        }
        defaults.set(stored, forKey: Self.storageKey)
    }
}
