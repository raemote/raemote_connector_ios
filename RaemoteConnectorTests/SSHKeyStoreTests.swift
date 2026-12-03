import CryptoKit
import Foundation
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

    @Test func generatedKeyIsStableAndOpenSSHShaped() async throws {
        let storage = MemorySSHKeyStorage()
        let store = makeStore(storage: storage)

        let first = try await store.keyInfo()
        #expect(first.algorithm == "ecdsa-sha2-nistp256")
        #expect(first.openSSHPublicKey.hasPrefix("ecdsa-sha2-nistp256 "))
        #expect(first.fingerprint.hasPrefix("SHA256:"))
#if targetEnvironment(simulator)
        #expect(first.protection == .simulator)
#endif

        let second = try await store.keyInfo()
        #expect(second == first)

        // A fresh store over the same storage must recover the same key, not
        // silently mint a replacement.
        let reloaded = try await makeStore(storage: storage).keyInfo()
        #expect(reloaded == first)
    }

    @Test func fingerprintMatchesTheOpenSSHKeyBlob() async throws {
        let store = makeStore()
        let info = try await store.keyInfo()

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
        let store = makeStore()
        let info = try await store.keyInfo()

        #expect(
            info.authorizedKey(comment: "  Leo   iPhone\n")
                == "\(info.openSSHPublicKey) Leo-iPhone"
        )
        #expect(info.authorizedKey(comment: "   ") == info.openSSHPublicKey)
    }

    @Test func regenerateReplacesTheKey() async throws {
        let store = makeStore()

        let first = try await store.keyInfo()
        let second = try await store.regenerate()
        #expect(first != second)
        #expect(first.fingerprint != second.fingerprint)
        let reloaded = try await store.keyInfo()
        #expect(reloaded == second)
    }
}
