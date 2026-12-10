import Foundation
import NIOSSH

/// Live SSH sessions, keyed by `nodeId/sessionId` (the NodeId-isolation rule).
///
/// The store is a process-lifetime cache, not a history: leaving a session
/// hides its terminal surface but keeps the shell alive, so switching to a web
/// app or another server and coming back resumes where you left off. The
/// sessions die on app launch — iroh connections are never persisted — and
/// `RecentSSHStore` remembers only the destinations to reconnect to.
@MainActor
@Observable
final class SSHSessionStore {
    /// Sessions live as long as the process, so one store serves the whole app.
    static let shared = SSHSessionStore()

    private(set) var sessions: [SSHSessionKey: SSHSession] = [:]

    func open(
        nodeId: String,
        displayName: String,
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        irohService: IrohService
    ) async throws -> SSHSessionKey {
        let method = privateKey == nil ? "password" : "public key"
        ConnectionLog.shared.append(
            "SSH login: username=\(username), auth=\(method)",
            nodeId: nodeId
        )
        let key = SSHSessionKey(nodeId: nodeId)
        let stream = try await irohService.openSSHStream(nodeId: nodeId)
        let session = try await SSHSession(
            key: key,
            username: username,
            password: password,
            privateKey: privateKey,
            displayName: displayName,
            stream: stream,
            columns: 80,
            rows: 24,
            onFinished: { [weak self] key in
                Task { @MainActor in self?.sessions[key] = nil }
            }
        )
        sessions[key] = session
        return key
    }

    func close(_ key: SSHSessionKey) {
        sessions[key]?.end()
        sessions[key] = nil
    }

    /// Pushes a font choice to every live session.
    ///
    /// The preference is global, so a hidden session (one the user tabbed away
    /// from) must pick it up too — otherwise coming back to it would show the
    /// old font until it was reopened.
    func applyFontSettings(_ settings: TerminalFontSettings) {
        for session in sessions.values {
            session.applyFontSettings(settings)
        }
    }

    func closeAll(nodeId: String) {
        for (key, session) in sessions where key.nodeId == nodeId {
            session.end()
            sessions[key] = nil
        }
    }

    func closeAll() {
        for session in sessions.values {
            session.end()
        }
        sessions.removeAll()
    }
}
