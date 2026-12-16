import CoreFoundation
import Foundation

/// One notification the user received, as it was shown on the lock screen.
///
/// This file is compiled into the app and the Notification Service Extension.
/// Private notifications store only the generic banner text (the processor has
/// already replaced the title/body), so history never reveals content the
/// system itself did not display.
nonisolated struct RaemoteNotificationHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    /// The envelope message id, so the NSE, the foreground path, and a tap path
    /// all collapse to one row. Synthetic UUIDs are used when a payload has no
    /// envelope id.
    let id: String
    let title: String
    let body: String
    let nodeId: String?
    let target: RaemoteNotificationTarget?
    let receivedAt: Date
    let isGeneric: Bool

    init(
        id: String,
        title: String,
        body: String,
        nodeId: String?,
        target: RaemoteNotificationTarget?,
        receivedAt: Date,
        isGeneric: Bool
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.nodeId = nodeId
        self.target = target
        self.receivedAt = receivedAt
        self.isGeneric = isGeneric
    }
}

extension RaemoteNotificationTarget: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, nodeId, appName, path, username
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        let nodeId = try container.decode(String.self, forKey: .nodeId)
        switch kind {
        case "server":
            self = .server(nodeId: nodeId)
        case "app":
            let appName = try container.decode(String.self, forKey: .appName)
            let path = try container.decodeIfPresent(String.self, forKey: .path) ?? "/"
            self = .app(nodeId: nodeId, appName: appName, path: path)
        case "ssh":
            let username = try container.decodeIfPresent(String.self, forKey: .username)
            self = .ssh(nodeId: nodeId, username: username)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "unknown notification target kind"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .server(let nodeId):
            try container.encode("server", forKey: .kind)
            try container.encode(nodeId, forKey: .nodeId)
        case .app(let nodeId, let appName, let path):
            try container.encode("app", forKey: .kind)
            try container.encode(nodeId, forKey: .nodeId)
            try container.encode(appName, forKey: .appName)
            try container.encode(path, forKey: .path)
        case .ssh(let nodeId, let username):
            try container.encode("ssh", forKey: .kind)
            try container.encode(nodeId, forKey: .nodeId)
            try container.encodeIfPresent(username, forKey: .username)
        }
    }
}

/// App Group storage for recent notifications (bounded), shared by the app and
/// its Notification Service Extension.
nonisolated final class RaemoteNotificationHistoryStore: @unchecked Sendable {
    static let shared = RaemoteNotificationHistoryStore()
    static let maximumEntries = 100

    private enum Keys {
        static let entries = "raemote.push.history"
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

    /// Newest first.
    func entries() -> [RaemoteNotificationHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    /// Append one entry unless its id is already present. The list stays
    /// bounded to `maximumEntries`; the oldest rows fall off the end.
    @discardableResult
    func append(_ entry: RaemoteNotificationHistoryEntry) -> Bool {
        guard !entry.id.isEmpty else { return false }
        lock.lock()
        var current = loadLocked()
        if current.contains(where: { $0.id == entry.id }) {
            lock.unlock()
            return false
        }
        current.insert(entry, at: 0)
        if current.count > Self.maximumEntries {
            current.removeLast(current.count - Self.maximumEntries)
        }
        saveLocked(current)
        lock.unlock()
        RaemoteNotificationHistoryNotifications.postChanged()
        return true
    }

    /// Record a processed push result. Duplicates (already-seen envelope ids)
    /// and payloads that were rejected for an unpaired/disabled server
    /// (`messageId == nil`) are skipped.
    @discardableResult
    func record(processed: RaemotePushProcessedNotification, now: Date = .now) -> Bool {
        guard let messageId = processed.messageId, !processed.isDuplicate else {
            return false
        }
        return append(
            RaemoteNotificationHistoryEntry(
                id: messageId,
                title: processed.title,
                body: processed.body,
                nodeId: processed.nodeId,
                target: processed.target,
                receivedAt: now,
                isGeneric: processed.isGeneric
            )
        )
    }

    func remove(id: String) {
        lock.lock()
        var current = loadLocked()
        let before = current.count
        current.removeAll { $0.id == id }
        guard current.count != before else {
            lock.unlock()
            return
        }
        saveLocked(current)
        lock.unlock()
        RaemoteNotificationHistoryNotifications.postChanged()
    }

    func removeAll(nodeId: String) {
        let target = nodeId.lowercased()
        lock.lock()
        var current = loadLocked()
        let before = current.count
        current.removeAll { ($0.nodeId ?? $0.target?.nodeId ?? "").lowercased() == target }
        guard current.count != before else {
            lock.unlock()
            return
        }
        saveLocked(current)
        lock.unlock()
        RaemoteNotificationHistoryNotifications.postChanged()
    }

    func clear() {
        lock.lock()
        defaults.removeObject(forKey: Keys.entries)
        lock.unlock()
        RaemoteNotificationHistoryNotifications.postChanged()
    }

    private func loadLocked() -> [RaemoteNotificationHistoryEntry] {
        guard let data = defaults.data(forKey: Keys.entries),
              let decoded = try? JSONDecoder().decode([RaemoteNotificationHistoryEntry].self, from: data)
        else { return [] }
        return decoded.sorted { $0.receivedAt > $1.receivedAt }
    }

    private func saveLocked(_ entries: [RaemoteNotificationHistoryEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Keys.entries)
    }
}

/// Marker the NSE writes into the delivered payload after it has handled
/// history, so the app's foreground/tap path never appends a second row.
nonisolated enum RaemoteNotificationHistoryPayload {
    static let recordedKey = "raemote.history_recorded"
}

/// Cross-process ping so an app in the foreground reloads the list as soon as
/// the Notification Service Extension appends a row.
nonisolated enum RaemoteNotificationHistoryNotifications {
    static let changedName = "raemote.push.history.changed"

    static func postChanged() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(changedName as CFString),
            nil,
            nil,
            true
        )
    }
}
