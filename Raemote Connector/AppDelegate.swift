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
        [.banner, .list]
    }

    /// The default notification tap: open the server detail this notice is for.
    /// The router remembers the node id through a cold launch.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let userInfo = response.notification.request.content.userInfo
        if let target = RaemoteNotificationRouter.target(in: userInfo) {
            RaemoteNotificationRouter.shared.open(target)
            return
        }
        // Compatibility with the local server-update alert, which predates the
        // remote push target format.
        if let nodeId = userInfo[ServerUpdateNotifier.nodeIdKey] as? String {
            ServerUpdateRouter.shared.openServer(nodeId)
        }
    }
}
