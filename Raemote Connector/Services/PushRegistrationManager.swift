import Foundation
import UIKit
import UserNotifications

nonisolated enum RaemotePushRegistrationError: LocalizedError {
    case permissionDenied
    case permissionNotDetermined
    case apnsTokenUnavailable(String?)
    case entitlementUnavailable(String)
    case serverRejected(String)
    case credentialFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return String(localized: "Notifications are off for Raemote. Turn them on in iOS Settings to receive server notifications.")
        case .permissionNotDetermined:
            return String(localized: "Notification permission has not been granted yet.")
        case .apnsTokenUnavailable(let detail):
            let base = String(localized: "Could not get an APNs token from iOS.")
            return detail.map { "\(base) \($0)" } ?? base
        case .entitlementUnavailable(let detail):
            return String(format: String(localized: "Could not reach the Raemote entitlement service: %@"), detail)
        case .serverRejected(let detail):
            return String(format: String(localized: "The server rejected push registration: %@"), detail)
        case .credentialFailed(let detail):
            return String(format: String(localized: "Could not install the server push credential: %@"), detail)
        }
    }
}

/// Today's notification quota as reported by the relay through the server's
/// `GET /_hub/push/usage` route. The quota is account-wide, so any
/// push-enabled paired server answers the same numbers.
nonisolated struct PushUsage: Decodable, Equatable, Sendable {
    let day: String
    let used: Int
    let limit: Int
    let remaining: Int
    let resetAt: Int64
    let plan: String?

    private enum CodingKeys: String, CodingKey {
        case day, used, limit, remaining, plan
        case resetAt = "reset_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        day = try container.decodeIfPresent(String.self, forKey: .day) ?? ""
        used = try container.decode(Int.self, forKey: .used)
        limit = try container.decode(Int.self, forKey: .limit)
        remaining = try container.decode(Int.self, forKey: .remaining)
        resetAt = try container.decode(Int64.self, forKey: .resetAt)
        plan = try container.decodeIfPresent(String.self, forKey: .plan)
    }

    var resetDate: Date { Date(timeIntervalSince1970: TimeInterval(resetAt)) }
}

/// Coordinates permission, the APNs token, the anonymous relay account, and
/// per-server registration over the authenticated iroh connection.
///
/// The APNs token is never logged or persisted. The server receives it once,
/// forwards it to the relay, then discards it and keeps only the relay device
/// id plus the notification key.
@MainActor
@Observable
final class PushRegistrationManager {
    static let shared = PushRegistrationManager()

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var apnsTokenAvailable = false
    private(set) var busyNodes: Set<String> = []
    private(set) var lastError: String?
    /// Observable mirror of the App Group's enabled-node set. Views read this
    /// through `isPushEnabled` so a server's On/Off row updates as soon as the
    /// toggle finishes (the App Group store itself is not observable).
    private(set) var enabledNodeIds: Set<String> = []

    private var apnsToken: String?
    private var servers: [String: Server] = [:]
    private weak var irohService: IrohService?
    private let keyStore: RaemotePushKeyStore
    private let shared: RaemotePushSharedStore

    init(
        keyStore: RaemotePushKeyStore = .shared,
        shared: RaemotePushSharedStore = .shared
    ) {
        self.keyStore = keyStore
        self.shared = shared
        self.enabledNodeIds = shared.enabledNodes()
    }

    func configure(irohService: IrohService) {
        self.irohService = irohService
    }

    func bootstrap() async {
        await refreshAuthorizationStatus()
    }

