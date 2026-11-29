import Testing
import Foundation
@testable import Raemote_Connector

struct ServerInfoTests {
    private func decode(_ json: String) throws -> IrohService.ServerInfo {
        try JSONDecoder().decode(IrohService.ServerInfo.self, from: Data(json.utf8))
    }

    @Test func readsSshdCapabilityFromCurrentServers() throws {
        let info = try decode(#"{"name":"mac","sshd":{"enabled":true}}"#)
        #expect(info.sshdEnabled)
    }

    @Test func stillReadsLegacySshKeyFromOlderServers() throws {
        let info = try decode(#"{"name":"mac","ssh":{"enabled":true}}"#)
        #expect(info.sshdEnabled)
    }

    @Test func noCapabilityMeansNoShellEntry() throws {
        let info = try decode(#"{"name":"mac"}"#)
        #expect(!info.sshdEnabled)
    }

    @Test func currentKeyWinsWhenBothArePresent() throws {
        let info = try decode(#"{"name":"mac","sshd":{"enabled":false},"ssh":{"enabled":true}}"#)
        #expect(!info.sshdEnabled)
    }
}
