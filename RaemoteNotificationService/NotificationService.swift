import UserNotifications

/// Rewrites an APNs alert with the decrypted title/body and a tap target.
/// It never performs network access and never logs plaintext or key material.
final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?
    private var didDeliver = false

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler
        guard let best = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            didDeliver = true
            return
        }
        bestAttempt = best

        let processed = RaemotePushNotificationProcessor.process(
            userInfo: request.content.userInfo,
            keys: RaemotePushKeyStore.shared,
            shared: RaemotePushSharedStore.shared
        )
        best.title = processed.title
        best.body = processed.body
        if let nodeId = processed.nodeId {
            best.userInfo["raemote.node"] = nodeId
        }
        if let target = processed.target {
            best.userInfo["raemote.target"] = target.userInfoValue
        }
        // Record the history row here (the extension is the one place that sees
        // every delivered notification first); the marker keeps the app's
        // foreground/tap path from appending a duplicate.
        RaemoteNotificationHistoryStore.shared.record(processed: processed)
        best.userInfo[RaemoteNotificationHistoryPayload.recordedKey] = true
        // The app sees a resolved target, not the ciphertext. If the app gets a
        // raw envelope in a foreground delivery, it can still decrypt it with
        // the same shared keyring.
        best.userInfo[RaemotePushEnvelope.userInfoKey] = nil
        deliver(best)
    }

    override func serviceExtensionTimeWillExpire() {
        guard let bestAttempt else { return }
        deliver(bestAttempt)
    }

    private func deliver(_ content: UNNotificationContent) {
        guard !didDeliver else { return }
        didDeliver = true
        contentHandler?(content)
        contentHandler = nil
    }
}
