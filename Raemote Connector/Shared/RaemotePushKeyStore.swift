import Foundation
import Security

/// One AES-256-GCM key for a `(phone, server)` pairing. The key itself is
/// stored base64url in the Keychain blob so the app, the NSE, and tests all
/// speak the same representation.
nonisolated struct RaemotePushKey: Codable, Equatable, Sendable {
    let keyId: String
    let key: String
    let createdAt: Int64

    private enum CodingKeys: String, CodingKey {
        case keyId = "key_id"
        case key
        case createdAt = "created_at"
    }

    var keyData: Data? {
        RaemotePushCrypto.decodeBase64URL(key)
    }

    static func generate(now: Date = .now) -> RaemotePushKey? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        return RaemotePushKey(
            keyId: RaemotePushCrypto.randomHex(byteCount: 8),
            key: RaemotePushCrypto.encodeBase64URL(Data(bytes)),
            createdAt: Int64(now.timeIntervalSince1970)
        )
    }
}

nonisolated struct RaemotePushKeyRing: Codable, Equatable, Sendable {
    var keys: [RaemotePushKey] = []

    mutating func upsert(_ newKey: RaemotePushKey, maximum: Int = 2) {
        keys.removeAll { $0.keyId == newKey.keyId }
        keys.append(newKey)
        if keys.count > maximum {
            keys.removeFirst(keys.count - maximum)
        }
    }

    mutating func prune(olderThan cutoff: Int64) {
        guard keys.count > 1 else { return }
        // Keep the newest key even if the clock is wrong; older keys only exist
        // for in-flight notifications.
        let newest = keys.max { $0.createdAt < $1.createdAt }
        keys.removeAll { key in
            key.keyId != newest?.keyId && key.createdAt < cutoff
        }
    }
}

nonisolated protocol RaemotePushKeyStorage: Sendable {
    func load(nodeId: String) throws -> Data?
    func save(_ data: Data, nodeId: String) throws
    func delete(nodeId: String) throws
}

/// Keychain storage shared by the app and its Notification Service Extension.
/// The service/account names are fixed constants: deriving them from the
/// current bundle id would give the app and the extension different namespaces.
nonisolated final class KeychainRaemotePushKeyStorage: RaemotePushKeyStorage, @unchecked Sendable {
    static let service = "raemote.push.keys"

    private let accessGroup: String?

    init(accessGroup: String? = RaemotePushKeychainAccess.group) {
        self.accessGroup = accessGroup
    }

    func load(nodeId: String) throws -> Data? {
        var query = baseQuery(nodeId: nodeId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            return item as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw RaemotePushKeyStoreError.keychain(status)
        }
    }

    func save(_ data: Data, nodeId: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let query = baseQuery(nodeId: nodeId)
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else {
            throw RaemotePushKeyStoreError.keychain(update)
        }
        var add = query
        add.merge(attributes) { _, new in new }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw RaemotePushKeyStoreError.keychain(status)
        }
    }

    func delete(nodeId: String) throws {
        let status = SecItemDelete(baseQuery(nodeId: nodeId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw RaemotePushKeyStoreError.keychain(status)
        }
    }

    private func baseQuery(nodeId: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: "push.\(nodeId.lowercased())",
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

nonisolated enum RaemotePushKeychainAccess {
    /// Expanded by Xcode from `$(AppIdentifierPrefix)$(RAEMOTE_KEYCHAIN_GROUP)`
    /// in the app and NSE Info.plist files.
    static var group: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "RaemoteKeychainAccessGroup") as? String,
              !value.isEmpty,
              !value.contains("$(")
        else { return nil }
        return value
    }
}

nonisolated enum RaemotePushKeyStoreError: LocalizedError {
    case keychain(OSStatus)
    case malformedRecord
    case keyGenerationFailed

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return String(format: String(localized: "The notification key could not be read from the shared Keychain: %@"), message)
        case .malformedRecord:
            return String(localized: "The stored notification key is unreadable.")
        case .keyGenerationFailed:
            return String(localized: "Could not generate a notification key.")
        }
    }
}

/// The app/NSE keyring. Keep at most two keys per server: the current one and a
/// short-lived previous one for notifications already queued at APNs.
nonisolated final class RaemotePushKeyStore: RaemotePushKeyProviding, @unchecked Sendable {
    static let shared = RaemotePushKeyStore()
    static let gracePeriod: TimeInterval = 24 * 60 * 60

    private let storage: any RaemotePushKeyStorage
    private let lock = NSLock()

    init(storage: any RaemotePushKeyStorage = KeychainRaemotePushKeyStorage()) {
        self.storage = storage
    }

    func ring(nodeId: String) -> RaemotePushKeyRing {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? storage.load(nodeId: nodeId) else {
            return RaemotePushKeyRing()
        }
        return (try? JSONDecoder().decode(RaemotePushKeyRing.self, from: data))
            ?? RaemotePushKeyRing()
    }

    func currentKey(nodeId: String) -> RaemotePushKey? {
        ring(nodeId: nodeId).keys.last
    }

    func key(nodeId: String, keyId: String) -> Data? {
        ring(nodeId: nodeId).keys.first { $0.keyId == keyId }?.keyData
    }

    @discardableResult
    func ensureKey(nodeId: String, now: Date = .now) throws -> RaemotePushKey {
        if let existing = currentKey(nodeId: nodeId) { return existing }
        guard let key = RaemotePushKey.generate(now: now) else {
            throw RaemotePushKeyStoreError.keyGenerationFailed
        }
        try upsert(key, nodeId: nodeId)
        return key
    }

    func upsert(_ key: RaemotePushKey, nodeId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var ring = try loadRingLocked(nodeId: nodeId)
        ring.upsert(key)
        try saveRingLocked(ring, nodeId: nodeId)
    }

    func prune(nodeId: String, now: Date = .now) throws {
        lock.lock()
        defer { lock.unlock() }
        var ring = try loadRingLocked(nodeId: nodeId)
        let cutoff = Int64(now.addingTimeInterval(-Self.gracePeriod).timeIntervalSince1970)
        ring.prune(olderThan: cutoff)
        try saveRingLocked(ring, nodeId: nodeId)
    }

    func remove(nodeId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try storage.delete(nodeId: nodeId)
    }

    private func loadRingLocked(nodeId: String) throws -> RaemotePushKeyRing {
        guard let data = try storage.load(nodeId: nodeId) else {
            return RaemotePushKeyRing()
        }
        do {
            return try JSONDecoder().decode(RaemotePushKeyRing.self, from: data)
        } catch {
            throw RaemotePushKeyStoreError.malformedRecord
        }
    }

    private func saveRingLocked(_ ring: RaemotePushKeyRing, nodeId: String) throws {
        let data = try JSONEncoder().encode(ring)
        try storage.save(data, nodeId: nodeId)
    }
}

/// Test-only and previews use. Never stores anything outside the process.
nonisolated final class InMemoryRaemotePushKeyStorage: RaemotePushKeyStorage, @unchecked Sendable {
    private var records: [String: Data] = [:]
    private let lock = NSLock()

    init() {}

    func load(nodeId: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return records[nodeId.lowercased()]
    }

    func save(_ data: Data, nodeId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        records[nodeId.lowercased()] = data
    }

    func delete(nodeId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        records[nodeId.lowercased()] = nil
    }
}
