import Foundation
import Testing
@testable import Raemote_Connector

/// The policy behind the chooser: which key is offered by default, and what the
/// user is told about each one. These tests are the reason the "post-quantum by
/// default" rule survives the day the client library can actually sign with
/// ML-DSA-44 — nothing else has to change, and nothing can quietly reorder it.
struct SSHKeyAlgorithmTests {
    @Test func postQuantumIsFirstInThePreferenceOrder() {
        #expect(SSHKeyAlgorithm.preferenceOrder.first == .mldsa44Ed25519)
        #expect(SSHKeyAlgorithm.preferenceOrder.first?.isPostQuantum == true)
        #expect(SSHKeyAlgorithm.preferenceOrder.dropFirst().allSatisfy { !$0.isPostQuantum })
    }

    @Test func preferredBecomesPostQuantumOnceItIsCreatable() {
        // Today: not creatable, so the default falls to the strongest key that
        // can actually be made.
        #expect(SSHKeyAlgorithm.preferred == .ecdsaP256)
        #expect(!SSHKeyAlgorithm.mldsa44Ed25519.isCreatable)

        // The day NIOSSH signs with ssh-mldsa44-ed25519 the same code defaults
        // to the post-quantum key, with no edit to any call site.
        let future = SSHKeyAlgorithm.preferred(among: SSHKeyAlgorithm.preferenceOrder) { _ in true }
        #expect(future == .mldsa44Ed25519)

        // A build that can only do software keys still never loses the order.
        let softwareOnly = SSHKeyAlgorithm.preferred { $0.isCreatable && $0.storage == .keychain }
        #expect(softwareOnly == .ed25519)
    }

    @Test func preferredIsNilWhenNothingCanBeCreated() {
        #expect(SSHKeyAlgorithm.preferred { _ in false } == nil)
    }

    @Test func everyAlgorithmCarriesTheOpenSSHNameTheServerMatches() {
        #expect(SSHKeyAlgorithm.mldsa44Ed25519.openSSHName == "ssh-mldsa44-ed25519")
        #expect(SSHKeyAlgorithm.ecdsaP256.openSSHName == "ecdsa-sha2-nistp256")
        #expect(SSHKeyAlgorithm.ed25519.openSSHName == "ssh-ed25519")
        #expect(SSHKeyAlgorithm.ecdsaP384.openSSHName == "ecdsa-sha2-nistp384")
    }

    @Test func onlyTheHybridKeyClaimsToBePostQuantum() {
        #expect(SSHKeyAlgorithm.allCases.filter(\.isPostQuantum) == [.mldsa44Ed25519])
    }

    @Test func postQuantumKeyExplainsItsStorageAndServerRequirement() {
        let pq = SSHKeyAlgorithm.mldsa44Ed25519
        // No hardware ML-DSA-44 on iOS (the Secure Enclave holds ML-DSA-65
        // only), so the claim has to be "software", not "Secure Enclave".
        #expect(pq.storage == .keychain)
        #expect(pq.serverRequirement?.contains("OpenSSH 10.6") == true)
        #expect(pq.unavailableReason?.contains("swift-nio-ssh") == true)

        for algorithm in SSHKeyAlgorithm.allCases where algorithm.isCreatable {
            #expect(algorithm.serverRequirement == nil)
            #expect(algorithm.unavailableReason == nil)
        }
    }

    @Test func onlyTheSecureEnclaveKeyIsHardwareBound() {
        #expect(SSHKeyAlgorithm.ecdsaP256.storage == .secureEnclave)
        #expect(SSHKeyAlgorithm.ed25519.storage == .keychain)
        #expect(SSHKeyAlgorithm.ecdsaP384.storage == .keychain)
    }
}
