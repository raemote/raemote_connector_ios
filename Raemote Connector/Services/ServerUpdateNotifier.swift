import Foundation
import UserNotifications

/// The user-visible shape of one server-update notification. Kept pure so the
/// wording and identifiers can be tested without touching the notification
/// center.
nonisolated struct ServerUpdateNotice: Equatable {
    let nodeId: String
    let latestVersion: String
    let identifier: String
    let title: String
    let body: String
}

/// Delivers at most one local notification per server and release. The app
/// cannot update a server itself, so the notification is only a quiet prompt;
/// tapping it opens that server's detail screen, where the existing update row
/// and instructions live.
@MainActor
final class ServerUpdateNotifier {
    static let shared = ServerUpdateNotifier()

    /// Read by the notification delegate when the user taps a banner.
    nonisolated static let nodeIdKey = "nodeId"
    nonisolated static let threadIdentifier = "raemote.serverUpdates"

    private enum Keys {
        /// `<node id>` → latest release we already notified for.
        static let notified = "raemote.update.notified"
    }

    private let center: UNUserNotificationCenter
    private let defaults: UserDefaults
    private var notified: [String: String]
    private var delivering: Set<String> = []

    init(
        center: UNUserNotificationCenter = .current(),
        defaults: UserDefaults = .standard
    ) {
        self.center = center
        self.defaults = defaults
        notified = defaults.dictionary(forKey: Keys.notified) as? [String: String] ?? [:]
    }

    /// The notice for one server, or `nil` when it is current (or its version
    /// is still unknown). The identifier includes the release so a later
    /// release produces a new notification instead of silently replacing the
    /// old one.
    nonisolated static func notice(for server: Server, latestVersion: String?) -> ServerUpdateNotice? {
        guard let latestVersion,
              ServerUpdateChecker.isNewer(latestVersion, than: server.serverVersion ?? "")
        else { return nil }
        let current = server.serverVersion ?? "unknown"
        return ServerUpdateNotice(
            nodeId: server.nodeId,
            latestVersion: latestVersion,
            identifier: "raemote.server-update.\(server.nodeId).\(latestVersion)",
            title: String(format: String(localized: "%@ update available"), server.displayName),
            body: String(format: String(localized: "Raemote %@ → %@. Tap to open this server."), current, latestVersion)
        )
    }

    /// Compare the current server list with the last notified release and post
    /// only what is new. Safe to call after every catalog/version refresh:
    /// markers make it idempotent, and removing a server or updating it clears
    /// its stale notification.
    func refresh(servers: [Server], latestVersion: String?) async {
        let notices = servers.compactMap { Self.notice(for: $0, latestVersion: latestVersion) }
        let keeping = Set(notices.map(\.nodeId))
        let staleNodeIds = Set(notified.keys).union(servers.map(\.nodeId)).subtracting(keeping)
        await pruneNotifications(nodeIds: staleNodeIds)

        guard !notices.isEmpty, await ensureAuthorization() else { return }

        for notice in notices where notified[notice.nodeId] != notice.latestVersion {
            guard !delivering.contains(notice.identifier) else { continue }
            delivering.insert(notice.identifier)
            defer { delivering.remove(notice.identifier) }

            // A server that was prompted for an older release may still have
            // that banner pending or delivered; remove it before posting the
            // new one so the notification center never shows two versions.
            await removeStaleNotifications(for: notice.nodeId, keeping: notice.identifier)

            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.userInfo = [Self.nodeIdKey: notice.nodeId]
            content.threadIdentifier = Self.threadIdentifier

            do {
                try await center.add(
                    UNNotificationRequest(
                        identifier: notice.identifier,
                        content: content,
                        trigger: nil
                    )
                )
                notified[notice.nodeId] = notice.latestVersion
                save()
            } catch {
                // Keep the marker unset: the next refresh may succeed.
            }
        }
    }

    /// Ask only when there is an actual update to show. Once the user answers,
    /// iOS remembers it and the app never prompts again; Notifications in
    /// Settings remain the place to turn them off.
    private func ensureAuthorization() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    /// A server no longer needs its notification after it updates, is deleted,
    /// or stops reporting a version. Remove every pending and delivered banner
    /// for those node ids (not just the latest recorded version), so an older
    /// release's notification cannot outlive the upgrade.
    private func pruneNotifications(nodeIds: Set<String>) async {
        guard !nodeIds.isEmpty else { return }
        for nodeId in nodeIds {
            await removeStaleNotifications(for: nodeId, keeping: nil)
            notified[nodeId] = nil
        }
        save()
    }

    private func removeStaleNotifications(for nodeId: String, keeping identifier: String?) async {
        let prefix = "raemote.server-update.\(nodeId)."
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        let stale = (pending.map(\.identifier) + delivered.map(\.request.identifier))
            .filter { $0.hasPrefix(prefix) && $0 != identifier }
        guard !stale.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        center.removeDeliveredNotifications(withIdentifiers: stale)
    }

    private func save() {
        defaults.set(notified, forKey: Keys.notified)
    }
}

/// A tiny hand-off from the UIKit notification delegate to the SwiftUI stack.
/// The pending id outlives a cold launch: if the response arrives before the
/// server list is loaded, `ContentView` consumes it after bootstrap.
@MainActor
final class ServerUpdateRouter {
    static let shared = ServerUpdateRouter()

    private(set) var pendingNodeId: String?

    func openServer(_ nodeId: String) {
        pendingNodeId = nodeId
        NotificationCenter.default.post(name: .serverUpdateNotificationTapped, object: nil)
    }

    func takePendingNodeId() -> String? {
        defer { pendingNodeId = nil }
        return pendingNodeId
    }
}

extension Notification.Name {
    /// Posted after a server-update notification is tapped; the node id is in
    /// `ServerUpdateRouter.shared.pendingNodeId`.
    static let serverUpdateNotificationTapped = Notification.Name(
        "raemote.serverUpdateNotificationTapped"
    )
}
