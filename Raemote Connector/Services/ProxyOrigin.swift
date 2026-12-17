import Foundation

/// Trusted loopback-origin rules, shared with the desktop client
/// (`raemote_cli/src/origin.rs`; both sides carry the same test vectors).
///
/// Every app opens under a real, publicly trusted HTTPS origin whose hostname
/// carries the server and the app:
///
///     https://<app-slug>-<node8>.r.pulsealkaid.com:<loopback-port>/
///
/// A wildcard DNS record (`*.r.pulsealkaid.com` → `127.0.0.1`) makes every
/// such name resolve to loopback on the device, so no hosts configuration
/// exists. Cookies are host-scoped rather than port-scoped, so a unique host
/// per app is what keeps two apps' session jars apart.
nonisolated enum OriginDomain {
    static let domain = "r.pulsealkaid.com"
    /// Where the shared loopback certificate bundle is published.
    static let certificateBaseURL = URL(
        string: "https://raemote.github.io/origins/r.pulsealkaid.com"
    )!
    /// Longest app slug; keeps `<slug>-<node8>` well under the 63-byte DNS label.
    static let maxSlugLength = 20

    /// The first 8 lowercase ASCII-alphanumeric characters of a node id — the
    /// per-server discriminator in every origin hostname.
    static func node8(_ nodeId: String) -> String {
        let bytes = nodeId.lowercased().utf8.filter { byte in
            (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
        }
        return String(bytes.prefix(8).map { Character(UnicodeScalar($0)) })
    }

    /// Derive a DNS-safe slug from an app name: lowercase `[a-z0-9-]`, runs of
    /// other characters collapse to one `-`, trimmed, capped at
    /// ``maxSlugLength``, falling back to `app`. Stability across renames is
    /// ``ProxySlugStore``'s job: the slug is allocated once and kept.
    static func appSlug(_ name: String) -> String {
        var out = ""
        var pendingDash = false
        for character in name {
            let lower = String(character).lowercased()
            guard lower.utf8.count == 1, let byte = lower.utf8.first else {
                pendingDash = true
                continue
            }
            let isAlphanumeric = (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
            if isAlphanumeric {
                if pendingDash && !out.isEmpty {
                    out.append("-")
                }
                pendingDash = false
                out.append(Character(UnicodeScalar(byte)))
                if out.utf8.count >= maxSlugLength {
                    break
                }
            } else {
                pendingDash = true
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "app" : trimmed
    }

    /// Return `base` when free, otherwise `base-2`, `base-3`, … until `taken`
    /// says no. Keeps two apps of one server on distinct hostnames.
    static func uniqueSlug(_ base: String, taken: (String) -> Bool) -> String {
        if !taken(base) { return base }
        for index in 2..<10_000 {
            let candidate = "\(base)-\(index)"
            if !taken(candidate) { return candidate }
        }
        return base
    }

    /// The per-app loopback host for a server node id and persisted app slug.
    static func host(nodeId: String, slug: String) -> String {
        "\(slug)-\(node8(nodeId)).\(domain)"
    }

    /// The HTTPS origin URL for an app on its loopback port.
    static func url(nodeId: String, slug: String, port: UInt16, path: String) -> URL? {
        let normalized = path.isEmpty ? "/" : (path.hasPrefix("/") ? path : "/" + path)
        return URL(string: "https://\(host(nodeId: nodeId, slug: slug)):\(port)\(normalized)")
    }
}

/// Remembers the hostname slug used for each app, keyed by **server node id +
/// app name** like `ProxyPortStore`, so the HTTPS origin (and its cookies and
/// site data) stays stable across launches while app display names may change.
enum ProxySlugStore {
    private static let storageKey = "proxySlugsByApp"

    private static func entryKey(nodeId: String, app: String) -> String {
        "\(nodeId)/\(app)"
    }

    static func slug(
        nodeId: String,
        app: String,
        defaults: UserDefaults = .standard
    ) -> String? {
        let map = defaults.dictionary(forKey: storageKey) as? [String: String]
        return map?[entryKey(nodeId: nodeId, app: app)]
    }

    /// The stored slug for the app, allocating and persisting a unique one on
    /// first use (names colliding after sanitization get `-2`, `-3`, …).
    static func ensureSlug(
        nodeId: String,
        app: String,
        defaults: UserDefaults = .standard
    ) -> String {
        var map = (defaults.dictionary(forKey: storageKey) as? [String: String]) ?? [:]
        let key = entryKey(nodeId: nodeId, app: app)
        if let existing = map[key] { return existing }
        let prefix = "\(nodeId)/"
        let base = OriginDomain.appSlug(app)
        let slug = OriginDomain.uniqueSlug(base) { candidate in
            map.contains { other, stored in
                other != key && other.hasPrefix(prefix) && stored == candidate
            }
        }
        map[key] = slug
        defaults.set(map, forKey: storageKey)
        return slug
    }

    /// The app's full loopback host (`<slug>-<node8>.r.pulsealkaid.com`).
    static func host(
        nodeId: String,
        app: String,
        defaults: UserDefaults = .standard
    ) -> String {
        let slug = ensureSlug(nodeId: nodeId, app: app, defaults: defaults)
        return OriginDomain.host(nodeId: nodeId, slug: slug)
    }

    /// Forget every stored slug for one server — called when the server itself
    /// is removed, so a re-pairing starts from clean origin state.
    static func forget(nodeId: String, defaults: UserDefaults = .standard) {
        guard var map = defaults.dictionary(forKey: storageKey) as? [String: String] else { return }
        let prefix = "\(nodeId)/"
        let before = map.count
        map = map.filter { !$0.key.hasPrefix(prefix) }
        guard map.count != before else { return }
        defaults.set(map, forKey: storageKey)
    }
}
