import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Native Cloud workspace isolation")
struct NativeCloudWorkspaceTests {
    @Test("Two workspaces preserve separate data and device ownership across A, B and A launches")
    func switchesWithoutReassigningTheOriginalWorkspace() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let endpoint = URL(string: "https://workspace.example.invalid")!
        let ownerA = UUID(), ownerB = UUID(), deviceA = UUID(), deviceB = UUID()

        let original = try fixture.registry.activeWorkspace()
        try fixture.registry.bind(original.profile.id, endpoint: endpoint, accountID: ownerA, deviceID: deviceA)
        original.defaults.set("A secret reference", forKey: "synthetic.reference")
        try Data("A local data".utf8).write(to: original.supportDirectory.appending(path: "marker"))

        let new = try fixture.registry.createProfile(name: "Second account")
        try fixture.registry.select(new.id)
        let second = try fixture.registry.activeWorkspace()
        #expect(second.profile.id == new.id)
        #expect(second.credentialNamespace != original.credentialNamespace)
        #expect(second.defaults.string(forKey: "synthetic.reference") == nil)
        #expect(!FileManager.default.fileExists(atPath: second.supportDirectory.appending(path: "marker").path))
        #expect(throws: NativeCloudWorkspace.RegistryError.differentIdentity) {
            try fixture.registry.checkEndpoint(original.profile.id, endpoint: URL(string: "https://WORKSPACE.example.invalid:443/")!)
        }
        try fixture.registry.bind(new.id, endpoint: endpoint, accountID: ownerB, deviceID: deviceB)
        second.defaults.set("B secret reference", forKey: "synthetic.reference")
        #expect(throws: NativeCloudWorkspace.RegistryError.differentIdentity) {
            try fixture.registry.bind(new.id, endpoint: endpoint, accountID: ownerB, deviceID: deviceA)
        }

        try fixture.registry.select(original.profile.id)
        let reopened = try fixture.registry.activeWorkspace()
        #expect(reopened.profile.owner?.deviceID == deviceA)
        #expect(reopened.defaults.string(forKey: "synthetic.reference") == "A secret reference")
        #expect(try String(contentsOf: reopened.supportDirectory.appending(path: "marker"), encoding: .utf8) == "A local data")
        #expect(second.defaults.string(forKey: "synthetic.reference") == "B secret reference")
    }

    @Test("A malformed registry cannot silently open the original workspace")
    func invalidRegistryFailsClosed() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data("corrupt".utf8).write(to: fixture.registry.registryFile)
        #expect(throws: NativeCloudWorkspace.RegistryError.damagedRegistry) {
            try fixture.registry.activeWorkspace()
        }
    }

    @Test("Removing the registry after a workspace has opened stops startup")
    func missingRegistryDoesNotFallBackToOriginalWorkspace() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let profile = try fixture.registry.createProfile(name: "Second workspace")
        try fixture.registry.select(profile.id)
        _ = try fixture.registry.activeWorkspace()
        try FileManager.default.removeItem(at: fixture.registry.registryFile)
        #expect(throws: NativeCloudWorkspace.RegistryError.damagedRegistry) {
            try fixture.registry.activeWorkspace()
        }
    }

    @Test("Signing back into an assigned workspace does not replace a missing device key")
    func assignedWorkspaceCannotRegenerateDeviceKey() async throws {
        let endpoint = URL(string: "https://missing-device.example.invalid")!
        let device = UUID()
        let store = SelectiveRemoteTeamDeviceMemoryKeyStore()
        let manager = SelectiveRemoteTeamDeviceIdentityManager(store: store)
        await #expect(throws: NativeCloudWorkspace.RegistryError.missingDeviceKey) {
            try await manager.identity(endpoint: endpoint, deviceID: device, requireExisting: true)
        }
        #expect(store.privateKeyRepresentation(for: endpoint, deviceID: device) == nil)
        let original = try await manager.identity(endpoint: endpoint, deviceID: device)
        let restored = try await manager.identity(endpoint: endpoint, deviceID: device, requireExisting: true)
        #expect(restored.publicKey == original.publicKey)
    }

    private struct Fixture {
        let directory: URL
        let domain: String
        let registry: NativeCloudWorkspace.Registry

        init() throws {
            directory = FileManager.default.temporaryDirectory.appending(path: "SelectiveRemote-WorkspaceTests-\(UUID())")
            domain = "LocalSelectiveRemote.WorkspaceTests.\(UUID())"
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            registry = NativeCloudWorkspace.Registry(legacySupport: directory, preferencePrefix: domain, legacyDefaults: UserDefaults(suiteName: domain)!)
        }

        func remove() {
            let profiles = (try? registry.profiles()) ?? []
            for profile in profiles where profile.id != NativeCloudWorkspace.legacyID {
                let suite = domain + "." + profile.id.uuidString.lowercased()
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
            UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
