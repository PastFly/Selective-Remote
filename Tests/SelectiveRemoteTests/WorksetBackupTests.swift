import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Portable worksets")
@MainActor
struct WorksetBackupTests {
    private let key = WorksetStore.storageKey
    private let profilesKey = "SelectiveRemote.native032.connectionProfiles.v2"

    @Test(arguments: [false, true])
    func encryptedBackupRestoresAcrossWorkspaces(withExistingSets: Bool) throws {
        let sourceName = "WorksetBackup.Source.\(UUID())"
        let targetName = "WorksetBackup.Target.\(UUID())"
        let source = try #require(UserDefaults(suiteName: sourceName))
        let target = try #require(UserDefaults(suiteName: targetName))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            source.removePersistentDomain(forName: sourceName)
            target.removePersistentDomain(forName: targetName)
            try? FileManager.default.removeItem(at: directory)
        }
        func service(_ defaults: UserDefaults) -> SelectiveRemoteBackupService {
            SelectiveRemoteBackupService(defaults: defaults, exportCredentials: { [:] },
                replaceCredentials: { _ in Issue.record("Unexpected credential write") },
                supportOverride: directory, requireRestoreQuiescence: {}, migrateCredentials: {})
        }
        func prepare(_ defaults: UserDefaults) throws {
            try NativeStorageMigration.prepare(defaults)
            try NativeStorageMigration.prepareWorkspaces(defaults)
            try NativeStorageValidation.validate(defaults)
            try NativeStorageValidation.finishLegacyProfileMigration(defaults)
        }
        try prepare(source)
        try prepare(target)
        let rdp = ConnectionProfile(connectionType: .rdp)
        let ssh = ConnectionProfile(connectionType: .ssh)
        let profiles = try JSONEncoder().encode([rdp, ssh])
        source.set(profiles, forKey: profilesKey)
        let store = WorksetStore(defaults: source)
        let desktop = WorksetEntry(profileID: rdp.id, kind: .rdp)
        let first = try store.save(id: nil, name: "A", entries: [desktop])
        let second = try store.save(id: nil, name: "B", entries: [
            WorksetEntry(profileID: ssh.id, kind: .sftp), desktop, WorksetEntry(profileID: ssh.id, kind: .ssh)
        ])
        store.move(second, by: -1)
        store.toggleFavorite(first)
        store.sortOrder = .favorites
        store.select(first)
        if withExistingSets {
            try WorksetStore(defaults: target).save(id: nil, name: "A", entries: [desktop])
        }
        let archive = directory.appendingPathComponent("test.srbackup")
        let password = UUID().uuidString
        let options = SelectiveRemoteBackupOptions(includeCredentials: false, includePrivateKeys: false,
            includeSessionLogs: false, includeConnectionActivity: false)
        _ = try service(source).exportArchive(to: archive, password: password, options: options)
        let result = try service(target).restoreArchive(at: archive, password: password)
        #expect(FileManager.default.fileExists(atPath: result.rollbackURL.path))
        let reopened = try #require(UserDefaults(suiteName: targetName))
        try prepare(reopened)
        let restored = WorksetStore(defaults: reopened)
        #expect(!restored.isReadOnly)
        #expect(reopened.data(forKey: profilesKey) == profiles)
        #expect(restored.items == store.items)
        #expect(restored.ordered.map(\.id) == [first, second])
        #expect(restored.sortOrder == .favorites)
        #expect(restored.selectedID == first)
        restored.sortOrder = .manual
        #expect(restored.ordered.map(\.id) == [second, first])
    }

    @Test func oldArchivePreservesCurrentWorksetsAndUnrelatedKeysFailClosed() throws {
        let suite = "WorksetBackup.Old.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let entry = WorksetEntry(profileID: UUID(), kind: .ssh)
        let id = try WorksetStore(defaults: defaults).save(id: nil, name: "Local", entries: [entry])
        let existing = defaults.dictionaryRepresentation()
        let restored = try NativeStorageMigration.restoreValues([profilesKey: Data("[]".utf8)], existing: existing)
        try NativeStorageMigration.applyRestore(restored, to: defaults)
        #expect(WorksetStore(defaults: defaults).selectedID == id)
        let data = try #require(defaults.data(forKey: key))
        for forbidden in ["SelectiveRemote.worksets.v2", "SelectiveRemote.fixture.shared"] {
            #expect(throws: NativeStorageMigration.MigrationError.unsafeRestore) {
                _ = try NativeStorageMigration.restoreValues([key: data, forbidden: data], existing: [:])
            }
        }
    }

    @Test func malformedOrNewerWorksetsFailBeforeMutation() throws {
        let suite = "WorksetBackup.Unsupported.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let entry = WorksetEntry(profileID: UUID(), kind: .ssh)
        try WorksetStore(defaults: defaults).save(id: nil, name: "Original", entries: [entry])
        let original = try #require(defaults.data(forKey: key))
        var invalidSelection = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var extraFields = invalidSelection
        var items = try #require(extraFields["items"] as? [[String: Any]])
        var links = try #require(items[0]["entries"] as? [[String: Any]])
        links[0]["command"] = "not-a-profile-reference"
        items[0]["entries"] = links
        extraFields["items"] = items
        invalidSelection["selectedID"] = UUID().uuidString
        let malformed: [Any] = [
            "not data", Data("invalid".utf8), try JSONSerialization.data(withJSONObject: invalidSelection),
            Data(#"{"version":2,"sortOrder":"manual","items":[]}"#.utf8),
            try JSONSerialization.data(withJSONObject: extraFields)
        ]
        for bad in malformed {
            #expect(throws: NativeStorageMigration.MigrationError.unsafeRestore) {
                _ = try NativeStorageMigration.restoreValues([key: bad], existing: [:])
            }
            #expect(throws: NativeStorageMigration.MigrationError.unsafeRestore) {
                _ = try NativeStorageMigration.restoreValues([key: original], existing: [key: bad])
            }
            #expect(throws: NativeStorageMigration.MigrationError.unsafeRestore) {
                try NativeStorageMigration.applyRestore([key: bad], to: defaults)
            }
            #expect(defaults.data(forKey: key) == original)
            #expect(defaults.object(forKey: "SelectiveRemote.native032.restore.pending.v1") == nil)
        }
    }

    @Test(arguments: [false, true])
    func interruptedRestoreRecoversExactPreviousState(hadSets: Bool) throws {
        let previous = try JSONEncoder().encode(WorksetArchive())
        let incoming = try JSONEncoder().encode(WorksetArchive(sortOrder: .name))
        let defaults = InterruptedPreferences()
        if hadSets { defaults.values[key] = previous }
        try NativeStorageMigration.prepare(defaults)
        #expect(throws: NativeStorageMigration.MigrationError.incompleteWrite) {
            try NativeStorageMigration.applyRestore([key: incoming], to: defaults)
        }
        #expect(defaults.values[key] as? Data == incoming)
        defaults.interrupted = false
        defaults.allowRecovery = true
        try NativeStorageMigration.prepare(defaults)
        #expect(defaults.values[key] as? Data == (hadSets ? previous : nil))
        #expect(defaults.values["SelectiveRemote.native032.restore.pending.v1"] == nil)
    }

    private final class InterruptedPreferences: NativePreferencesAccess {
        var values: [String: Any] = [:]
        var interrupted = false
        var allowRecovery = false

        func dictionaryRepresentation() -> [String: Any] { values }
        func object(forKey key: String) -> Any? { values[key] }
        func synchronize() -> Bool { !interrupted }
        func set(_ value: Any?, forKey key: String) {
            guard !interrupted else { return }
            values[key] = value
            if key == WorksetArchive.storageKey && !allowRecovery { interrupted = true }
        }
    }
}
