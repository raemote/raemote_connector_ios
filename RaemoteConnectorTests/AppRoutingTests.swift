import Foundation
import Testing

@testable import Raemote_Connector

/// The root navigation rules behind app presentation.
@MainActor
struct AppRoutingTests {

    @Test func openingAnAppPushesExactlyOneHost() {
        let detail = Server(nodeId: "a", apps: [])
        let key = AppKey(nodeId: "a", app: "jellyfin")

        // From the main list.
        #expect(ContentView.pathAfterOpen(from: [], opening: key) == [.app(key)])
        // From a server detail: the host sits on top, so back returns there.
        #expect(
            ContentView.pathAfterOpen(from: [.server(detail)], opening: key)
                == [.server(detail), .app(key)]
        )
        // Already hosting: never a duplicate destination. (The app on screen
        // is the route itself, so the stack never needs to swap in place.)
        let hosting: [Route] = [.server(detail), .app(key)]
        #expect(ContentView.pathAfterOpen(from: hosting, opening: key) == hosting)
    }

    /// Two servers can run an app with the same name; the destination is the
    /// pair, not the name, so one server's screen is never mistaken for the
    /// other's (the NodeId-isolation rule, at the navigation layer).
    @Test func hostsAreDistinctPerServer() {
        let a = AppKey(nodeId: "server-a", app: "jellyfin")
        let b = AppKey(nodeId: "server-b", app: "jellyfin")

        #expect(a != b)
        #expect(Route.app(a) != Route.app(b))
    }
}
