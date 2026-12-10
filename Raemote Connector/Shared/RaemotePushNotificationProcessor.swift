import Foundation

nonisolated struct RaemotePushProcessedNotification: Equatable, Sendable {
    let title: String
    let body: String
    let target: RaemoteNotificationTarget?
    let nodeId: String?
    let isGeneric: Bool

    static let genericTitle = "Raemote"
    static let genericBody = "New Raemote notification"
}

/// Pure decision logic shared by the NSE and the app's foreground/tap path.
/// It does not touch UIKit, the network, or the notification center.
nonisolated enum RaemotePushNotificationProcessor {
    static func process(
        userInfo: [AnyHashable: Any],
        keys: any RaemotePushKeyProviding,
        shared: RaemotePushSharedStore,
        now: Date = .now
    ) -> RaemotePushProcessedNotification {
        let envelope = RaemotePushEnvelope(userInfo: userInfo)
        let nodeId = envelope?.nodeId
            ?? (userInfo["raemote.node"] as? String)?.lowercased()

        // The NSE must not expose a target from a server the user has removed
        // or whose notifications they turned off, even if the relay still
        // delivered a notification that was already in APNs' queue.
        guard let nodeId,
              shared.isPaired(nodeId: nodeId),
              shared.isPushEnabled(nodeId: nodeId)
        else {
            return RaemotePushProcessedNotification(
                title: RaemotePushProcessedNotification.genericTitle,
                body: RaemotePushProcessedNotification.genericBody,
                target: nil,
                nodeId: nodeId,
                isGeneric: true
            )
        }

        let fallbackTarget = RaemoteNotificationTarget.server(nodeId: nodeId)
        guard envelope != nil else {
            return generic(nodeId: nodeId, target: fallbackTarget)
        }

        do {
            let (envelope, plaintext) = try RaemotePushCrypto.decrypt(
                userInfo: userInfo,
                keys: keys,
                now: now
            )
            guard !shared.recordSeenMessage(envelope.id, now: now) else {
                // Exact duplicates are suppressed to a generic banner. iOS has
                // no supported way for an NSE to silently drop an alert.
                return generic(nodeId: nodeId, target: fallbackTarget)
            }
            let target = plaintext.target.map {
                RaemoteNotificationTarget(pushTarget: $0, nodeId: nodeId)
            } ?? fallbackTarget
            if plaintext.isPrivate {
                return RaemotePushProcessedNotification(
                    title: RaemotePushProcessedNotification.genericTitle,
                    body: RaemotePushProcessedNotification.genericBody,
                    target: target,
                    nodeId: nodeId,
                    isGeneric: true
                )
            }
            let title = plaintext.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = plaintext.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return RaemotePushProcessedNotification(
                title: title.isEmpty ? RaemotePushProcessedNotification.genericTitle : plaintext.title,
                body: body.isEmpty ? RaemotePushProcessedNotification.genericBody : plaintext.content,
                target: target,
                nodeId: nodeId,
                isGeneric: title.isEmpty || body.isEmpty
            )
        } catch {
            return generic(nodeId: nodeId, target: fallbackTarget)
        }
    }

    private static func generic(
        nodeId: String,
        target: RaemoteNotificationTarget?
    ) -> RaemotePushProcessedNotification {
        RaemotePushProcessedNotification(
            title: RaemotePushProcessedNotification.genericTitle,
            body: RaemotePushProcessedNotification.genericBody,
            target: target,
            nodeId: nodeId,
            isGeneric: true
        )
    }
}
