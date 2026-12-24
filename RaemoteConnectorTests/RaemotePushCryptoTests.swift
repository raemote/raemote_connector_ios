import CryptoKit
import Foundation
import Testing
@testable import Raemote_Connector

struct RaemotePushCryptoTests {
    private static let keyHex = "a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf"
    private static let node = "03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8"
    private static let messageID = "7c0b83b2-9a1d-4b2e-8f3a-2f6d1f4b5c6e"
    private static let deviceID = "8b0d6b1e-4a2f-4f5b-9b3e-2a5c1f7d9e10"
    private static let keyID = "a1b2c3d4e5f60708"
    private static let nonce = "EBESExQVFhcYGRob"
    private static let expiry: Int64 = 1_760_003_600
    private static let ciphertext = "75QDLOR2mZDuEBh9_BGGlrs3cKOA3Z_gOvRtWOKpBwqYaIqSrgBKUeXx5b0Sd0xE3MfFdUHEqF3eWPMbVDKdiE6PTSLv1VCrgzXSJGC3ULNYgM8srDYvb_ViOphVIeTut8u6CHohUEZqu9HYuq9VqQSaHxAhYLDQIuxTR7fNTC687FQoFxsWbuAxysA1yVy_LlJbtwK57i5Z3Q"

    @Test func decryptsTheFrozenServerVector() throws {
        let key = try #require(RaemotePushCrypto.decodeBase64URL(
            RaemotePushCrypto.encodeBase64URL(try hex(Self.keyHex))
        ))
        let plaintext = try RaemotePushCrypto.decrypt(
            envelope: try #require(RaemotePushEnvelope(userInfo: userInfo())),
            key: key
        )

        #expect(plaintext.v == 1)
        #expect(plaintext.title == "Hello")
        #expect(plaintext.content == "world")
        #expect(plaintext.createdAt == 1_760_000_000)
        #expect(plaintext.isPrivate == false)
        #expect(plaintext.target == .app(name: "jellyfin", path: "/home"))
    }

    @Test func authenticatedDataMatchesTheFrozenString() throws {
        let envelope = try #require(RaemotePushEnvelope(userInfo: userInfo()))
        let expected = [
            "raemote-envelope-v1",
            Self.messageID,
            Self.node,
            Self.deviceID,
            Self.keyID,
            Self.nonce,
            String(Self.expiry),
        ].joined(separator: "\n")

        let digest = SHA256.hash(data: envelope.authenticatedData)
            .map { String(format: "%02x", $0) }
            .joined()
        #expect(envelope.authenticatedData == Data(expected.utf8))
        #expect(envelope.authenticatedData.count == 203)
        #expect(digest == "397f96494f171e21d3ade1bc278229a34133bc2cc3a00034b8a6babd44f0f760")
    }

    @Test func changingRoutingMetadataFailsAuthentication() throws {
        let key = try hex(Self.keyHex)
        var tampered = userInfo()
        var envelope = try #require(tampered["raemote"] as? [String: Any])
        envelope["device_id"] = "00000000-0000-0000-0000-000000000000"
        tampered["raemote"] = envelope

        let changed = try #require(RaemotePushEnvelope(userInfo: tampered))
        #expect(throws: RaemotePushCryptoError.decryptionFailed) {
            try RaemotePushCrypto.decrypt(envelope: changed, key: key)
        }
    }

    @Test func rejectsExpiredOrWrongKeyNotifications() throws {
        let storage = InMemoryRaemotePushKeyStorage()
        let keys = RaemotePushKeyStore(storage: storage)
        try keys.upsert(
            RaemotePushKey(
                keyId: Self.keyID,
                key: RaemotePushCrypto.encodeBase64URL(try hex(Self.keyHex)),
                createdAt: 1_760_000_000
            ),
            nodeId: Self.node
        )

        #expect(throws: RaemotePushCryptoError.expired) {
            try RaemotePushCrypto.decrypt(
                userInfo: userInfo(),
                keys: keys,
                now: Date(timeIntervalSince1970: TimeInterval(Self.expiry))
            )
        }
        let emptyKeys = RaemotePushKeyStore(storage: InMemoryRaemotePushKeyStorage())
        #expect(throws: RaemotePushCryptoError.keyNotFound) {
            try RaemotePushCrypto.decrypt(
                userInfo: userInfo(),
                keys: emptyKeys,
                now: Date(timeIntervalSince1970: 1_760_000_100)
            )
        }
    }

    @Test func base64URLIsStrictAndCanonical() {
        #expect(RaemotePushCrypto.decodeBase64URL(Self.nonce) != nil)
        #expect(RaemotePushCrypto.decodeBase64URL("EBESExQVFhcYGRob=") == nil)
        #expect(RaemotePushCrypto.decodeBase64URL("EBESExQVFhcYGR+b") == nil)
        #expect(RaemotePushCrypto.decodeBase64URL("EBESExQVFhcYGR/b") == nil)
        #expect(RaemotePushCrypto.decodeBase64URL("A") == nil)
        #expect(RaemotePushCrypto.decodeBase64URL("AB") == nil)
    }

    @Test func keyRingKeepsTwoNewestKeysAndPrunesTheOldOne() {
        let first = RaemotePushKey(keyId: "0000000000000001", key: "AA", createdAt: 100)
        let second = RaemotePushKey(keyId: "0000000000000002", key: "AA", createdAt: 200)
        let third = RaemotePushKey(keyId: "0000000000000003", key: "AA", createdAt: 300)
        var ring = RaemotePushKeyRing()

        ring.upsert(first)
        ring.upsert(second)
        ring.upsert(third)
        #expect(ring.keys.map(\.keyId) == [second.keyId, third.keyId])

        ring.prune(olderThan: 150)
        #expect(ring.keys.map(\.keyId) == [second.keyId, third.keyId])
        ring.prune(olderThan: 250)
        #expect(ring.keys.map(\.keyId) == [third.keyId])
    }

    @Test @MainActor func managerMirrorsEnabledNodesForObservation() throws {
        let suite = "raemote-push-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shared = RaemotePushSharedStore(defaults: defaults)
        shared.setPushEnabled(true, nodeId: Self.node)

        let manager = PushRegistrationManager(shared: shared)
        #expect(manager.isPushEnabled(nodeId: Self.node))

        manager.serversDidChange([])
        #expect(!manager.isPushEnabled(nodeId: Self.node))

        shared.setPushEnabled(true, nodeId: Self.node)
        manager.syncEnabledNodesFromSharedStore()
        #expect(manager.isPushEnabled(nodeId: Self.node))
    }

    @Test func sharedStoreFailsClosedWhenAServerIsRemoved() throws {
        let suite = "raemote-push-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RaemotePushSharedStore(defaults: defaults)

        #expect(!store.isPaired(nodeId: Self.node))
        #expect(!store.isPushEnabled(nodeId: Self.node))

        store.setPushEnabled(true, nodeId: Self.node)
        #expect(store.isPaired(nodeId: Self.node))
        #expect(store.isPushEnabled(nodeId: Self.node))

        store.setPairedNodes(["ffffffffffffffff"])
        #expect(!store.isPaired(nodeId: Self.node))
        #expect(!store.isPushEnabled(nodeId: Self.node))
    }

    @Test func notificationProcessorResolvesTargetAndSuppressesDuplicates() throws {
        let suite = "raemote-push-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shared = RaemotePushSharedStore(defaults: defaults)
        shared.setPushEnabled(true, nodeId: Self.node)

        let storage = InMemoryRaemotePushKeyStorage()
        let keys = RaemotePushKeyStore(storage: storage)
        try keys.upsert(
            RaemotePushKey(
                keyId: Self.keyID,
                key: RaemotePushCrypto.encodeBase64URL(try hex(Self.keyHex)),
                createdAt: 1_760_000_000
            ),
            nodeId: Self.node
        )

        let first = RaemotePushNotificationProcessor.process(
            userInfo: userInfo(),
            keys: keys,
            shared: shared,
            now: Date(timeIntervalSince1970: 1_760_000_100)
        )
        #expect(first.title == "Hello")
        #expect(first.body == "world")
        #expect(first.target == .app(nodeId: Self.node, appName: "jellyfin", path: "/home"))
        #expect(!first.isGeneric)

        let duplicate = RaemotePushNotificationProcessor.process(
            userInfo: userInfo(),
            keys: keys,
            shared: shared,
            now: Date(timeIntervalSince1970: 1_760_000_101)
        )
        #expect(duplicate.isGeneric)
        #expect(duplicate.title == RaemotePushProcessedNotification.genericTitle)
        #expect(duplicate.target == .server(nodeId: Self.node))
    }

    @Test func previewProcessingDoesNotConsumeTheTapPath() throws {
        let suite = "raemote-push-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shared = RaemotePushSharedStore(defaults: defaults)
        shared.setPushEnabled(true, nodeId: Self.node)

        let storage = InMemoryRaemotePushKeyStorage()
        let keys = RaemotePushKeyStore(storage: storage)
        try keys.upsert(
            RaemotePushKey(
                keyId: Self.keyID,
                key: RaemotePushCrypto.encodeBase64URL(try hex(Self.keyHex)),
                createdAt: 1_760_000_000
            ),
            nodeId: Self.node
        )

        let preview = RaemotePushNotificationProcessor.process(
            userInfo: userInfo(),
            keys: keys,
            shared: shared,
            now: Date(timeIntervalSince1970: 1_760_000_100),
            markSeen: false
        )
        #expect(preview.messageId == Self.messageID)
        #expect(!preview.isDuplicate)
        #expect(preview.target == .app(nodeId: Self.node, appName: "jellyfin", path: "/home"))

        let tap = RaemotePushNotificationProcessor.process(
            userInfo: userInfo(),
            keys: keys,
            shared: shared,
            now: Date(timeIntervalSince1970: 1_760_000_101)
        )
        #expect(tap.messageId == Self.messageID)
        #expect(!tap.isDuplicate)
        #expect(tap.target == .app(nodeId: Self.node, appName: "jellyfin", path: "/home"))
    }

    private func userInfo() -> [AnyHashable: Any] {
        [
            "raemote": [
                "v": 1,
                "id": Self.messageID,
                "node": Self.node,
                "device_id": Self.deviceID,
                "key_id": Self.keyID,
                "nonce": Self.nonce,
                "ct": Self.ciphertext,
                "exp": Self.expiry,
            ],
        ]
    }

    private func hex(_ value: String) throws -> Data {
        let bytes = stride(from: 0, to: value.count, by: 2).map { offset -> UInt8 in
            let start = value.index(value.startIndex, offsetBy: offset)
            let end = value.index(start, offsetBy: 2)
            return UInt8(value[start..<end], radix: 16)!
        }
        return Data(bytes)
    }
}
