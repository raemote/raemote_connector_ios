import UIKit
import UserNotifications

/// Owns the notification-center delegate. The app uses local notifications for
/// server updates, so no remote-notification registration or entitlements are
/// involved.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// Show the update as a normal, dismissible system banner even while the
    /// app is open. This replaces the old pinned banner at the top of the list.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    /// The default notification tap: open the server detail this notice is for.
    /// The router remembers the node id through a cold launch.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let nodeId = response.notification.request.content.userInfo[ServerUpdateNotifier.nodeIdKey] as? String
        else { return }
        ServerUpdateRouter.shared.openServer(nodeId)
    }
}
