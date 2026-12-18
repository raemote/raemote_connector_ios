import Foundation

/// The SSH key types Raemote can hold as this device's identity.
///
/// `preferenceOrder` is a product decision, not an alphabetical listing:
/// **post-quantum first**, then the hardware-backed key, then the software
/// pair. `preferred(isCreatable:)` walks that order and skips what this build
/// cannot actually produce, so the day `ssh-mldsa44-ed25519` reaches the SSH
/// client library it becomes the default with no other change — the policy
/// itself is covered by `SSHKeyAlgorithmTests.preferredBecomesPostQuantumOnceItIsCreatable`.
///
/// Why the post-quantum key is not simply shipped: OpenSSH 10.6's hybrid
/// signature is defined over **ML-DSA-44** + Ed25519, Apple's crypto stack
/// offers ML-DSA-65/87 only (no 44), and `swift-nio-ssh` has no ML-DSA support
/// and no extension point for a custom key type (`apple/swift-nio-ssh#269`).
/// Until that lands, `.mldsa44Ed25519` is listed, recommended and *creatable
/// nowhere* — it says so, instead of pretending to work.
nonisolated enum SSHKeyAlgorithm: String, CaseIterable, Sendable, Identifiable {
    /// `ssh-mldsa44-ed25519`: the hybrid scheme OpenSSH 10.6 enabled by
    /// default (`ssh-mldsa-eddsa.c`, draft-miller-sshm-mldsa44-ed25519-composite-sigs).
    case mldsa44Ed25519

    /// `ecdsa-sha2-nistp256` backed by the Secure Enclave: not post-quantum,
    /// but hardware-bound and non-exportable — the strongest key this build
    /// can actually create.
    case ecdsaP256

    /// `ssh-ed25519`: the most widely accepted key type, smallest signature.
    case ed25519

    /// `ecdsa-sha2-nistp384`: OpenSSH's own new default key size. Software.
    case ecdsaP384

    var id: String { rawValue }

    /// The key-format name, i.e. the first field of an `authorized_keys` line
    /// and the algorithm name in the SSH user-auth request.
    var openSSHName: String {
        switch self {
        case .mldsa44Ed25519: return "ssh-mldsa44-ed25519"
        case .ecdsaP256: return "ecdsa-sha2-nistp256"
        case .ed25519: return "ssh-ed25519"
        case .ecdsaP384: return "ecdsa-sha2-nistp384"
        }
    }

    var title: String {
        switch self {
        case .mldsa44Ed25519: return "ML-DSA-44 + Ed25519"
        case .ecdsaP256: return "ECDSA P-256"
        case .ed25519: return "Ed25519"
        case .ecdsaP384: return "ECDSA P-384"
        }
    }

    /// Whether a quantum computer could forge a signature made with this key.
    var isPostQuantum: Bool { self == .mldsa44Ed25519 }

    /// Where the private half lives. ML-DSA-44 can never be hardware-backed on
    /// iOS 26 (the Secure Enclave holds ML-DSA-65 only), so a post-quantum key
    /// is a Keychain-resident software key. The UI says so instead of implying
    /// parity with the Secure Enclave key.
    var storage: Storage {
        switch self {
        case .mldsa44Ed25519, .ed25519, .ecdsaP384: return .keychain
        case .ecdsaP256: return .secureEnclave
        }
    }

    nonisolated enum Storage: Sendable, Equatable {
        /// Hardware-bound, non-exportable, usable only while unlocked.
        case secureEnclave
        /// A seed in the Keychain: protected at rest, but not by hardware.
        case keychain

        var label: String {
            switch self {
            case .secureEnclave: return String(localized: "Secure Enclave")
            case .keychain: return String(localized: "Software (Keychain)")
            }
        }

        var detail: String {
            switch self {
            case .secureEnclave:
                return String(localized: "The private key never leaves the Secure Enclave and cannot be exported.")
            case .keychain:
                return String(localized: "The private key is a software key kept in this device's Keychain. It can be unlocked, but not hardware-bound.")
            }
        }
    }

    /// Why this build cannot create this key at all, `nil` when it can.
    var unavailableReason: String? {
        switch self {
        case .mldsa44Ed25519:
            return String(localized: "Waiting on ssh-mldsa44-ed25519 support in the SSH client library (apple/swift-nio-ssh#269).")
        case .ecdsaP256, .ed25519, .ecdsaP384:
            return nil
        }
    }

    var isCreatable: Bool { unavailableReason == nil }

    /// What the *server* has to be for this key to be accepted, `nil` when any
    /// modern sshd will do.
    var serverRequirement: String? {
        switch self {
        case .mldsa44Ed25519: return String(localized: "Server needs OpenSSH 10.6 or newer.")
        case .ecdsaP256, .ed25519, .ecdsaP384: return nil
        }
    }

    /// Strongest first. This is the only place the ranking lives.
    static let preferenceOrder: [SSHKeyAlgorithm] = [
        .mldsa44Ed25519,
        .ecdsaP256,
        .ed25519,
        .ecdsaP384,
    ]

    /// The first entry of `preferenceOrder` this build can create.
    ///
    /// `isCreatable` is injectable so a test can prove the ranking still puts
    /// ML-DSA-44 first once the client library supports it — no mutable state,
    /// no way for the "default" to quietly become a classic key later.
    static func preferred(
        among algorithms: [SSHKeyAlgorithm] = preferenceOrder,
        isCreatable: (SSHKeyAlgorithm) -> Bool = { $0.isCreatable }
    ) -> SSHKeyAlgorithm? {
        algorithms.first(where: isCreatable)
    }

    /// The key a new install creates when the user does not pick one.
    static var preferred: SSHKeyAlgorithm { preferred() ?? .ecdsaP256 }
}
