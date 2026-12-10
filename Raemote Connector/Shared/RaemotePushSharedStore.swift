import Foundation

/// Small state shared by the app and the Notification Service Extension.
///
/// The NSE only needs to know whether a notification's `node` is still paired
/// and push-enabled, plus a short replay cache. Everything here is deliberately
/// non-secret; keys live in the shared Keychain.
nonisolated final class RaemotePushSharedStore: @unchecked Sendable {
    static let shared = RaemotePushSharedStore()

    private enum Keys {
        static let pairedNodes = "raemote.push.pairedNodes"
        static let enabledNodes = "raemote.push.enabledNodes"
        static let seenMessages = "raemote.push.seenMessages"
    }

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? Self.sharedDefaults()
    }

    private nonisolated static func sharedDefaults() -> UserDefaults {
        if let group = Bundle.main.object(forInfoDictionaryKey: "RaemoteAppGroup") as? String,
           !group.isEmpty,
           !group.contains("$("),
           let defaults = UserDefaults(suiteName: group)
        {
            return defaults
        }
        return .standard
    }

    func pairedNodes() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(defaults.stringArray(forKey: Keys.pairedNodes) ?? [])
    }

    func setPairedNodes(_ nodes: [String]) {
        let normalized = Set(nodes.map { $0.lowercased() })
        lock.lock()
        defer { lock.unlock() }
        defaults.set(Array(normalized).sorted(), forKey: Keys.pairedNodes)
        // A removed server must not keep decrypting notifications. The app
        // also best-effort calls DELETE /_hub/push, but this local fence is the
        // one that works even when that server is offline.
        let enabled = Set(defaults.stringArray(forKey: Keys.enabledNodes) ?? [])
        defaults.set(Array(enabled.intersection(normalized)).sorted(), forKey: Keys.enabledNodes)
    }

    func isPaired(nodeId: String) -> Bool {
        pairedNodes().contains(nodeId.lowercased())
    }

    func enabledNodes() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(defaults.stringArray(forKey: Keys.enabledNodes) ?? [])
    }

    func isPushEnabled(nodeId: String) -> Bool {
        enabledNodes().contains(nodeId.lowercased())
    }

    func setPushEnabled(_ enabled: Bool, nodeId: String) {
        let nodeId = nodeId.lowercased()
        lock.lock()
        defer { lock.unlock() }
        var nodes = Set(defaults.stringArray(forKey: Keys.enabledNodes) ?? [])
        if enabled {
            nodes.insert(nodeId)
            var paired = Set(defaults.stringArray(forKey: Keys.pairedNodes) ?? [])
            paired.insert(nodeId)
            defaults.set(Array(paired).sorted(), forKey: Keys.pairedNodes)
        } else {
            nodes.remove(nodeId)
        }
        defaults.set(Array(nodes).sorted(), forKey: Keys.enabledNodes)
    }

    /// Record a message id and report whether it had already been seen. The
    /// cache is bounded to one day and 512 ids; a replayed old notification is
    /// a nuisance, not a confidentiality break.
    @discardableResult
    func recordSeenMessage(_ id: String, now: Date = .now) -> Bool {
        guard !id.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        var seen = defaults.dictionary(forKey: Keys.seenMessages) as? [String: Double] ?? [:]
        let cutoff = now.addingTimeInterval(-24 * 60 * 60).timeIntervalSince1970
        seen = seen.filter { $0.value >= cutoff }
        let alreadySeen = seen[id] != nil
        seen[id] = now.timeIntervalSince1970
        if seen.count > 512 {
            let newest = seen.sorted { $0.value > $1.value }.prefix(512)
            seen = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        defaults.set(seen, forKey: Keys.seenMessages)
        return alreadySeen
    }

    func clearSeenMessages() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: Keys.seenMessages)
    }

    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: Keys.pairedNodes)
        defaults.removeObject(forKey: Keys.enabledNodes)
        defaults.removeObject(forKey: Keys.seenMessages)
    }
}