    /// Re-read permission and the App Group's enabled-node set. Called at
    /// launch and whenever the app returns to the foreground, so granting
    /// permission in iOS Settings and returning updates the UI immediately.
    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            UIApplication.shared.registerForRemoteNotifications()
        }
        syncEnabledNodesFromSharedStore()
    }

    /// Keep the observable mirror in step after any mutation of the App Group
    /// store that happened outside this manager (for example account deletion).
    func syncEnabledNodesFromSharedStore() {
        let latest = shared.enabledNodes()
        if latest != enabledNodeIds {
            enabledNodeIds = latest
        }
    }

    /// Update the known server list and mirror the paired set into the App
    /// Group so the NSE can fail closed after a server is deleted.
    func serversDidChange(_ servers: [Server]) {
        self.servers = Dictionary(uniqueKeysWithValues: servers.map { ($0.nodeId, $0) })
        shared.setPairedNodes(servers.map(\.nodeId))
        syncEnabledNodesFromSharedStore()
        if authorizationStatus == .authorized || authorizationStatus == .provisional {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func serverRemoved(nodeId: String) {
        shared.setPushEnabled(false, nodeId: nodeId)
        syncEnabledNodesFromSharedStore()
        servers[nodeId] = nil
        NotificationHistoryStore.shared.removeAll(nodeId: nodeId)
        try? keyStore.remove(nodeId: nodeId)
        guard let irohService else { return }
        Task {
            _ = try? await irohService.httpRequest(
                method: "DELETE",
                path: "/_hub/push",
                nodeId: nodeId
            )
        }
    }

    func isPushEnabled(nodeId: String) -> Bool {
        enabledNodeIds.contains(nodeId.lowercased())
    }

    func isBusy(nodeId: String) -> Bool {
        busyNodes.contains(nodeId)
    }

    /// Enable or disable one server. Enabling requests notification permission
    /// at this moment (not on app launch), gets an APNs token, creates the
    /// per-server key, installs a server credential when the relay is a real
    /// HTTPS service, then registers the token through the server.
    func setPushEnabled(_ enabled: Bool, for server: Server) async throws {
        guard !busyNodes.contains(server.nodeId) else { return }
        busyNodes.insert(server.nodeId)
        defer { busyNodes.remove(server.nodeId) }
        lastError = nil
        do {
            if enabled {
                try await enable(server)
            } else {
                await disable(server)
            }
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    func sendTest(to server: Server) async throws {
        guard let irohService else {
            throw RaemotePushRegistrationError.serverRejected(String(localized: "the app is not connected to its iroh service"))
        }
        let (status, body) = try await irohService.httpRequest(
            method: "POST",
            path: "/_hub/push/test",
            nodeId: server.nodeId
        )
        guard status == 200 else {
            throw RaemotePushRegistrationError.serverRejected(Self.errorText(body, status: status))
        }
    }

    /// Any paired server with notifications turned on; used to read the
    /// account-wide quota through the server.
    func firstPushEnabledServer() -> Server? {
        enabledNodeIds
            .compactMap { servers[$0] }
            .sorted { $0.displayName < $1.displayName }
            .first
    }

    func fetchUsage(for server: Server) async throws -> PushUsage {
        guard let irohService else {
            throw RaemotePushRegistrationError.serverRejected(String(localized: "the app is not connected to its iroh service"))
        }
        let (status, body) = try await irohService.httpRequest(
            method: "GET",
            path: "/_hub/push/usage",
            nodeId: server.nodeId
        )
        guard status == 200 else {
            throw RaemotePushRegistrationError.serverRejected(Self.errorText(body, status: status))
        }
        do {
            return try JSONDecoder().decode(PushUsage.self, from: body)
        } catch {
            throw RaemotePushRegistrationError.serverRejected(String(localized: "the server returned an unreadable usage report"))
        }
    }

    /// Called by the app delegate when APNs returns a token.
    func didRegister(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        apnsToken = token
        apnsTokenAvailable = true
        lastError = nil
        Task { await flushEnabledServers() }
    }

    func didFailToRegister(_ error: Error) {
        lastError = RaemotePushRegistrationError
            .apnsTokenUnavailable(error.localizedDescription)
            .localizedDescription
    }

    private func enable(_ server: Server) async throws {
        let token = try await requestToken()
        if !RaemotePushConfiguration.isLoopbackEntitlement {
            try await installServerCredential(server)
        }
        let key = try keyStore.ensureKey(nodeId: server.nodeId)
        try await register(server, token: token, key: key)
        shared.setPushEnabled(true, nodeId: server.nodeId)
        syncEnabledNodesFromSharedStore()
    }

    private func disable(_ server: Server) async {
        // The App Group fence comes first: even if the server is offline and
        // the DELETE cannot run, the NSE will stop exposing targets now.
        shared.setPushEnabled(false, nodeId: server.nodeId)
        syncEnabledNodesFromSharedStore()
        guard let irohService else { return }
        if let (status, body) = try? await irohService.httpRequest(
            method: "DELETE",
            path: "/_hub/push",
            nodeId: server.nodeId
        ), status != 200 {
            lastError = Self.errorText(body, status: status)
        }
        try? keyStore.remove(nodeId: server.nodeId)
    }

    private func requestToken() async throws -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            let granted = try await center.requestAuthorization(options: [.alert, .badge, .sound])
            guard granted else {
                authorizationStatus = .denied
                throw RaemotePushRegistrationError.permissionDenied
            }
            authorizationStatus = .authorized
        case .denied:
            authorizationStatus = .denied
            throw RaemotePushRegistrationError.permissionDenied
        case .authorized, .provisional, .ephemeral:
            authorizationStatus = settings.authorizationStatus
        @unknown default:
            throw RaemotePushRegistrationError.permissionNotDetermined
        }

        if let apnsToken { return apnsToken }
        UIApplication.shared.registerForRemoteNotifications()
        for _ in 0..<200 {
            if let apnsToken { return apnsToken }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw RaemotePushRegistrationError.apnsTokenUnavailable(lastError)
    }

    private func installServerCredential(_ server: Server) async throws {
        guard let irohService else { throw RaemotePushRegistrationError.credentialFailed(String(localized: "no iroh service")) }
        let entitlement: RaemoteEntitlementClient
        do {
            entitlement = try RaemoteEntitlementClient.configured()
        } catch {
            throw RaemotePushRegistrationError.entitlementUnavailable(error.localizedDescription)
        }
        let account = try RaemotePushAccountStore.loadOrCreate()
        try await entitlement.createAccount(account)

        let (proofStatus, proofBody) = try await irohService.httpRequest(
            method: "POST",
            path: "/_hub/push/enroll",
            nodeId: server.nodeId
        )
        guard proofStatus == 200 else {
            throw RaemotePushRegistrationError.credentialFailed(Self.errorText(proofBody, status: proofStatus))
        }
        let proof: RaemoteEnrollmentProof
        do {
            proof = try JSONDecoder().decode(RaemoteEnrollmentProof.self, from: proofBody)
        } catch {
            throw RaemotePushRegistrationError.credentialFailed(String(localized: "the server returned an unreadable enrollment proof"))
        }

        let credential: RaemoteServerCredential
        do {
            // Rotating is idempotent for a new server and gives a re-paired
            // phone a fresh token instead of failing with
            // `server_already_enrolled`.
            credential = try await entitlement.issueServerCredential(
                account: account,
                proof: proof,
                rotate: true
            )
        } catch let error as RaemoteEntitlementError {
            if error.code == "node_already_enrolled" {
                throw RaemotePushRegistrationError.credentialFailed(
                    String(localized: "this server is already linked to a different Raemote account")
                )
            }
            throw RaemotePushRegistrationError.entitlementUnavailable(error.localizedDescription)
        }

        struct InstallBody: Encodable {
            let serverId: String
            let serverToken: String
            let relayUrl: String
            enum CodingKeys: String, CodingKey {
                case serverId = "server_id"
                case serverToken = "server_token"
                case relayUrl = "relay_url"
            }
        }
        guard let relayURL = RaemotePushConfiguration.relayURLString else {
            throw RaemotePushRegistrationError.credentialFailed(String(localized: "this build has no push relay URL configured"))
        }
        let body = try JSONEncoder().encode(InstallBody(
            serverId: credential.serverId,
            serverToken: credential.serverToken,
            relayUrl: relayURL
        ))
        let (status, response) = try await irohService.httpRequest(
            method: "PUT",
            path: "/_hub/push/credential",
            nodeId: server.nodeId,
            body: body
        )
        guard status == 200 else {
            throw RaemotePushRegistrationError.credentialFailed(Self.errorText(response, status: status))
        }
    }

    private func register(_ server: Server, token: String, key: RaemotePushKey) async throws {
        guard let irohService else { throw RaemotePushRegistrationError.serverRejected(String(localized: "no iroh service")) }
        struct RegisterBody: Encodable {
            let apnsToken: String
            let environment: String
            let topic: String
            let keyId: String
            let key: String
            enum CodingKeys: String, CodingKey {
                case apnsToken = "apns_token"
                case environment, topic
                case keyId = "key_id"
                case key
            }
        }
        let body = try JSONEncoder().encode(RegisterBody(
            apnsToken: token,
            environment: RaemotePushConfiguration.apnsEnvironment,
            topic: RaemotePushConfiguration.topic,
            keyId: key.keyId,
            key: key.key
        ))
        let (status, response) = try await irohService.httpRequest(
            method: "PUT",
            path: "/_hub/push",
            nodeId: server.nodeId,
            body: body
        )
        guard status == 200 else {
            throw RaemotePushRegistrationError.serverRejected(Self.errorText(response, status: status))
        }
    }

    /// Re-register every enabled server after APNs rotates the token. Failures
    /// are per-server and never disable the whole feature; the next foreground
    /// or token callback retries.
    private func flushEnabledServers() async {
        guard let token = apnsToken else { return }
        for nodeId in enabledNodeIds {
            guard let server = servers[nodeId] else { continue }
            guard let key = keyStore.currentKey(nodeId: nodeId) else { continue }
            do {
                try await register(server, token: token, key: key)
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private static func errorText(_ data: Data, status: Int) -> String {
        struct ErrorBody: Decodable {
            let error: String?
            let hint: String?
        }
        if let body = try? JSONDecoder().decode(ErrorBody.self, from: data),
           let error = body.error
        {
            if let hint = body.hint, !hint.isEmpty { return "\(error) — \(hint)" }
            return error
        }
        let text = String(decoding: data, as: UTF8.self)
        return text.isEmpty ? "HTTP \(status)" : text
    }
}
