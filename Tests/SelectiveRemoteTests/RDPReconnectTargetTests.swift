import Foundation
import Testing
@testable import SelectiveRemote

struct RDPReconnectTargetTests {
    private func fixture() -> ConnectionProfile {
        var profile = ConnectionProfile()
        profile.host = "desktop.invalid:3392"
        profile.username = "qa"
        profile.gatewayHost = "gateway.invalid"
        profile.gatewayUsername = "qa-gateway"
        profile.autoReconnect = true
        profile.reconnectAfterWake = true
        return profile
    }

    @Test func rejectsRetargetingBeforeRetryDuringBackoffAndOnWake() throws {
        let original = fixture()
        let target = try #require(RDPReconnectTarget(original, persistsProfileState: true))
        let stored = Set([original.id.uuidString])
        #expect(target.eligibleProfile(in: [original], passwordStoredProfileIDs: stored) != nil)
        let changes: [(inout ConnectionProfile) -> Void] = [
            { $0.host = "other.invalid:3392" },
            { $0.host = "desktop.invalid:3389" },
            { $0.username = "other" },
            { $0.gatewayHost = "other.invalid" },
            { $0.gatewayUsername = "other" },
            { $0.certificatePolicy = .strict },
            { $0.connectionType = .ssh },
            { $0.autoReconnect = false }
        ]
        for change in changes {
            var updated = original
            change(&updated)
            #expect(target.eligibleProfile(in: [updated], passwordStoredProfileIDs: stored) == nil)
            #expect(target.eligibleProfile(in: [updated], passwordStoredProfileIDs: stored, afterWake: true) == nil)
        }
    }

    @Test func requiresOnePersistentProfileAndCurrentPermission() throws {
        var original = fixture()
        let stored = Set([original.id.uuidString])
        #expect(RDPReconnectTarget(original, persistsProfileState: false) == nil)
        let target = try #require(RDPReconnectTarget(original, persistsProfileState: true))
        #expect(target.eligibleProfile(in: [], passwordStoredProfileIDs: stored) == nil)
        #expect(target.eligibleProfile(in: [fixture()], passwordStoredProfileIDs: stored) == nil)
        #expect(target.eligibleProfile(in: [original, original], passwordStoredProfileIDs: stored) == nil)
        #expect(target.eligibleProfile(in: [original], passwordStoredProfileIDs: []) == nil)
        original.friendlyName = "Renamed"
        original.selectedDisplayIDs = ["new-layout"]
        original.reconnectAfterWake = false
        let current = [fixture(), original]
        #expect(target.eligibleProfile(in: current, passwordStoredProfileIDs: stored) == original)
        #expect(target.eligibleProfile(in: current, passwordStoredProfileIDs: stored, afterWake: true) == nil)
        original.reconnectAfterWake = true
        #expect(target.eligibleProfile(in: [original], passwordStoredProfileIDs: stored, afterWake: true) == original)
    }

    @Test func manualReconnectOnlyRequiresMatchingRoute() throws {
        var current = fixture()
        current.autoReconnect = false
        let target = try #require(RDPReconnectTarget(current, persistsProfileState: true))
        current.selectedDisplayIDs = ["updated"]
        #expect(target.matchingProfile(in: [current]) == current)
        #expect(target.eligibleProfile(in: [current], passwordStoredProfileIDs: []) == nil)
        current.host = "different.invalid:3392"
        #expect(target.matchingProfile(in: [current]) == nil)
    }
}
