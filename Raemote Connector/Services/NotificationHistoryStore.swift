import CoreFoundation
import Foundation
import Observation

/// The **Notifications** tab's observable view of the shared App Group history.
///
/// The Notification Service Extension appends rows in its own process and pings
/// the app with a Darwin notification; `start()` listens for that ping and
/// reloads, so a notification that arrives while the app is open shows up in
/// the list without a manual refresh. Writes from this process reload directly.
@MainActor
@Observable
final class NotificationHistoryStore {
    static let shared = NotificationHistoryStore()

    private(set) var entries: [RaemoteNotificationHistoryEntry]
    private let storage: RaemoteNotificationHistoryStore
    private var observing = false

    init(storage: RaemoteNotificationHistoryStore? = nil) {
        let resolved = storage ?? RaemoteNotificationHistoryStore.shared
        self.storage = resolved
        self.entries = resolved.entries()
    }

    func start() {
        guard !observing else { return }
        observing = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    NotificationHistoryStore.shared.reload()
                }
            },
            RaemoteNotificationHistoryNotifications.changedName as CFString,
            nil,
            .deliverImmediately
        )
    }

    func reload() {
        entries = storage.entries()
    }

    @discardableResult
    func record(processed: RaemotePushProcessedNotification, now: Date = .now) -> Bool {
        let added = storage.record(processed: processed, now: now)
        if added { reload() }
        return added
    }

    @discardableResult
    func record(entry: RaemoteNotificationHistoryEntry) -> Bool {
        let added = storage.append(entry)
        if added { reload() }
        return added
    }

    func remove(id: String) {
        storage.remove(id: id)
        reload()
    }

    func removeAll(nodeId: String) {
        storage.removeAll(nodeId: nodeId)
        reload()
    }

    func clear() {
        storage.clear()
        reload()
    }
}
