import Foundation

nonisolated struct RaemoteEntitlementError: LocalizedError, Equatable, Sendable {
    let status: Int?
    let code: String
    let message: String

    var errorDescription: String? {
        if let status {
            return String(format: String(localized: "%@ (entitlement HTTP %lld, %@)"), message, status, code)
        }
        return message
    }
}

nonisolated struct RaemoteServerCredential: Decodable, Sendable {
    let serverId: String
    let node: String
    let serverToken: String
    let rotated: Bool

    private enum CodingKeys: String, CodingKey {
        case serverId = "server_id"
        case node
        case serverToken = "server_token"
        case rotated
    }
}

nonisolated struct RaemotePlanLimits: Decodable, Equatable, Sendable {
    let pushPerDay: Int
    let devices: Int
    let servers: Int

    private enum CodingKeys: String, CodingKey {
        case pushPerDay = "push_per_day"
        case devices, servers
    }
}

nonisolated struct RaemotePlanPolicy: Decodable, Equatable, Sendable {
    let version: Int
    let plans: [String: RaemotePlanLimits]

    var freeLimits: RaemotePlanLimits? { plans["free"] }
    var proLimits: RaemotePlanLimits? { plans["pro"] ?? plans["premium"] }
}

nonisolated struct RaemoteEntitlement: Decodable, Equatable, Sendable {
    let accountId: String
    let plan: String
    let status: String
    let validUntil: Int64?
    let limits: RaemotePlanLimits?

    private enum CodingKeys: String, CodingKey {
        case accountId = "account_id"
        case plan, status
        case validUntil = "valid_until"
        case limits
    }

    var isPro: Bool { plan == "pro" && (status == "active" || status == "grace") }
}

nonisolated struct RaemoteEnrollmentProof: Codable, Sendable {
    let node: String
    let timestamp: UInt64
    let nonce: String
    let signature: String
}

/// HTTPS client for the private entitlement service. It owns anonymous
/// accounts, purchase verification, and server-credential issuance. The push
/// relay is a separate data plane and never sees notification content.
nonisolated final class RaemoteEntitlementClient: @unchecked Sendable {
    private let baseURL: URL
    private let session: URLSession

    init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    static func configured() throws -> RaemoteEntitlementClient {
        guard let url = RaemotePushConfiguration.entitlementURL else {
            throw RaemoteEntitlementError(
                status: nil,
                code: "entitlement_not_configured",
                message: String(localized: "This build has no Raemote entitlement URL configured.")
            )
        }
        return RaemoteEntitlementClient(baseURL: url)
    }

    func createAccount(_ account: RaemotePushAccount) async throws {
        struct Body: Encodable {
            let accountId: String
            let verifier: String
            enum CodingKeys: String, CodingKey {
                case accountId = "account_id"
                case verifier
            }
        }
        _ = try await request(
            method: "POST",
            path: "/v1/accounts",
            bearer: nil,
            body: try JSONEncoder().encode(Body(
                accountId: account.accountIdString,
                verifier: account.verifier
            ))
        )
    }

    func issueServerCredential(
        account: RaemotePushAccount,
        proof: RaemoteEnrollmentProof,
        rotate: Bool
    ) async throws -> RaemoteServerCredential {
        struct Body: Encodable {
            let rotate: Bool
            let timestamp: UInt64
            let nonce: String
            let signature: String
        }
        let body = try JSONEncoder().encode(Body(
            rotate: rotate,
            timestamp: proof.timestamp,
            nonce: proof.nonce,
            signature: proof.signature
        ))
        let data = try await request(
            method: "POST",
            path: "/v1/accounts/\(account.accountIdString)/servers/\(proof.node)/credential",
            bearer: account.verifier,
            body: body
        )
        return try JSONDecoder().decode(RaemoteServerCredential.self, from: data)
    }

    func verifyPurchase(
        account: RaemotePushAccount,
        signedTransaction: String
    ) async throws -> RaemoteEntitlement {
        struct Body: Encodable {
            let signedTransaction: String
            enum CodingKeys: String, CodingKey { case signedTransaction = "signed_transaction" }
        }
        let data = try await request(
            method: "POST",
            path: "/v1/accounts/\(account.accountIdString)/purchase",
            bearer: account.verifier,
            body: try JSONEncoder().encode(Body(signedTransaction: signedTransaction))
        )
        return try JSONDecoder().decode(RaemoteEntitlement.self, from: data)
    }

    func fetchPlanPolicy() async throws -> RaemotePlanPolicy {
        let data = try await request(method: "GET", path: "/v1/plans", bearer: nil, body: nil)
        return try JSONDecoder().decode(RaemotePlanPolicy.self, from: data)
    }

    func deleteAccount(_ account: RaemotePushAccount) async throws {
        _ = try await request(
            method: "DELETE",
            path: "/v1/accounts/\(account.accountIdString)",
            bearer: account.verifier,
            body: nil
        )
    }

    func health() async throws {
        _ = try await request(method: "GET", path: "/healthz", bearer: nil, body: nil)
    }

    private func request(
        method: String,
        path: String,
        bearer: String?,
        body: Data?
    ) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw RaemoteEntitlementError(status: nil, code: "invalid_url", message: String(localized: "Invalid entitlement URL."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw RaemoteEntitlementError(
                status: nil,
                code: "entitlement_unreachable",
                message: String(format: String(localized: "Could not reach the Raemote entitlement service: %@"), error.localizedDescription)
            )
        }
        guard let http = response as? HTTPURLResponse else {
            throw RaemoteEntitlementError(
                status: nil,
                code: "invalid_response",
                message: String(localized: "The entitlement service returned no HTTP response.")
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            struct ErrorBody: Decodable {
                let error: String?
                let message: String?
            }
            let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw RaemoteEntitlementError(
                status: http.statusCode,
                code: parsed?.error ?? "entitlement_error",
                message: parsed?.message ?? String(localized: "The entitlement service rejected the request.")
            )
        }
        return data
    }
}
