import Foundation

/// Hand-off from the notification delegate to SwiftUI. The pending target
/// survives a cold launch until `ContentView` has loaded its server list.
@MainActor
final class RaemoteNotificationRouter {
    static let shared = RaemoteNotificationRouter()

    private(set) var pendingTarget: RaemoteNotificationTarget?

    func open(_ target: RaemoteNotificationTarget) {
        pendingTarget = target
        NotificationCenter.default.post(name: .raemoteNotificationTapped, object: nil)
    }

    func takePendingTarget() -> RaemoteNotificationTarget? {
        defer { pendingTarget = nil }
        return pendingTarget
    }

    /// Resolve the tap target from an APNs payload. A payload processed by the
    /// NSE already carries `raemote.target`; a foreground or extension-failure
    /// delivery still carries the encrypted envelope, which the app can decrypt
    /// with the same shared keyring.
    nonisolated static func target(
        in userInfo: [AnyHashable: Any],
        keys: any RaemotePushKeyProviding = RaemotePushKeyStore.shared,
        shared: RaemotePushSharedStore = .shared
    ) -> RaemoteNotificationTarget? {
        if let target = RaemoteNotificationTarget(userInfo: userInfo) {
            return target
        }
        return RaemotePushNotificationProcessor.process(
            userInfo: userInfo,
            keys: keys,
            shared: shared
        ).target
    }
}

extension Notification.Name {
    /// Posted after a Raemote push notification is tapped; the target is in
    /// `RaemoteNotificationRouter.shared.pendingTarget`.
    static let raemoteNotificationTapped = Notification.Name("raemote.push.notificationTapped")
}
