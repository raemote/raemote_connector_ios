import Foundation

/// Build-time push configuration. The relay and entitlement URLs are expanded
/// from Info.plist; product ids are shared with App Store Connect and the
/// entitlement service.
nonisolated enum RaemotePushConfiguration {
    static let monthlyProductID = "com.raemote.pro.monthly"
    static let yearlyProductID = "com.raemote.pro.yearly"
    static let productIDs = [monthlyProductID, yearlyProductID]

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
        case .keychain: return "Could not read or save the Raemote account in the Keychain."
        case .malformed: return "The saved Raemote account is unreadable."
        }
    }
}

/// The invisible account used only for purchases and server credentials. It is
/// separate from the iroh/SSH identities and stays in this device's Keychain.
nonisolated enum RaemotePushAccountStore {
    static let service = "raemote.push.account"
    static let account = "anonymous"

    static func load() -> RaemotePushAccount? {
        guard let data = KeychainSecretStore.load(service: service, account: account),
              let saved = try? JSONDecoder().decode(RaemotePushAccount.self, from: data),
              RaemotePushCrypto.decodeBase64URL(saved.verifier)?.count == 32
        else { return nil }
        return saved
    }

    static func loadOrCreate() throws -> RaemotePushAccount {
        if let existing = load() { return existing }
        let account = RaemotePushAccount(
            accountId: UUID(),
            verifier: RaemotePushCrypto.randomBase64URL(byteCount: 32)
        )
        try save(account)
        return account
    }

    static func save(_ account: RaemotePushAccount) throws {
        let data = try JSONEncoder().encode(account)
        guard KeychainSecretStore.save(data, service: service, account: Self.account) else {
            throw RaemotePushAccountStoreError.keychain
        }
    }

    static func delete() {
        _ = KeychainSecretStore.delete(service: service, account: account)
    }
}
