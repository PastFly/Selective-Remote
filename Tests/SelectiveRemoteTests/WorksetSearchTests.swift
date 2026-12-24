import Foundation
import Testing
@testable import SelectiveRemote

struct WorksetSearchTests {
    private let daily = Workset(name: "Daily", entries: [WorksetEntry(profileID: UUID(), kind: .ssh)])
    private let other = Workset(name: "Daily review", entries: [WorksetEntry(profileID: UUID(), kind: .sftp)])
    private let team = Workset(name: "Дежурная смена", entries: [WorksetEntry(profileID: UUID(), kind: .rdp)])

    @Test func nameThatLooksLikeAHostPreviewsTheExactWorkset() {
        let results = QuickConnectWorksetSearch(query: "  dAiLy ", worksets: [other, daily, team])
        #expect(results.matches.map(\.id) == [daily.id, other.id])
        #expect(results.directTarget == nil)
        #expect(results.highlightedID(nil) == daily.id)
    }

    @Test func matchesRussianTitlesWithoutRequiringAllReferencedProfiles() {
        let results = QuickConnectWorksetSearch(query: "СМЕН", worksets: [daily, team])
        #expect(results.matches.map(\.id) == [team.id])
        #expect(results.directTarget == nil)
        #expect(results.highlightedID(nil) == team.id)
        #expect(results.highlightedID(daily.id) == nil)
    }

    @Test func emptyQueryKeepsStoreOrderAndRequiresExplicitSelection() {
        let results = QuickConnectWorksetSearch(query: "  ", worksets: [team, other, daily])
        #expect(results.matches.map(\.id) == [team.id, other.id, daily.id])
        #expect(results.directTarget == nil)
        #expect(results.highlightedID(nil) == nil)
        #expect(results.moving(from: nil, by: 1) == team.id)
        #expect(results.moving(from: team.id, by: 1) == other.id)
        #expect(results.moving(from: daily.id, by: -1) == other.id)
        #expect(results.moving(from: daily.id, by: 1) == daily.id)
    }

    @Test func directSSHRemainsAvailableWhenExplicitOrUnmatched() {
        let direct = QuickConnectWorksetSearch(query: "ssh daily", worksets: [daily])
        #expect(direct.matches.isEmpty)
        #expect(direct.directTarget == QuickConnectTarget(username: "", host: "daily", port: 22))
        #expect(direct.moving(from: nil, by: 1) == nil)
        let address = QuickConnectWorksetSearch(query: "qa@host.example:2222", worksets: [])
        #expect(address.directTarget == QuickConnectTarget(username: "qa", host: "host.example", port: 2222))
        #expect(address.highlightedID(nil) == nil)
    }
}
