import Foundation
import NIOSSH
import UIKit

/// Live SSH sessions, keyed by `nodeId/sessionId` (the NodeId-isolation rule).
///
/// The store is a process-lifetime cache, not a history: leaving a session
/// screen (back) hides its terminal surface but keeps the shell alive, so
/// switching to a web app or another server and coming back resumes where you
/// left off. The sessions live only while the app is in the foreground: the
/// app going to the background (including lock screen) closes them all, and
/// `RecentSSHStore` remembers only the destinations to reconnect to. Several
/// servers — and several shells on one server — can stay live simultaneously.
@MainActor
@Observable
final class SSHSessionStore {
    /// Sessions live as long as the process, so one store serves the whole app.
    static let shared = SSHSessionStore()

    private(set) var sessions: [SSHSessionKey: SSHSession] = [:]
    /// Live tmux control-mode sessions, keyed the same way and governed by the
    /// same lifecycle rules (foreground-only, per-server cleanup).
    private(set) var tmuxSessions: [SSHSessionKey: TmuxSession] = [:]
    /// When each session was last brought to the screen, so a server with
    /// more than one live shell resumes the one the user was just using.
    private var lastOpened: [SSHSessionKey: Date] = [:]

    /// A live session the UI can resume, whichever kind it is.
    enum LiveSession: Equatable {
        case shell(SSHSessionKey)
        case tmux(SSHSessionKey)

        var key: SSHSessionKey {
            switch self {
            case .shell(let key), .tmux(let key): return key
            }
        }
    }

    /// One session's selection inputs, separated from the live objects so the
    /// resume rule is unit-testable without opening a real SSH transport.
    nonisolated struct ResumeCandidate: Sendable {
        let key: SSHSessionKey
        let username: String
        let isLive: Bool
    }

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
        do {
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
                    Task { @MainActor in
                        self?.sessions[key] = nil
                        self?.lastOpened[key] = nil
                    }
                }
            )
            // A login started just as the app left the foreground must not
            // survive as a hidden background shell.
            guard UIApplication.shared.applicationState != .background else {
                session.end()
                throw SSHClientError.closed(String(localized: "The app left the foreground before the SSH session started."))
            }
            sessions[key] = session
            lastOpened[key] = .now
            return key
        } catch {
            // A failed handshake must not leave its dedicated iroh connection
            // open (or the next attempt lands behind a dead stream).
            stream.close()
            throw error
        }
    }

    /// Login a tmux control-mode session for this server. `tmuxSessionName`
    /// selects the server-side tmux session to attach to (or create).
    func openTmux(
        nodeId: String,
        displayName: String,
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        tmuxSessionName: String,
        irohService: IrohService
    ) async throws -> SSHSessionKey {
        let method = privateKey == nil ? "password" : "public key"
        ConnectionLog.shared.append(
            "SSH login: username=\(username), auth=\(method), tmux=\(tmuxSessionName)",
            nodeId: nodeId
        )
        let key = SSHSessionKey(nodeId: nodeId)
        let stream = try await irohService.openSSHStream(nodeId: nodeId)
        do {
            let session = try await TmuxSession(
                key: key,
                username: username,
                password: password,
                privateKey: privateKey,
                displayName: displayName,
                tmuxSessionName: tmuxSessionName,
                stream: stream,
                onFinished: { [weak self] key in
                    Task { @MainActor in
                        self?.tmuxSessions[key] = nil
                        self?.lastOpened[key] = nil
                    }
                }
            )
            guard UIApplication.shared.applicationState != .background else {
                session.end()
                throw SSHClientError.closed(String(localized: "The app left the foreground before the SSH session started."))
            }
            tmuxSessions[key] = session
            lastOpened[key] = .now
            return key
        } catch {
            stream.close()
            throw error
        }
    }

    /// Pick the session to resume: same server (NodeId-isolation), optional
    /// username match, live only, most recently brought to the screen.
    nonisolated static func selectSession(
        from candidates: [ResumeCandidate],
        lastOpened: [SSHSessionKey: Date],
        nodeId: String,
        username: String?
    ) -> SSHSessionKey? {
        candidates
            .filter { candidate in
                guard candidate.key.nodeId == nodeId, candidate.isLive else { return false }
                if let username, candidate.username != username { return false }
                return true
            }
            .max { lhs, rhs in
                (lastOpened[lhs.key] ?? .distantPast) < (lastOpened[rhs.key] ?? .distantPast)
            }?
            .key
    }

    /// The live hidden session to bring back for this server (optionally only
    /// for a specific username), or `nil` when a new login is needed. Both
    /// plain shells and tmux sessions are candidates; the most recently
    /// opened one wins.
    func liveSessionRoute(nodeId: String, username: String? = nil) -> LiveSession? {
        var best: (key: SSHSessionKey, kind: LiveSession, date: Date)?
        for (key, session) in sessions
        where session.isLive && key.nodeId == nodeId && (username == nil || session.username == username) {
            let date = lastOpened[key] ?? .distantPast
            if best == nil || date > best!.date {
                best = (key, .shell(key), date)
            }
        }
        for (key, session) in tmuxSessions
        where session.isLive && key.nodeId == nodeId && (username == nil || session.username == username) {
            let date = lastOpened[key] ?? .distantPast
            if best == nil || date > best!.date {
                best = (key, .tmux(key), date)
            }
        }
        return best?.kind
    }

    /// Mark `key` as the most recently brought-to-screen session.
    func markOpened(_ key: SSHSessionKey) {
        guard sessions[key] != nil || tmuxSessions[key] != nil else { return }
        lastOpened[key] = .now
    }

    /// Drop sessions that have already failed or closed (they stay in the
    /// store while on screen so the user can read the reason, but a hidden
    /// dead session must not block a fresh login).
    func discardFinished(nodeId: String) {
        let finishedShells = sessions.compactMap { (key, session) -> SSHSessionKey? in
            key.nodeId == nodeId && !session.isLive ? key : nil
        }
        for key in finishedShells { close(key) }
        let finishedTmux = tmuxSessions.compactMap { (key, session) -> SSHSessionKey? in
            key.nodeId == nodeId && !session.isLive ? key : nil
        }
        for key in finishedTmux { close(key) }
    }

    func close(_ key: SSHSessionKey) {
        sessions[key]?.end()
        sessions[key] = nil
        tmuxSessions[key]?.end()
        tmuxSessions[key] = nil
        lastOpened[key] = nil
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
        for session in tmuxSessions.values {
            session.applyFontSettings(settings)
        }
    }

    func closeAll(nodeId: String) {
        for key in sessions.keys.filter({ $0.nodeId == nodeId }) {
            sessions[key]?.end()
            sessions[key] = nil
            lastOpened[key] = nil
        }
        for key in tmuxSessions.keys.filter({ $0.nodeId == nodeId }) {
            tmuxSessions[key]?.end()
            tmuxSessions[key] = nil
            lastOpened[key] = nil
        }
    }

    func closeAll() {
        for key in Array(sessions.keys) {
            sessions[key]?.end()
        }
        for key in Array(tmuxSessions.keys) {
            tmuxSessions[key]?.end()
        }
        sessions.removeAll()
        tmuxSessions.removeAll()
        lastOpened.removeAll()
    }
}
