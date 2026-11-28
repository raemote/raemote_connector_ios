import Foundation

/// How a web app is identified everywhere in the app: one server node + one
/// catalog app name.
///
/// Everything app-scoped is keyed by this pair — the loopback proxy port, the
/// stored launch path, the cached icon, a Recent row — so two servers can run an
/// identically-named app without ever sharing state (the NodeId-isolation
/// rule). It is also the navigation destination (`Route.app(_:)`), which is
/// what makes an app screen self-describing: it knows which app it shows
/// without asking a manager.
nonisolated struct AppKey: Hashable, Identifiable, Sendable {
    let nodeId: String
    let app: String

    var id: String { "\(nodeId)/\(app)" }
}
