import Foundation

/// Build-time push configuration. The relay and entitlement URLs are expanded
/// from Info.plist; product ids are shared with App Store Connect and the
/// entitlement service.
nonisolated enum RaemotePushConfiguration {
    static let monthlyProductID = "com.raemote.pro.monthly"
    static let productIDs = [monthlyProductID]

    private static func serviceURL(infoKey: String) -> URL? {
        let raw = (Bundle.main.object(forInfoDictionaryKey: infoKey) as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains("$("), let url = URL(string: raw) else { return nil }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        if scheme == "http" {
            guard let host = url.host?.lowercased(),
                  host == "127.0.0.1" || host == "::1" || host == "localhost"
            else { return nil }
        }
        return url
    }

    static var relayURL: URL? {
        serviceURL(infoKey: "RaemotePushRelayURL")
    }

    static var entitlementURL: URL? {
        serviceURL(infoKey: "RaemoteEntitlementURL")
    }

    static var relayURLString: String? {
        normalizedString(for: relayURL)
    }

    static var entitlementURLString: String? {
        normalizedString(for: entitlementURL)
    }

    private static func normalizedString(for url: URL?) -> String? {
        guard let url else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = ""
        components?.query = nil
        components?.fragment = nil
        return components?.string?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static var isLoopbackEntitlement: Bool {
        guard let host = entitlementURL?.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "::1" || host == "localhost"
    }

    /// Debug builds use the development APNs host; Release/TestFlight/App Store
    /// use production. The value is also written into the app entitlement.
    static var apnsEnvironment: String {
        if let value = Bundle.main.object(forInfoDictionaryKey: "RaemoteAPSEnvironment") as? String,
           value == "development" || value == "production"
        {
            return value
        }
#if DEBUG
        return "development"
#else
        return "production"
#endif
    }

    static var topic: String {
        Bundle.main.bundleIdentifier ?? "top.raemote.connector"
    }
}

nonisolated struct RaemotePushAccount: Codable, Equatable, Sendable {
    let accountId: UUID
    /// 32 random bytes, base64url without padding. Never sent to the push
    /// relay; this is the account-level bearer credential.
    let verifier: String

    var accountIdString: String { accountId.uuidString.lowercased() }
}

nonisolated enum RaemotePushAccountStoreError: LocalizedError {
    case keychain
    case malformed

    var errorDescription: String? {
        switch self {
        case .keychain: return String(localized: "Could not read or save the Raemote account in the Keychain.")
        case .malformed: return String(localized: "The saved Raemote account is unreadable.")
        }
    }
}

/// The invisible account used only for purchases and server credentials. It is
/// separate from the iroh/SSH identities and is synced through iCloud Keychain
/// so the same Apple ID's iPhone/iPad share one account (subscription purchase,
/// device and server limits). Family members with their own Apple ID have their own
/// account and can still enroll the same server. If iCloud Keychain is
/// unavailable, the store falls back to a device-only item.
nonisolated enum RaemotePushAccountStore {
    static let service = "raemote.push.account"
    static let account = "anonymous"

    private static func decode(_ data: Data?) -> RaemotePushAccount? {
        guard let data,
              let saved = try? JSONDecoder().decode(RaemotePushAccount.self, from: data),
              RaemotePushCrypto.decodeBase64URL(saved.verifier)?.count == 32
        else { return nil }
        return saved
    }

    private static func loadSynchronizable() -> RaemotePushAccount? {
        decode(KeychainSecretStore.load(service: service, account: Self.account, synchronizable: true))
    }

    private static func loadDeviceOnly() -> RaemotePushAccount? {
        decode(KeychainSecretStore.load(service: service, account: Self.account))
    }

    static func load() -> RaemotePushAccount? {
        loadSynchronizable() ?? loadDeviceOnly()
    }

    static func loadOrCreate() throws -> RaemotePushAccount {
        if let synced = loadSynchronizable() {
            // Drop an older device-only copy so there is a single source.
            _ = KeychainSecretStore.delete(service: service, account: Self.account)
            return synced
        }
        if let legacy = loadDeviceOnly() {
            // Publish the existing account to iCloud Keychain so other devices
            // signed into the same Apple ID join it instead of creating a
            // separate account. Keep working locally if sync is unavailable.
            if let data = try? JSONEncoder().encode(legacy),
               KeychainSecretStore.save(
                   data,
                   service: service,
                   account: Self.account,
                   synchronizable: true
               )
            {
                _ = KeychainSecretStore.delete(service: service, account: Self.account)
            }
            return legacy
        }
        let created = RaemotePushAccount(
            accountId: UUID(),
            verifier: RaemotePushCrypto.randomBase64URL(byteCount: 32)
        )
        try save(created)
        return created
    }

    static func save(_ account: RaemotePushAccount) throws {
        let data = try JSONEncoder().encode(account)
        if KeychainSecretStore.save(
            data,
            service: service,
            account: Self.account,
            synchronizable: true
        ) {
            _ = KeychainSecretStore.delete(service: service, account: Self.account)
            return
        }
        guard KeychainSecretStore.save(data, service: service, account: Self.account) else {
            throw RaemotePushAccountStoreError.keychain
        }
    }

    static func delete() {
        _ = KeychainSecretStore.delete(service: service, account: Self.account, synchronizable: true)
        _ = KeychainSecretStore.delete(service: service, account: Self.account)
    }
}
