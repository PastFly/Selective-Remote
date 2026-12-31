import Foundation
import Testing
@testable import SelectiveRemote

struct QuickConnectSearchTests {
    private func profile(_ name: String, favorite: Bool = false, lastUsed: Int? = nil) -> ConnectionProfile {
        var profile = ConnectionProfile(connectionType: .ssh)
        profile.friendlyName = name
        profile.isFavorite = favorite
        profile.lastConnectedAt = lastUsed.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return profile
    }

    @Test func favoritesRecencyNaturalOrderAndTies() {
        let hosts = [
            profile("Host 10"), profile("Host 2"), profile("Host 2"),
            profile("Host 1", lastUsed: 50), profile("Host 4", lastUsed: 60),
            profile("Host 8", favorite: true), profile("Host 9", favorite: true, lastUsed: 10)
        ]
        let expected = [6, 5, 4, 3, 1, 2, 0].map { hosts[$0].id }
        for query in ["", "  hOsT "] {
            let results = QuickConnectHostSearch(query: query, profiles: hosts, configHosts: [])
            #expect(results.profiles.map(\.id) == expected)
        }
    }

    @Test func emptyQueryLimitsOnlyAfterOrderingAndRemovingImportedAliases() {
        var hosts = (1...15).reversed().map { profile("Host \($0)") }
        hosts[0].host = "Alias0"
        let aliases = SSHConfigService.parse("Host " + (0...10).map { "alias\($0)" }.joined(separator: " "))
        let recent = QuickConnectHostSearch(query: "  \n", profiles: hosts, configHosts: aliases)
        #expect(recent.profiles.map(\.id) == hosts.reversed().prefix(12).map(\.id))
        #expect(recent.configHosts == Array(aliases[1...8]))
        let all = QuickConnectHostSearch(query: "host", profiles: hosts, configHosts: aliases)
        #expect(all.profiles.map(\.id) == hosts.reversed().map(\.id))
        let config = QuickConnectHostSearch(query: "alias", profiles: hosts, configHosts: aliases)
        #expect(config.configHosts == Array(aliases.dropFirst()))
    }

    @Test func matchesNameAddressUserFolderAndConfigWithoutFallingBack() {
        var host = profile("Сервер")
        host.group = "Лаборатория"
        host.host = "synthetic.invalid"
        host.username = "operator"
        let aliases = SSHConfigService.parse("Host Test\n  HostName other.invalid\n  User reviewer")
        for query in [" СЕРВЕР ", "лабоРатория", "SYNTHETIC", "operat", "other", "reviewer", "unknown"] {
            let results = QuickConnectHostSearch(query: query, profiles: [host], configHosts: aliases)
            let viaConfig = ["other", "reviewer"].contains(query)
            #expect(results.profiles.map(\.id) == (viaConfig || query == "unknown" ? [] : [host.id]))
            #expect(results.configHosts == (viaConfig ? aliases : []))
        }
    }
}
