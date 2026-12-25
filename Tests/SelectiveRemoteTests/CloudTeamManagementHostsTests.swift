import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Team Management Hosts")
struct CloudTeamManagementHostsTests {
    @Test("Changing teams immediately narrows cached hosts to the selected team and its accessible Vaults")
    func teamSwitch() {
        let teamA = UUID()
        let teamB = UUID()
        let sharedID = UUID()
        let a = host("Aster jump", teamID: teamA, vaultID: sharedID)
        let b = host("Boreal jump", teamID: teamB, vaultID: sharedID)
        let hidden = host("Hidden", teamID: teamB, vaultID: UUID())
        let cached = [a, b, hidden]
        let aDirectory = SelectiveRemoteTeamHostDirectory.available([vault(teamID: teamA, id: sharedID)])
        let bDirectory = SelectiveRemoteTeamHostDirectory.available([vault(teamID: teamB, id: sharedID)])

        #expect(aDirectory.hosts(in: teamA, from: cached) == [a])
        #expect(aDirectory.hosts(in: teamB, from: cached).isEmpty)
        #expect(SelectiveRemoteTeamHostDirectory.loading.hosts(in: teamB, from: cached).isEmpty)
        #expect(bDirectory.hosts(in: teamB, from: cached) == [b])
        #expect(aDirectory.hosts(in: teamA, from: cached) == [a])
    }

    @Test("Empty, forbidden, unreachable and rotation-required inventories hide cached hosts")
    func unavailableHosts() {
        let teamID = UUID()
        let vaultID = UUID()
        let cached = [host("Jump", teamID: teamID, vaultID: vaultID)]
        let denied = SelectiveRemoteTeamHostDirectory.failure(SelectiveRemoteCloudError.serviceError(403, nil))
        let network = SelectiveRemoteTeamHostDirectory.failure(URLError(.notConnectedToInternet))
        #expect(denied == .denied)
        #expect(network == .unavailable)
        for directory in [denied, network, .available([]), .available([vault(teamID: teamID, id: vaultID, rotation: true)])] {
            #expect(directory.hosts(in: teamID, from: cached).isEmpty)
        }
    }

    @Test("Exact routing preserves team and optionally Vault scope, including after selecting a host")
    func exactRoute() {
        let teamID = UUID()
        let vaultID = UUID()
        let jump = host("Jump", teamID: teamID, vaultID: vaultID)
        let otherVault = host("Other", teamID: teamID, vaultID: UUID())
        let otherTeam = host("Jump", teamID: UUID(), vaultID: vaultID)
        let teamRoute = SelectiveRemoteTeamHostsRoute(teamID: teamID, title: "Platform", hostID: jump.id)
        let vaultRoute = SelectiveRemoteTeamHostsRoute(teamID: teamID, title: "Platform", vaultID: vaultID)

        #expect(teamRoute.hostID == jump.id)
        #expect(teamRoute.contains(jump))
        #expect(teamRoute.contains(otherVault))
        #expect(!teamRoute.contains(otherTeam))
        #expect(vaultRoute.contains(jump))
        #expect(!vaultRoute.contains(otherVault))
        #expect(!vaultRoute.contains(otherTeam))
    }

    @Test("Existing connection metadata supports finding hosts by folder or protocol")
    func folderAndProtocolSearch() {
        let jump = host("Jump", teamID: UUID(), vaultID: UUID())
        #expect(jump.matchesSearch("bastions"))
        #expect(jump.matchesSearch("ssh"))
        #expect(!jump.matchesSearch("rdp"))
    }

    @Test("The directory identifies same-named hosts by Vault and keeps folder context in search")
    func directoryContext() {
        let teamID = UUID()
        let north = host("Relay", teamID: teamID, vaultID: UUID(), vaultName: "North")
        let south = host("Relay", teamID: teamID, vaultID: UUID(), vaultName: "South")
        #expect(north.directoryContext(showsFolder: false) == "North")
        #expect(south.directoryContext(showsFolder: false) == "South")
        #expect(north.directoryContext(showsFolder: true) == "North · Ops/Bastions")
        #expect(south.directoryContext(showsFolder: true) == "South · Ops/Bastions")
    }

    private func host(_ name: String, teamID: UUID, vaultID: UUID, vaultName: String = "Operations") -> SelectiveRemoteTeamHost {
        var profile = ConnectionProfile(connectionType: .ssh)
        profile.friendlyName = name
        profile.group = "Ops/Bastions"
        profile.host = "qa.example.invalid"
        return .init(id: UUID(), recordID: UUID(), teamID: teamID, teamName: "Platform",
                     role: .viewer, vaultID: vaultID, vaultName: vaultName, revision: 1,
                     keyGeneration: 1, modifiedAt: "2026-12-18T00:00:00Z", address: profile.host,
                     profile: profile, credentials: .empty)
    }

    private func vault(teamID: UUID, id: UUID, rotation: Bool = false) -> SelectiveRemoteCloudSharedVault {
        .init(id: id, teamID: teamID, name: "Operations", revision: 1, keyGeneration: 1,
              rotationRequired: rotation, createdAt: "2026-12-18T00:00:00Z", updatedAt: "2026-12-18T00:00:00Z")
    }
}
