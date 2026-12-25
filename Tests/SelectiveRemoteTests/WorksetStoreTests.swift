import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Local worksets")
@MainActor
struct WorksetStoreTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let domain = "LocalSelectiveRemote.WorksetTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        try body(defaults)
    }

    private let desktop = WorksetEntry(profileID: UUID(), kind: .rdp)

    @Test func existingProfilesRemainUntouchedAndOnlyReferencesAreSaved() throws {
        try withDefaults { defaults in
            var profile = ConnectionProfile(connectionType: .ssh)
            profile.host = "synthetic.invalid"
            profile.friendlyName = "Synthetic server"
            profile.username = "synthetic-user"
            profile.sshIdentityID = UUID()
            profile.sshStartupSnippetID = UUID()
            profile.terminalVariables = [TerminalVariable(name: "LABEL", value: "synthetic-value")]
            let oldProfiles = try JSONEncoder().encode([profile])
            let profileKey = "SelectiveRemote.native032.connectionProfiles.v2"
            defaults.set(oldProfiles, forKey: profileKey)
            let store = WorksetStore(defaults: defaults)
            #expect(store.items.isEmpty)
            #expect(defaults.object(forKey: WorksetStore.storageKey) == nil)

            let entries = [WorksetEntry(profileID: profile.id, kind: .ssh),
                           WorksetEntry(profileID: profile.id, kind: .sftp)]
            let id = try store.save(id: nil, name: " Release ", entries: entries)
            #expect(defaults.data(forKey: profileKey) == oldProfiles)
            let data = try #require(defaults.data(forKey: WorksetStore.storageKey))
            let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let items = try #require(payload["items"] as? [[String: Any]])
            let item = try #require(items.first)
            #expect(Set(item.keys) == ["id", "name", "entries", "isFavorite"])
            let links = try #require(item["entries"] as? [[String: Any]])
            #expect(links.count == 2)
            #expect(links.allSatisfy { Set($0.keys) == ["profileID", "kind"] })
            let restored = WorksetStore(defaults: defaults)
            #expect(restored.selectedID == id)
            #expect(restored.selected?.name == "Release")
            #expect(restored.selected?.entries == entries)
        }
    }

    @Test func aMissingChangedOrAmbiguousProfileNeverFallsBackToAnotherHost() {
        var original = ConnectionProfile(connectionType: .rdp)
        var replacement = original
        replacement.id = UUID()
        let reference = WorksetEntry(profileID: original.id, kind: .rdp)
        original.friendlyName = "Renamed"
        #expect(reference.resolve(in: [replacement, original])?.friendlyName == "Renamed")
        #expect(reference.resolve(in: [replacement]) == nil)
        #expect(reference.resolve(in: [original, original]) == nil)
        #expect(WorksetEntry(profileID: original.id, kind: .sftp).resolve(in: [original]) == nil)
        original.connectionType = .ssh
        #expect(reference.resolve(in: [original]) == nil)
        #expect(WorksetEntry(profileID: original.id, kind: .sftp).resolve(in: [original])?.id == original.id)
        #expect(WorksetEntry(profileID: original.id, kind: .ssh).resolve(in: [original])?.id == original.id)
        original.connectionType = .telnet
        #expect(WorksetKind.allCases.allSatisfy { WorksetEntry(profileID: original.id, kind: $0).resolve(in: [original]) == nil })
    }

    @Test func editingAndDuplicatingKeepIndependentSelectionsAcrossRestarts() throws {
        try withDefaults { defaults in
            let store = WorksetStore(defaults: defaults)
            let source = try store.save(id: nil, name: "Team", entries: [desktop])
            let copy = try store.duplicate(source)
            #expect(store.selectedID == copy)
            #expect(copy != source)
            #expect(store.selected?.entries == [desktop])
            let ssh = WorksetEntry(profileID: UUID(), kind: .ssh)
            let renamed = try store.save(id: copy, name: "Shift", entries: [ssh])
            #expect(renamed == copy)
            store.toggleFavorite(copy)
            store.select(source)
            store.select(UUID())
            let reopened = WorksetStore(defaults: defaults)
            #expect(reopened.selectedID == source)
            #expect(reopened.selected?.entries == [desktop])
            reopened.remove(source)
            #expect(reopened.selected?.name == "Shift")
            #expect(reopened.selected?.isFavorite == true)
            #expect(reopened.selected?.entries == [ssh])
            reopened.remove(copy)
            let empty = WorksetStore(defaults: defaults)
            #expect(empty.selectedID == nil)
            #expect(empty.items.isEmpty)
        }
    }

    @Test func invalidEditsNeverOverwriteTheSavedWorkset() throws {
        try withDefaults { defaults in
            let store = WorksetStore(defaults: defaults)
            let id = try store.save(id: nil, name: "Работа", entries: [desktop])
            let before = defaults.data(forKey: WorksetStore.storageKey)
            for name in ["  ", "first\nsecond", String(repeating: "x", count: 81)] {
                #expect(throws: WorksetError.invalidName) { try store.save(id: id, name: name, entries: [desktop]) }
            }
            #expect(throws: WorksetError.duplicateName) { try store.save(id: nil, name: " РАБОТА ", entries: [desktop]) }
            #expect(throws: WorksetError.empty) { try store.save(id: id, name: "Empty", entries: []) }
            #expect(throws: WorksetError.duplicateEntry) { try store.save(id: id, name: "Two", entries: [desktop, desktop]) }
            #expect(throws: WorksetError.notFound) { try store.save(id: UUID(), name: "Gone", entries: [desktop]) }
            #expect(throws: WorksetError.notFound) { try store.duplicate(UUID()) }
            #expect(defaults.data(forKey: WorksetStore.storageKey) == before)
            #expect(store.selected?.name == "Работа")
        }
    }

    @Test func copiesOfLongNamesRemainUniqueAndEditable() throws {
        try withDefaults { defaults in
            let store = WorksetStore(defaults: defaults)
            let id = try store.save(id: nil, name: String(repeating: "Ж", count: 80), entries: [desktop])
            _ = try store.duplicate(id)
            _ = try store.duplicate(id)
            let names = WorksetStore(defaults: defaults).items.map(\.name)
            #expect(Set(names).count == 3)
            #expect(names.allSatisfy { $0.count <= 80 })
        }
    }

    @Test func sortingDoesNotLoseManualOrderOrSelection() throws {
        try withDefaults { defaults in
            let store = WorksetStore(defaults: defaults)
            let b = try store.save(id: nil, name: "Beta", entries: [desktop])
            let c = try store.save(id: nil, name: "Charlie", entries: [desktop])
            let a = try store.save(id: nil, name: "Alpha", entries: [desktop])
            store.move(a, by: -1)
            store.move(b, by: -1)
            #expect(store.ordered.map(\.id) == [b, a, c])
            store.sortOrder = .name
            #expect(store.ordered.map(\.id) == [a, b, c])
            store.toggleFavorite(c)
            store.sortOrder = .favorites
            let reopened = WorksetStore(defaults: defaults)
            #expect(reopened.sortOrder == .favorites)
            #expect(reopened.ordered.map(\.id) == [c, a, b])
            #expect(reopened.selectedID == a)
            reopened.sortOrder = .manual
            #expect(reopened.ordered.map(\.id) == [b, a, c])
        }
    }

    @Test func malformedOrNewerDataIsNeverReplacedWithAnEmptyStore() throws {
        try withDefaults { defaults in
            for data in [Data("damaged".utf8), Data(#"{"version":2,"sortOrder":"manual","items":[]}"#.utf8)] {
                defaults.set(data, forKey: WorksetStore.storageKey)
                let store = WorksetStore(defaults: defaults)
                #expect(store.isReadOnly)
                #expect(throws: WorksetError.unreadable) { try store.save(id: nil, name: "QA", entries: [desktop]) }
                store.sortOrder = .name
                #expect(defaults.data(forKey: WorksetStore.storageKey) == data)
            }
        }
    }
}
