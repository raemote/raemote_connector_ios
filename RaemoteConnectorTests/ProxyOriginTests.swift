import Testing
import Foundation
@testable import Raemote_Connector

/// Shared vectors with the desktop client (raemote_cli/src/origin.rs).
struct ProxyOriginTests {
    @Test func slugVectorsMatchTheDesktopClient() {
        #expect(OriginDomain.appSlug("Jellyfin") == "jellyfin")
        #expect(OriginDomain.appSlug("Home Assistant") == "home-assistant")
        #expect(OriginDomain.appSlug("  my__app!!  ") == "my-app")
        #expect(OriginDomain.appSlug("---") == "app")
        #expect(OriginDomain.appSlug("") == "app")
        #expect(OriginDomain.appSlug("日本語名") == "app")
        #expect(OriginDomain.appSlug("a-very-long-application-name-here") == "a-very-long-applicat")
        #expect(OriginDomain.appSlug("qBittorrent Web UI") == "qbittorrent-web-ui")
    }

    @Test func hostVectorsMatchTheDesktopClient() {
        let node = "6f1a2b3c4d5e6f708192a3b4c5d6e7f8"
        #expect(OriginDomain.node8(node) == "6f1a2b3c")
        #expect(OriginDomain.host(nodeId: node, slug: "jellyfin") == "jellyfin-6f1a2b3c.r.pulsealkaid.com")
        #expect(
            OriginDomain.url(nodeId: node, slug: "jellyfin", port: 7790, path: "/")?.absoluteString
                == "https://jellyfin-6f1a2b3c.r.pulsealkaid.com:7790/"
        )
        #expect(
            OriginDomain.url(nodeId: node, slug: "jellyfin", port: 7790, path: "/?token=1")?.absoluteString
                == "https://jellyfin-6f1a2b3c.r.pulsealkaid.com:7790/?token=1"
        )
    }

    @Test func uniqueSlugSuffixesOnlyOnCollision() {
        let taken: Set<String> = ["wiki", "wiki-2"]
        #expect(OriginDomain.uniqueSlug("notes") { taken.contains($0) } == "notes")
        #expect(OriginDomain.uniqueSlug("wiki") { taken.contains($0) } == "wiki-3")
    }
}

struct ProxySlugStoreTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "ProxySlugStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func slugsAreStableAndNamespacedByServer() {
        let defaults = freshDefaults()
        let first = ProxySlugStore.ensureSlug(nodeId: "server-a", app: "Jellyfin", defaults: defaults)
        #expect(first == "jellyfin")
        #expect(ProxySlugStore.ensureSlug(nodeId: "server-a", app: "Jellyfin", defaults: defaults) == "jellyfin")
        // A different server's app may reuse the slug: the hostname still differs
        // because it carries the node id prefix.
        let other = ProxySlugStore.ensureSlug(nodeId: "server-b", app: "Jellyfin", defaults: defaults)
        #expect(other == "jellyfin")
        #expect(
            ProxySlugStore.host(nodeId: "server-a", app: "Jellyfin", defaults: defaults)
                != ProxySlugStore.host(nodeId: "server-b", app: "Jellyfin", defaults: defaults)
        )
    }

    @Test func collidingNamesGetDistinctHostsWithinAServer() {
        let defaults = freshDefaults()
        let first = ProxySlugStore.ensureSlug(nodeId: "server-a", app: "My App", defaults: defaults)
        let second = ProxySlugStore.ensureSlug(nodeId: "server-a", app: "my_app", defaults: defaults)
        #expect(first == "my-app")
        #expect(second == "my-app-2")
    }

    @Test func forgetClearsOnlyThatServer() {
        let defaults = freshDefaults()
        _ = ProxySlugStore.ensureSlug(nodeId: "server-a", app: "wiki", defaults: defaults)
        _ = ProxySlugStore.ensureSlug(nodeId: "server-b", app: "wiki", defaults: defaults)
        ProxySlugStore.forget(nodeId: "server-a", defaults: defaults)
        #expect(ProxySlugStore.slug(nodeId: "server-a", app: "wiki", defaults: defaults) == nil)
        #expect(ProxySlugStore.slug(nodeId: "server-b", app: "wiki", defaults: defaults) != nil)
    }
}
