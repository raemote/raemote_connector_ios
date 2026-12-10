import Testing
import Foundation
@testable import Raemote_Connector

struct DeepLinkTests {
    @Test func parsesAnOpenLink() throws {
        let url = URL(string: "raemote://open?node=abc&app=jellyfin&path=%2Fweb")!
        let link = try #require(DeepLink(url: url))
        #expect(link.nodeId == "abc")
        #expect(link.appName == "jellyfin")
        #expect(link.path == "/web")
    }

    @Test func rejectsUnrelatedOrEmptyURLs() {
        #expect(DeepLink(url: URL(string: "https://example.com")!) == nil)
        #expect(DeepLink(url: URL(string: "raemote://open")!) == nil)
        #expect(DeepLink(url: URL(string: "raemote://")!) == nil)
    }

    @Test func roundTripsWithTheOpenURLBuilder() throws {
        let url = DeepLink.openURL(nodeId: "abc", appName: "jellyfin", path: "/web/a b")
        let link = try #require(DeepLink(url: url))
        #expect(link.nodeId == "abc")
        #expect(link.appName == "jellyfin")
        #expect(link.path == "/web/a b")
    }

    @Test func parsesAndRoundTripsAnSSHLink() throws {
        let url = DeepLink.sshURL(nodeId: "abc", username: "root")
        let link = try #require(DeepLink(url: url))
        #expect(link.kind == .ssh)
        #expect(link.nodeId == "abc")
        #expect(link.username == "root")
        #expect(link.notificationTarget == .ssh(nodeId: "abc", username: "root"))

        let withoutUser = try #require(DeepLink(url: URL(string: "raemote://ssh?node=abc")!))
        #expect(withoutUser.notificationTarget == .ssh(nodeId: "abc", username: nil))
    }

    @Test func notificationTargetsRequireAServerAndValidAppPath() throws {
        let target = RaemoteNotificationTarget(userInfo: [
            "raemote.target": [
                "kind": "app",
                "node": "ABC",
                "name": "jellyfin",
                "path": "/web",
            ],
        ])
        #expect(target == .app(nodeId: "abc", appName: "jellyfin", path: "/web"))

        #expect(RaemoteNotificationTarget(userInfo: [
            "raemote.target": ["kind": "app", "name": "jellyfin", "path": "/web"],
        ]) == nil)
        #expect(RaemoteNotificationTarget(userInfo: [
            "raemote.target": [
                "kind": "app",
                "node": "abc",
                "name": "jellyfin",
                "path": "/../secret",
            ],
        ]) == nil)
    }
}
