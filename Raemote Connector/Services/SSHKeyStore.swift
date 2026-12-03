import CryptoKit
import Foundation
import NIOSSH
import Security

/// The public half of this device's SSH identity, plus enough metadata for the
/// UI to explain what protects it.
nonisolated struct SSHKeyInfo: Sendable, Equatable {
    enum Protection: Sendable, Equatable {
        case secureEnclave
        case simulator

        var label: String {
            switch self {
            case .secureEnclave:
                return "Secure Enclave"
            case .simulator:
                return "Software key (simulator)"
            }
        }
    }

    /// OpenSSH public-key form: `algorithm base64`, without a comment.
    let openSSHPublicKey: String
    let fingerprint: String
    let protection: Protection

    var algorithm: String {
        openSSHPublicKey
            .split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map(String.init) ?? "ssh"
    }

    /// The full `authorized_keys` line. The comment is display-only; it is
    /// sanitized so a device name can never split the line or inject options.
    func authorizedKey(comment: String) -> String {
        let cleaned = comment
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let bounded = String(cleaned.prefix(80))
        return bounded.isEmpty ? openSSHPublicKey : "\(openSSHPublicKey) \(bounded)"
    }
}

enum SSHKeyStoreError: LocalizedError {
    case secureEnclaveUnavailable
    case keychain(OSStatus)
    case keyGeneration(String)
    case storedKeyUnreadable
    case publicKeyExportFailed

    var errorDescription: String? {
        switch self {
        case .secureEnclaveUnavailable:
            return "The Secure Enclave is not available on this device. Raemote will not fall back to a software key."
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "The Keychain could not store the SSH key: \(message)"
        case .keyGeneration(let reason):
            return "Could not generate the SSH key: \(reason)"
        case .storedKeyUnreadable:
            return "The saved SSH key can't be read. Replace it to create a new key."
        case .publicKeyExportFailed:
            return "The SSH key was created, but its public key could not be exported."
        }
    }
}

/// The small persistence surface `SSHKeyStore` needs. The app uses the
/// Keychain; tests use an in-memory implementation so they do not depend on a
/// signed test host's Keychain entitlement.
protocol SSHKeyStorage: Sendable {
    nonisolated func load() throws -> Data?
    nonisolated func save(_ data: Data) throws
    nonisolated func delete() throws
}

final class KeychainSSHKeyStorage: SSHKeyStorage, @unchecked Sendable {
    private let service: String
    private let account: String

    nonisolated init(
        service: String = KeychainSecretStore.defaultService + ".ssh-key",
        account: String = "ecdsa-p256"
    ) {
        self.service = service
        self.account = account
    }

    nonisolated func load() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else {
                throw SSHKeyStoreError.storedKeyUnreadable
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw SSHKeyStoreError.keychain(status)
        }
    }

    nonisolated func save(_ data: Data) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let query = baseQuery()
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw SSHKeyStoreError.keychain(updateStatus)
        }

        var addQuery = query
        addQuery.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SSHKeyStoreError.keychain(addStatus)
        }
    }

    nonisolated func delete() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SSHKeyStoreError.keychain(status)
        }
    }

    nonisolated private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }
}

