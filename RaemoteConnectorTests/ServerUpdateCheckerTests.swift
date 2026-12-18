import Foundation
import Testing
@testable import Raemote_Connector

struct ServerUpdateCheckerTests {
    @Test func comparesVersionsNumerically() {
        #expect(ServerUpdateChecker.isNewer("0.5.0", than: "0.4.1"))
        #expect(ServerUpdateChecker.isNewer("0.10.0", than: "0.9.9"))
        #expect(ServerUpdateChecker.isNewer("v0.5.0", than: "0.4.1"))
        #expect(!ServerUpdateChecker.isNewer("0.4.1", than: "0.4.1"))
        #expect(!ServerUpdateChecker.isNewer("0.5.0-rc1", than: "0.5.0"))
        #expect(!ServerUpdateChecker.isNewer("not-a-version", than: "0.4.1"))
    }

    @Test func parsesTwoOrThreeComponentVersions() {
        #expect(ServerUpdateChecker.parse("0.4") == [0, 4, 0])
        #expect(ServerUpdateChecker.parse("v0.5.1") == [0, 5, 1])
        #expect(ServerUpdateChecker.parse("1.2.3+build") == [1, 2, 3])
        #expect(ServerUpdateChecker.parse("1") == nil)
        #expect(ServerUpdateChecker.parse("1.2.3.4") == nil)
    }

    @Test func picksTheNewestReleaseAcrossSources() {
        #expect(ServerUpdateChecker.newest(["0.4.2", "0.5.0"]) == "0.5.0")
        #expect(ServerUpdateChecker.newest(["v0.5.0", "0.4.2"]) == "v0.5.0")
        #expect(ServerUpdateChecker.newest(["0.4.2", "0.4.2"]) == "0.4.2")
        #expect(ServerUpdateChecker.newest(["not-a-version"]) == nil)
        #expect(ServerUpdateChecker.newest([]) == nil)
    }

    @Test func checksAtMostOncePerDay() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ServerUpdateChecker.isDue(lastChecked: nil, now: now))
        #expect(!ServerUpdateChecker.isDue(lastChecked: now.addingTimeInterval(-3600), now: now))
        #expect(!ServerUpdateChecker.isDue(lastChecked: now.addingTimeInterval(-86_399), now: now))
        #expect(ServerUpdateChecker.isDue(lastChecked: now.addingTimeInterval(-86_400), now: now))
    }
}
