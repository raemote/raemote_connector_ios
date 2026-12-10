import Foundation

/// A parsed `raemote://open?node=…&app=…&path=…` or
/// `raemote://ssh?node=…&user=…` deep link.
///
/// The `raemote` scheme is registered in `Info.plist` (`CFBundleURLTypes`), so
/// iOS launches this app for a matching URL; `ContentView` handles it via
/// `.onOpenURL`.
struct DeepLink: Equatable {
    enum Kind: Equatable {
        case app
        case ssh
    }

    let kind: Kind
    /// The server (node id) the link points at.
    let nodeId: String?
    /// The catalog app name within that server.
    let appName: String?
    /// A path within the app.
    let path: String?
    /// The SSH username, when this is an SSH link.
    let username: String?

    /// Build the canonical `raemote://open` URL this parser accepts (kept in
    /// one place so the produced shape and the round-trip test can't drift).
    static func openURL(nodeId: String, appName: String, path: String) -> URL {
        var components = URLComponents()
        components.scheme = "raemote"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "node", value: nodeId),
            URLQueryItem(name: "app", value: appName),
            URLQueryItem(name: "path", value: path.isEmpty ? "/" : path),
        ]
        return components.url ?? URL(string: "raemote://open")!
    }

    static func sshURL(nodeId: String, username: String?) -> URL {
        var components = URLComponents()
        components.scheme = "raemote"
        components.host = "ssh"
        var items = [URLQueryItem(name: "node", value: nodeId)]
        if let username, !username.isEmpty {
            items.append(URLQueryItem(name: "user", value: username))
        }
        components.queryItems = items
        return components.url ?? URL(string: "raemote://ssh")!
    }

    /// Parse a `raemote://` URL; returns `nil` for unrelated or empty URLs.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "raemote" else { return nil }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            guard let raw = items.first(where: { $0.name == name })?.value, !raw.isEmpty else {
                return nil
            }
            return raw
        }

        let node = value("node")
        let app = value("app")
        let user = value("user")
        switch url.host?.lowercased() {
        case "ssh":
            guard let node, !node.isEmpty else { return nil }
            kind = .ssh
            nodeId = node
            appName = nil
            path = nil
            username = user
        case "open":
            // Require at least one meaningful parameter.
            guard node != nil || app != nil else { return nil }
            kind = .app
            nodeId = node
            appName = app
            path = value("path")
            username = nil
        default:
            return nil
        }
    }

    var notificationTarget: RaemoteNotificationTarget? {
        guard let nodeId else { return nil }
        switch kind {
        case .ssh:
            return .ssh(nodeId: nodeId, username: username)
        case .app:
            if let appName {
                return .app(
                    nodeId: nodeId,
                    appName: appName,
                    path: path?.isEmpty == false ? path! : "/"
                )
            }
            return .server(nodeId: nodeId)
        }
    }
}
