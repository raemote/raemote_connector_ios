import CryptoKit
import Foundation
import NIOSSH
import Testing
@testable import Raemote_Connector

nonisolated private final class MemorySSHKeyStorage: SSHKeyStorage, @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var blob: Data?

    nonisolated func load() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return blob
    }

    nonisolated func save(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        blob = data
    }

    nonisolated func delete() throws {
        lock.lock()
        defer { lock.unlock() }
        blob = nil
    }
}

struct SSHKeyStoreTests {
    private func makeStore(storage: MemorySSHKeyStorage = MemorySSHKeyStorage()) -> SSHKeyStore {
        SSHKeyStore(storage: storage)
    }

    @Test func noKeyIsNilRatherThanCreatedOnDemand() async throws {
        let store = makeStore()

        // The chooser, not a getter, decides what gets created — a getter that
        // minted a classic key would skip the post-quantum confirmation.
        #expect(try await store.keyInfo() == nil)
        await #expect(throws: SSHKeyStoreError.self) {
            _ = try await store.privateKey()
        }
        #expect(try await store.keyInfo() == nil)
    }

    @Test func generatedKeyIsStableAndOpenSSHShaped() async throws {
        let storage = MemorySSHKeyStorage()
        let store = makeStore(storage: storage)

        let first = try await store.create(.ecdsaP256)
        #expect(first.algorithm == .ecdsaP256)
        #expect(first.openSSHName == "ecdsa-sha2-nistp256")
        #expect(first.openSSHPublicKey.hasPrefix("ecdsa-sha2-nistp256 "))
        #expect(first.fingerprint.hasPrefix("SHA256:"))
#if targetEnvironment(simulator)
        #expect(first.protection == .software)
#else
        #expect(first.protection == .secureEnclave)
#endif

        let second = try await store.keyInfo()
        #expect(second == first)

        // A fresh store over the same storage must recover the same key, not
        // silently mint a replacement.
        let reloaded = try await makeStore(storage: storage).keyInfo()
        #expect(reloaded == first)
    }

    @Test func everyCreatableAlgorithmProducesItsOwnKeyType() async throws {
        for algorithm in SSHKeyAlgorithm.allCases where algorithm.isCreatable {
            let storage = MemorySSHKeyStorage()
            let info = try await makeStore(storage: storage).create(algorithm)
            #expect(info.algorithm == algorithm)
            #expect(info.openSSHPublicKey.hasPrefix("\(algorithm.openSSHName) "))
            #expect(info.fingerprint.hasPrefix("SHA256:"))

            // The private half has to survive the blob round-trip, otherwise
            // login works once and then fails after a relaunch.
            let key = try await makeStore(storage: storage).privateKey()
            #expect(String(openSSHPublicKey: key.publicKey) == info.openSSHPublicKey)
        }
    }

    @Test func postQuantumKeyIsRefusedInsteadOfSilentlyDowngraded() async throws {
        let store = makeStore()
        #expect(!SSHKeyAlgorithm.mldsa44Ed25519.isCreatable)

        await #expect(throws: SSHKeyStoreError.self) {
            _ = try await store.create(.mldsa44Ed25519)
        }
        #expect(try await store.keyInfo() == nil)
    }

    @Test func fingerprintMatchesTheOpenSSHKeyBlob() async throws {
        let info = try await makeStore().create(.ed25519)

        let fields = info.openSSHPublicKey.split(separator: " ")
        #expect(fields.count == 2)
        let blob = try #require(Data(base64Encoded: String(fields[1])))
        let expected = "SHA256:"
            + Data(SHA256.hash(data: blob))
            .base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        #expect(info.fingerprint == expected)
    }

    @Test func authorizedKeySanitizesTheComment() async throws {
        let info = try await makeStore().create(.ecdsaP256)

        #expect(
            info.authorizedKey(comment: "  Leo   iPhone\n")
                == "\(info.openSSHPublicKey) Leo-iPhone"
        )
        #expect(info.authorizedKey(comment: "   ") == info.openSSHPublicKey)
    }

    @Test func createReplacesTheKeyAndTheType() async throws {
        let store = makeStore()

        let first = try await store.create(.ecdsaP256)
        let second = try await store.create(.ed25519)
        #expect(first.fingerprint != second.fingerprint)
        #expect(second.algorithm == .ed25519)
        #expect(try await store.keyInfo() == second)
    }

    @Test func legacyBlobsFromBeforeKeyChoiceStillDecode() async throws {
        // Installs from before the chooser existed stored kind 1 (Secure
        // Enclave) or kind 2 (software P-256); both must keep working, or a
        // server that trusts the old public key would lock the device out.
        let software = Data([2]) + P256.Signing.PrivateKey().rawRepresentation
        let storage = MemorySSHKeyStorage()
        try storage.save(software)

        let info = try await makeStore(storage: storage).keyInfo()
        #expect(info?.algorithm == .ecdsaP256)
        #expect(info?.protection == .software)
        #expect(info?.openSSHName == "ecdsa-sha2-nistp256")
    }
}