/// Generates and persists this device's SSH identity.
///
/// On a real device the private key lives in the Secure Enclave and is stored
/// as an opaque, non-exportable key blob. On the simulator—where the Secure
/// Enclave does not exist—we use a software P-256 key so the UI and key-auth
/// path remain testable; the UI labels that key explicitly.
///
/// One key serves the whole app. It is a device identity, like `~/.ssh/id_*`
/// on a laptop, not a per-server credential. The user decides which accounts
/// may trust it by adding the exported public key to `authorized_keys`.
actor SSHKeyStore {
    static let shared = SSHKeyStore()

    private enum Kind {
        static let secureEnclave: UInt8 = 1
        static let software: UInt8 = 2
    }

    private enum Material {
        case secureEnclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)

        var nioKey: NIOSSHPrivateKey {
            switch self {
            case .secureEnclave(let key):
                return NIOSSHPrivateKey(secureEnclaveP256Key: key)
            case .software(let key):
                return NIOSSHPrivateKey(p256Key: key)
            }
        }

        var protection: SSHKeyInfo.Protection {
            switch self {
            case .secureEnclave:
                return .secureEnclave
            case .software:
                return .simulator
            }
        }

        var storedBlob: Data {
            switch self {
            case .secureEnclave(let key):
                return Data([Kind.secureEnclave]) + key.dataRepresentation
            case .software(let key):
                return Data([Kind.software]) + key.rawRepresentation
            }
        }
    }

    private let storage: any SSHKeyStorage
    private var cached: SSHKeyInfo?

    init(
        service: String = KeychainSecretStore.defaultService + ".ssh-key",
        account: String = "ecdsa-p256"
    ) {
        storage = KeychainSSHKeyStorage(service: service, account: account)
    }

    init(storage: any SSHKeyStorage) {
        self.storage = storage
    }

    /// Load the existing key or create one on first use.
    func keyInfo() throws -> SSHKeyInfo {
        if let cached {
            return cached
        }
        let material = try loadOrCreateMaterial()
        let info = try Self.makeInfo(from: material)
        cached = info
        return info
    }

    /// The key object used by the SSH client. The private material never leaves
    /// the Secure Enclave on a device; NIOSSH receives a signing handle.
    func privateKey() throws -> NIOSSHPrivateKey {
        try loadOrCreateMaterial().nioKey
    }

    /// Create a fresh key, replacing the old one. Callers must warn that every
    /// server which trusted the old public key will need the new one.
    func regenerate() throws -> SSHKeyInfo {
        let material = try Self.createMaterial()
        try storage.save(material.storedBlob)
        let info = try Self.makeInfo(from: material)
        cached = info
        return info
    }

    /// Remove the stored key. Used by tests and by a future explicit reset UI.
    func delete() throws {
        try storage.delete()
        cached = nil
    }

    // MARK: - Key material

    private func loadOrCreateMaterial() throws -> Material {
        if let blob = try storage.load() {
            return try Self.decode(blob)
        }
        let material = try Self.createMaterial()
        try storage.save(material.storedBlob)
        return material
    }

    private static func createMaterial() throws -> Material {
#if targetEnvironment(simulator)
        return .software(P256.Signing.PrivateKey())
#else
        guard SecureEnclave.isAvailable else {
            throw SSHKeyStoreError.secureEnclaveUnavailable
        }

        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .privateKeyUsage,
            &error
        ) else {
            let reason = error.map { String(describing: $0.takeRetainedValue()) } ?? "access control"
            throw SSHKeyStoreError.keyGeneration(reason)
        }

        do {
            return .secureEnclave(try SecureEnclave.P256.Signing.PrivateKey(accessControl: access))
        } catch {
            throw SSHKeyStoreError.keyGeneration(error.localizedDescription)
        }
#endif
    }

    private static func decode(_ blob: Data) throws -> Material {
        guard let kind = blob.first else {
            throw SSHKeyStoreError.storedKeyUnreadable
        }
        let payload = Data(blob.dropFirst())
        do {
            switch kind {
            case Kind.secureEnclave:
                return .secureEnclave(
                    try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: payload)
                )
            case Kind.software:
                return .software(try P256.Signing.PrivateKey(rawRepresentation: payload))
            default:
                throw SSHKeyStoreError.storedKeyUnreadable
            }
        } catch let error as SSHKeyStoreError {
            throw error
        } catch {
            throw SSHKeyStoreError.storedKeyUnreadable
        }
    }

    private static func makeInfo(from material: Material) throws -> SSHKeyInfo {
        let openSSH = String(openSSHPublicKey: material.nioKey.publicKey)
        guard let fingerprint = fingerprint(forOpenSSHPublicKey: openSSH) else {
            throw SSHKeyStoreError.publicKeyExportFailed
        }
        return SSHKeyInfo(
            openSSHPublicKey: openSSH,
            fingerprint: fingerprint,
            protection: material.protection
        )
    }

    /// OpenSSH's `SHA256:<base64>` fingerprint, computed over the decoded key
    /// blob (not over the textual OpenSSH line).
    static func fingerprint(forOpenSSHPublicKey key: String) -> String? {
        let fields = key.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard fields.count >= 2, let blob = Data(base64Encoded: String(fields[1])) else {
            return nil
        }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:\(digest.replacingOccurrences(of: "=", with: ""))"
    }

}
