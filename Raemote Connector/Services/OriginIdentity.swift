import Foundation
import Security

/// Why the loopback HTTPS identity could not be provided.
nonisolated enum OriginIdentityError: LocalizedError {
    case fetchFailed(String)
    case importFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .fetchFailed:
            String(localized: "Couldn’t download the secure-origin certificate. Check your network connection and try again.")
        case .importFailed:
            String(localized: "The downloaded secure-origin certificate couldn’t be read.")
        }
    }
}

/// The loopback TLS identity and the certificate chain that goes with it.
nonisolated struct TLSIdentity: @unchecked Sendable {
    let identity: SecIdentity
    /// Additional certificates (intermediates, leaf excluded) to present in the
    /// TLS handshake, so clients that do not fetch intermediates still verify.
    let intermediates: [SecCertificate]

    /// The `sec_identity_t` Network.framework presents on the TLS listener.
    func makeSecIdentity() -> sec_identity_t? {
        if intermediates.isEmpty {
            return sec_identity_create(identity)
        }
        return sec_identity_create_with_certificates(identity, intermediates as CFArray)
    }
}

/// Provides the `TLSIdentity` for the loopback TLS listener: the publicly
/// trusted wildcard certificate for `*.r.pulsealkaid.com` (plus its key and
/// chain).
///
/// The bundle is published at ``OriginDomain/certificateBaseURL`` as a PKCS#12
/// file with the fixed, public passphrase ``pkcs12Passphrase``. The key is
/// intentionally not a secret: the wildcard namespace only resolves to
/// loopback, so possessing it enables no network man-in-the-middle.
///
/// The file is cached in Application Support and reused immediately; a stale
/// copy (older than 30 days) is refreshed best-effort, falling back to the
/// cached copy when offline.
nonisolated final class OriginIdentity: @unchecked Sendable {
    static let shared = OriginIdentity()
    /// Public passphrase of the published bundle (`identity.p12`).
    static let pkcs12Passphrase = "raemote-loopback"
    private static let maxAge: TimeInterval = 30 * 24 * 60 * 60

    private let cacheDirectory: URL
    private let remoteBaseURL: URL
    private let lock = NSLock()
    private var cached: TLSIdentity?

    init(
        cacheDirectory: URL? = nil,
        remoteBaseURL: URL = OriginDomain.certificateBaseURL
    ) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.cacheDirectory = base.appendingPathComponent("RaemoteOrigin", isDirectory: true)
        }
        self.remoteBaseURL = remoteBaseURL
    }

    /// The cached identity if one was already loaded this launch.
    func cachedIdentity() -> TLSIdentity? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    /// The identity for the loopback listener, loading the cached bundle or
    /// downloading it when missing/stale.
    func identity() async throws -> TLSIdentity {
        if let existing = cachedIdentity() {
            return existing
        }
        let cacheFile = cacheDirectory.appendingPathComponent("identity.p12")
        let cachedOnDisk = Self.readIdentity(from: cacheFile)
        if let identity = cachedOnDisk, Self.isFresh(cacheFile, maxAge: Self.maxAge) {
            store(identity)
            return identity
        }
        do {
            let identity = try await download(to: cacheFile)
            store(identity)
            return identity
        } catch {
            if let identity = cachedOnDisk {
                store(identity)
                return identity
            }
            throw error
        }
    }

    private func store(_ identity: TLSIdentity) {
        lock.lock()
        cached = identity
        lock.unlock()
    }

    private func download(to cacheFile: URL) async throws -> TLSIdentity {
        let url = remoteBaseURL.appendingPathComponent("identity.p12")
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw OriginIdentityError.fetchFailed("not an HTTP response")
            }
            guard http.statusCode == 200 else {
                throw OriginIdentityError.fetchFailed("HTTP \(http.statusCode)")
            }
            data = body
        } catch let error as OriginIdentityError {
            throw error
        } catch {
            throw OriginIdentityError.fetchFailed(error.localizedDescription)
        }
        let identity = try Self.importPKCS12(data)
        try? FileManager.default.createDirectory(
            at: cacheDirectory,
            withIntermediateDirectories: true
        )
        try? data.write(to: cacheFile, options: .atomic)
        return identity
    }

    private static func readIdentity(from file: URL) -> TLSIdentity? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? importPKCS12(data)
    }

    private static func isFresh(_ file: URL, maxAge: TimeInterval) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date
        else { return false }
        return Date().timeIntervalSince(modified) < maxAge
    }

    /// Import the PKCS#12 bundle and return its identity plus intermediates.
    static func importPKCS12(_ data: Data) throws -> TLSIdentity {
        var items: CFArray?
        let options = [
            kSecImportExportPassphrase as String: pkcs12Passphrase
        ] as CFDictionary
        let status = SecPKCS12Import(data as CFData, options, &items)
        guard let entries = items as? [[String: Any]],
              let raw = entries.compactMap({ $0[kSecImportItemIdentity as String] }).first,
              CFGetTypeID(raw as CFTypeRef) == SecIdentityGetTypeID()
        else {
            throw OriginIdentityError.importFailed(status)
        }
        // swiftlint:disable:next force_cast
        let identity = raw as! SecIdentity
        let chain = (entries.first?[kSecImportItemCertChain as String] as? [SecCertificate]) ?? []
        var leaf: SecCertificate?
        SecIdentityCopyCertificate(identity, &leaf)
        let leafData = leaf.map { SecCertificateCopyData($0) as Data }
        let intermediates = chain.filter { cert in
            let data = SecCertificateCopyData(cert) as Data
            return data != leafData
        }
        return TLSIdentity(identity: identity, intermediates: intermediates)
    }
}
