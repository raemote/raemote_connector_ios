import Testing
import Foundation
import Security
@testable import Raemote_Connector

/// Test-only self-signed certificate for *.r.pulsealkaid.com as PKCS#12,
/// passphrase "raemote-loopback". Never shipped in the app.
enum TestOriginFixture {
    static let p12Base64 = """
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
"""

    static var pkcs12Data: Data {
        Data(base64Encoded: p12Base64.replacingOccurrences(of: "\n", with: ""))!
    }

    static func identity() throws -> TLSIdentity {
        try OriginIdentity.importPKCS12(pkcs12Data)
    }
}

struct OriginIdentityTests {
    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OriginIdentityTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func importsThePublishedPKCS12Shape() throws {
        let identity = try TestOriginFixture.identity()
        #expect(CFGetTypeID(identity.identity) == SecIdentityGetTypeID())
        #expect(identity.makeSecIdentity() != nil)
    }

    @Test func rejectsGarbageWithoutThrowingAnUnhandledError() {
        #expect(throws: OriginIdentityError.self) {
            try OriginIdentity.importPKCS12(Data("not a p12".utf8))
        }
    }

    @Test func usesAFreshCachedBundleWithoutTouchingTheNetwork() async throws {
        let dir = tempDir()
        try TestOriginFixture.pkcs12Data.write(to: dir.appendingPathComponent("identity.p12"))
        let identityStore = OriginIdentity(
            cacheDirectory: dir,
            remoteBaseURL: URL(string: "https://127.0.0.1:9/unreachable")!
        )
        let identity = try await identityStore.identity()
        #expect(CFGetTypeID(identity.identity) == SecIdentityGetTypeID())
        #expect(identityStore.cachedIdentity() != nil)
    }

    @Test func fallsBackToAStaleCachedBundleWhenOffline() async throws {
        let dir = tempDir()
        let file = dir.appendingPathComponent("identity.p12")
        try TestOriginFixture.pkcs12Data.write(to: file)
        let old = Date().addingTimeInterval(-60 * 24 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        let identityStore = OriginIdentity(
            cacheDirectory: dir,
            remoteBaseURL: URL(string: "https://127.0.0.1:9/unreachable")!
        )
        let identity = try await identityStore.identity()
        #expect(CFGetTypeID(identity.identity) == SecIdentityGetTypeID())
        #expect(identityStore.cachedIdentity() != nil)
    }

    @Test func reportsAFetchFailureWhenNothingIsCached() async {
        let dir = tempDir()
        let identityStore = OriginIdentity(
            cacheDirectory: dir,
            remoteBaseURL: URL(string: "https://127.0.0.1:9/unreachable")!
        )
        do {
            _ = try await identityStore.identity()
            Issue.record("expected a fetch failure")
        } catch let error as OriginIdentityError {
            if case .fetchFailed = error {} else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }
}
