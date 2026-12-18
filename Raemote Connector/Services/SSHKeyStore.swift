import CryptoKit
import Foundation
import NIOSSH
import Security

/// The public half of this device's SSH identity, plus enough metadata for the
/// UI to explain what protects it.
nonisolated struct SSHKeyInfo: Sendable, Equatable {
    enum Protection: Sendable, Equatable {
        /// Hardware-bound: the private half cannot be exported, ever.
        case secureEnclave
        /// A software key sitting in the Keychain. `ecdsaP256` lands here on the
        /// simulator, where no Secure Enclave exists; `ed25519` and `ecdsaP384`
        /// land here everywhere, by nature.
        case software

        var label: String {
            switch self {
            case .secureEnclave:
                return String(localized: "Secure Enclave")
            case .software:
                return String(localized: "Software key (Keychain)")
            }
        }
    }

    /// OpenSSH public-key form: `algorithm base64`, without a comment.
    let openSSHPublicKey: String
    let fingerprint: String
    let protection: Protection
    /// The key type that produced `openSSHPublicKey`. Stored rather than parsed
    /// back out of the text so a mismatch is a compile-time problem, not a
    /// silent mislabel in the rotation UI.
    let algorithm: SSHKeyAlgorithm

    var openSSHName: String { algorithm.openSSHName }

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
    /// No key has been created yet — the caller has to ask the user which type
    /// to make (`SSHKeyPickerView`), never mint one behind their back.
    case noKey
    case unsupportedAlgorithm(SSHKeyAlgorithm)

    var errorDescription: String? {
        switch self {
        case .secureEnclaveUnavailable:
            return String(localized: "The Secure Enclave is not available on this device. Raemote will not silently fall back to a software key — pick Ed25519 or ECDSA P-384 instead.")
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return String(format: String(localized: "The Keychain could not store the SSH key: %@"), message)
        case .keyGeneration(let reason):
            return String(format: String(localized: "Could not generate the SSH key: %@"), reason)
        case .storedKeyUnreadable:
            return String(localized: "The saved SSH key can't be read. Change it to create a new key.")
        case .publicKeyExportFailed:
            return String(localized: "The SSH key was created, but its public key could not be exported.")
        case .noKey:
            return String(localized: "No SSH key on this device yet. Create one first.")
        case .unsupportedAlgorithm(let algorithm):
            let base = String(format: String(localized: "This build cannot create a %@ key."), algorithm.title)
            let reason = (algorithm.unavailableReason ?? "").trimmingCharacters(in: .whitespaces)
            return reason.isEmpty ? base : "\(base) \(reason)"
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
/// The key type is chosen by the user (`SSHKeyAlgorithm`) — post-quantum when
/// this build can produce it, otherwise one of the classic types, each behind an
/// explicit warning that a quantum computer could forge it. On a real device the
/// ECDSA P-256 key lives in the Secure Enclave as an opaque, non-exportable
/// blob; the other types are software keys kept in the Keychain, and the UI
/// labels them as such rather than implying the same protection.
///
/// One key serves the whole app. It is a device identity, like `~/.ssh/id_*` on
/// a laptop, not a per-server credential. The user decides which accounts may
/// trust it by adding the exported public key to `authorized_keys`.
actor SSHKeyStore {
    static let shared = SSHKeyStore()

    private enum Kind {
        static let secureEnclave: UInt8 = 1
        static let software: UInt8 = 2
        static let softwareEd25519: UInt8 = 3
        static let softwareP384: UInt8 = 4
    }

    private enum Material {
        case secureEnclave(SecureEnclave.P256.Signing.PrivateKey)
        case softwareP256(P256.Signing.PrivateKey)
        case softwareEd25519(Curve25519.Signing.PrivateKey)
        case softwareP384(P384.Signing.PrivateKey)

        var nioKey: NIOSSHPrivateKey {
            switch self {
            case .secureEnclave(let key):
                return NIOSSHPrivateKey(secureEnclaveP256Key: key)
            case .softwareP256(let key):
                return NIOSSHPrivateKey(p256Key: key)
            case .softwareEd25519(let key):
                return NIOSSHPrivateKey(ed25519Key: key)
            case .softwareP384(let key):
                return NIOSSHPrivateKey(p384Key: key)
            }
        }

        /// The type the stored blob was created as. `softwareP256` can only
        /// come from `.ecdsaP256` (the simulator stand-in for the Secure
        /// Enclave key), so it reports that type.
        var algorithm: SSHKeyAlgorithm {
            switch self {
            case .secureEnclave, .softwareP256: return .ecdsaP256
            case .softwareEd25519: return .ed25519
            case .softwareP384: return .ecdsaP384
            }
        }

        var protection: SSHKeyInfo.Protection {
            switch self {
            case .secureEnclave:
                return .secureEnclave
            case .softwareP256, .softwareEd25519, .softwareP384:
                return .software
            }
        }

        var storedBlob: Data {
            switch self {
            case .secureEnclave(let key):
                return Data([Kind.secureEnclave]) + key.dataRepresentation
            case .softwareP256(let key):
                return Data([Kind.software]) + key.rawRepresentation
            case .softwareEd25519(let key):
                return Data([Kind.softwareEd25519]) + key.rawRepresentation
            case .softwareP384(let key):
                return Data([Kind.softwareP384]) + key.rawRepresentation
            }
        }
    }

    private let storage: any SSHKeyStorage
    private var cached: SSHKeyInfo?

    init(
        service: String = KeychainSecretStore.defaultService + ".ssh-key",
        // Deliberately still `ecdsa-p256`, the account name from before key
        // choice existed: renaming it would orphan every existing install's
        // key, and to servers that trust the old public key this device would
        // look like a stranger. The blob's first byte, not the account name,
        // says which type is stored.
        account: String = "ecdsa-p256"
    ) {
        storage = KeychainSSHKeyStorage(service: service, account: account)
    }

    init(storage: any SSHKeyStorage) {
        self.storage = storage
    }

    /// The stored key, or `nil` when the user has never created one.
    ///
    /// Deliberately does **not** mint a key on first call: creating a classic
    /// key has to be a choice the user confirms (see `SSHKeyPickerView`), and a
    /// getter that quietly creates one would rob the confirmation of its point.
    func keyInfo() throws -> SSHKeyInfo? {
        if let cached {
            return cached
        }
        guard let blob = try storage.load() else {
            return nil
        }
        let info = try Self.makeInfo(from: Self.decode(blob))
        cached = info
        return info
    }

    /// The key object used by the SSH client. On a device the ECDSA P-256
    /// private material never leaves the Secure Enclave; NIOSSH receives a
    /// signing handle.
    func privateKey() throws -> NIOSSHPrivateKey {
        guard let blob = try storage.load() else {
            throw SSHKeyStoreError.noKey
        }
        return try Self.decode(blob).nioKey
    }

    /// Create the first key, or replace the current one with `algorithm`.
    ///
    /// Callers must have shown the post-quantum warning first when
    /// `algorithm.isPostQuantum` is false, and, when a key already existed, told
    /// the user that every server trusting the old public key needs the new one.
    @discardableResult
    func create(_ algorithm: SSHKeyAlgorithm) throws -> SSHKeyInfo {
        guard algorithm.isCreatable else {
            throw SSHKeyStoreError.unsupportedAlgorithm(algorithm)
        }
        let material = try Self.createMaterial(algorithm)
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

    private static func createMaterial(_ algorithm: SSHKeyAlgorithm) throws -> Material {
        switch algorithm {
        case .mldsa44Ed25519:
            // No client-side ML-DSA yet, and no way to bolt one on: NIOSSH's
            // key enum is closed and ssh-mldsa44-ed25519 needs ML-DSA-44, which
            // Apple's crypto stack does not expose (ML-DSA-65/87 only).
            throw SSHKeyStoreError.unsupportedAlgorithm(algorithm)

        case .ecdsaP256:
#if targetEnvironment(simulator)
            return .softwareP256(P256.Signing.PrivateKey())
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

        case .ed25519:
            return .softwareEd25519(Curve25519.Signing.PrivateKey())

        case .ecdsaP384:
            return .softwareP384(P384.Signing.PrivateKey())
        }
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
                return .softwareP256(try P256.Signing.PrivateKey(rawRepresentation: payload))
            case Kind.softwareEd25519:
                return .softwareEd25519(try Curve25519.Signing.PrivateKey(rawRepresentation: payload))
            case Kind.softwareP384:
                return .softwareP384(try P384.Signing.PrivateKey(rawRepresentation: payload))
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
            protection: material.protection,
            algorithm: material.algorithm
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
