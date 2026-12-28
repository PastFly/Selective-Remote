import Foundation
import Testing
@testable import SelectiveRemote

struct HostFolderOrderingTests {
    private func host(_ path: String, _ order: [Int] = []) -> ConnectionProfile {
        var profile = ConnectionProfile(connectionType: .ssh)
        profile.group = path
        profile.folderOrderPath = order
        return profile
    }

    @Test func mixedRanksAreTransitiveAndDoNotDependOnInputOrder() {
        let a = host("A", [1]), b = host("B"), c = host("C", [0])
        for profiles in [[a, b, c], [b, c, a], [c, b, a]] {
            func before(_ lhs: String, _ rhs: String) -> Bool {
                SelectiveRemoteHostFolderOrganizer.folderComesBefore(lhs, rhs, profiles: profiles)
            }
            #expect(before("C", "A"))
            #expect(before("A", "B"))
            #expect(before("C", "B"))
            #expect(!before("B", "C"))
            #expect(SelectiveRemoteHostFolderOrganizer.visibleFolderPaths(profiles: profiles) == ["C", "A", "B"])
        }
    }

    @Test func groupsWithoutRanksKeepNameOrderAndManualTiesUseNames() {
        let plain = [host("C"), host("B"), host("A"), host("")]
        #expect(SelectiveRemoteHostFolderOrganizer.visibleFolderPaths(profiles: plain) == ["", "A", "B", "C"])
        let ranked = [host("C", [0]), host("A", [1]), host("B", [0]), host("")]
        #expect(SelectiveRemoteHostFolderOrganizer.visibleFolderPaths(profiles: ranked) == ["", "B", "C", "A"])
    }

    @Test func personalAndTeamOutlinesRespectNestedRanksAndKeepEveryHost() throws {
        let profiles = [host("Ops/A", [0, 1]), host("Ops/B"), host("Ops/C/Dev", [0, 0, 1]), host("Ops/C", [0, 0])]
        let paths = ["Ops/C", "Ops/A", "Ops/B"]
        let roots = SelectiveRemoteProfileFolderNode.roots(from: [.init(name: "Ops", profiles: profiles)])
        let root = try #require(roots.first)
        #expect(root.children.map(\.path) == paths)
        let c = try #require(root.children.first { $0.path == "Ops/C" })
        #expect(c.profiles.map(\.id) == [profiles[3].id])
        #expect(c.children.flatMap(\.profiles).map(\.id) == [profiles[2].id])

        let teamID = UUID(), vaultID = UUID()
        let hosts = profiles.map { profile in
            SelectiveRemoteTeamHost(
                id: UUID(), recordID: UUID(), teamID: teamID, teamName: "Team", role: .viewer,
                vaultID: vaultID, vaultName: "Example", revision: 1, keyGeneration: 1,
                modifiedAt: "2026-12-28T00:00:00Z", address: "synthetic.invalid", profile: profile, credentials: .empty
            )
        }
        let team = SelectiveRemoteTeamHostOutlineItem.roots(teamID: teamID, hosts: hosts)
        let children = try #require(team.first?.children)
        let teamPaths = children.compactMap { item -> String? in
            if case .folder(let path, _) = item.kind { return path }
            return nil
        }
        #expect(teamPaths == paths)
    }

    @Test func caseEquivalentParentsHaveDeterministicSubtreeOrder() {
        let profiles = [host("a/B"), host("A/C"), host("a/A"), host("A/A")]
        let paths = SelectiveRemoteHostFolderOrganizer.visibleFolderPaths(profiles: profiles)
        #expect(paths == ["A", "A/A", "A/C", "a", "a/A", "a/B"])
    }

    @Test func unrankedDescendantsStayInsideTheirRankedAncestor() {
        let profiles = [
            host("B", [1]), host("A", [0]), host("A/Z"), host("A/First", [0, 0]),
            host("A/Z/Child"), host("B/Leaf"), host("Unranked")
        ]
        let order = ["A", "A/First", "A/Z", "A/Z/Child", "B", "B/Leaf", "Unranked"]
        for input in [profiles, Array(profiles.reversed())] {
            #expect(SelectiveRemoteHostFolderOrganizer.visibleFolderPaths(profiles: input) == order)
        }
    }

    @Test func movingAcrossParentsKeepsExistingMixedSiblingOrder() throws {
        let profiles = [host("Ops/A", [0, 1]), host("Ops/B"), host("Ops/C", [0, 0]), host("Extra")]
        let moved = try SelectiveRemoteHostFolderOrganizer.move(
            profiles: profiles, folder: "Extra", toParent: "Ops", before: "Ops/B"
        )
        #expect(moved.map(\.id) == profiles.map(\.id))
        let ordered = moved.sorted { $0.folderOrderPath.lexicographicallyPrecedes($1.folderOrderPath) }
        #expect(ordered.map(\.group) == ["Ops/C", "Ops/A", "Ops/Extra", "Ops/B"])
    }
}
