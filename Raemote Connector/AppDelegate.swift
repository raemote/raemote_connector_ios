import UIKit
import UserNotifications

/// Owns the notification-center delegate and the APNs registration callbacks.
/// Local notifications still power server-update nudges; remote notifications
/// carry ciphertext from the Raemote push relay.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Task { await PushRegistrationManager.shared.bootstrap() }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushRegistrationManager.shared.didRegister(deviceToken: deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        PushRegistrationManager.shared.didFailToRegister(error)
    }

    /// Show the update as a normal, dismissible system banner even while the
    /// app is open. This replaces the old pinned banner at the top of the list.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // NSE output already carries the marker; a raw foreground delivery
        // still carries the envelope, which we decrypt only to record history
        // (markSeen: false leaves the tap path's real resolution untouched).
        Self.recordHistoryIfNeeded(userInfo: notification.request.content.userInfo)
        return [.banner, .list]
    }

    /// The default notification tap: open the server detail this notice is for.
    /// The router remembers the node id through a cold launch.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let content = response.notification.request.content
        let userInfo = content.userInfo
        if let target = RaemoteNotificationTarget(userInfo: userInfo) {
            Self.recordHistoryIfNeeded(
                userInfo: userInfo,
                fallbackTitle: content.title,
                fallbackBody: content.body
            )
            RaemoteNotificationRouter.shared.open(target)
            return
        }
        let processed = RaemotePushNotificationProcessor.process(
            userInfo: userInfo,
            keys: RaemotePushKeyStore.shared,
            shared: RaemotePushSharedStore.shared
        )
        NotificationHistoryStore.shared.record(processed: processed)
        if let target = processed.target {
            RaemoteNotificationRouter.shared.open(target)
            return
        }
        // Compatibility with the local server-update alert, which predates the
        // remote push target format.
        if let nodeId = userInfo[ServerUpdateNotifier.nodeIdKey] as? String {
            ServerUpdateRouter.shared.openServer(nodeId)
        }
    }

    /// Append one history row unless the NSE already did. For a raw envelope
    /// this decrypts purely for the row (`markSeen: false`); a payload the NSE
    /// already resolved but did not mark (an older extension) is recorded from
    /// what the system displayed.
    private static func recordHistoryIfNeeded(
        userInfo: [AnyHashable: Any],
        fallbackTitle: String? = nil,
        fallbackBody: String? = nil
    ) {
        if userInfo[RaemoteNotificationHistoryPayload.recordedKey] as? Bool == true { return }
        if let target = RaemoteNotificationTarget(userInfo: userInfo) {
            let entry = RaemoteNotificationHistoryEntry(
                id: UUID().uuidString.lowercased(),
                title: fallbackTitle ?? RaemotePushProcessedNotification.genericTitle,
                body: fallbackBody ?? RaemotePushProcessedNotification.genericBody,
                nodeId: target.nodeId,
                target: target,
                receivedAt: .now,
                isGeneric: false
            )
            NotificationHistoryStore.shared.record(entry: entry)
            return
        }
        let processed = RaemotePushNotificationProcessor.process(
            userInfo: userInfo,
            keys: RaemotePushKeyStore.shared,
            shared: RaemotePushSharedStore.shared,
            markSeen: false
        )
        NotificationHistoryStore.shared.record(processed: processed)
    }
}
