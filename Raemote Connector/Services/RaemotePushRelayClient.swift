import Foundation

nonisolated struct RaemotePushRelayError: LocalizedError, Equatable, Sendable {
    let status: Int?
    let code: String
    let message: String

    var errorDescription: String? {
        if let status {
            return "\(message) (relay HTTP \(status), \(code))"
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

    var isPremium: Bool { plan == "premium" && (status == "active" || status == "grace") }
}

nonisolated struct RaemoteEnrollmentProof: Codable, Sendable {
    let node: String
    let timestamp: UInt64
    let nonce: String
    let signature: String
}

/// HTTPS client for the invisible account and entitlement service. It never
/// carries notification content; the push relay handles only ciphertext.
nonisolated final class RaemotePushRelayClient: @unchecked Sendable {
    private let baseURL: URL
    private let session: URLSession

    init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    static func configured() throws -> RaemotePushRelayClient {
        guard let url = RaemotePushConfiguration.relayURL else {
            throw RaemotePushRelayError(
                status: nil,
                code: "relay_not_configured",
                message: "This build has no Raemote push relay URL configured."
            )
        }
        return RaemotePushRelayClient(baseURL: url)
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
            throw RaemotePushRelayError(status: nil, code: "invalid_url", message: "Invalid relay URL.")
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
            throw RaemotePushRelayError(
                status: nil,
                code: "relay_unreachable",
                message: "Could not reach the Raemote push relay: \(error.localizedDescription)"
            )
        }
        guard let http = response as? HTTPURLResponse else {
            throw RaemotePushRelayError(status: nil, code: "invalid_response", message: "The relay returned no HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            struct ErrorBody: Decodable {
                let error: String?
                let message: String?
            }
            let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw RaemotePushRelayError(
                status: http.statusCode,
                code: parsed?.error ?? "relay_error",
                message: parsed?.message ?? "The relay rejected the request."
            )
        }
        return data
    }
}
