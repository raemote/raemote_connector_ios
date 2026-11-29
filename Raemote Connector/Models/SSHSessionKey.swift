import Foundation

/// The identity of one SSH session: one server node plus a per-launch session
/// id.
///
/// The node id is **in** the key, never beside the session. That makes two
/// sessions on two servers with the same username genuinely different — the
/// NodeId-isolation rule the rest of the app follows.
nonisolated struct SSHSessionKey: Hashable, Identifiable, Sendable, Codable {
    let nodeId: String
    let sessionId: String

    var id: String { "\(nodeId)/\(sessionId)" }

    init(nodeId: String, sessionId: String = UUID().uuidString) {
        self.nodeId = nodeId
        self.sessionId = sessionId
    }
}
