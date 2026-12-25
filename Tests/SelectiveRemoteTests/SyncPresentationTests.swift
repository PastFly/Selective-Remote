import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Sync presentation")
@MainActor
struct SyncPresentationTests {
    @Test("A retry is not a recovery and each scope clears only its own failure")
    func cloudIndicatorRecovery() {
        let store = SyncPresentationStore()
        store.begin(.personal)
        store.recordPersonalPending()
        store.recordTeamReport(.init())
        #expect(!store.hasUnresolvedFailure)

        store.recordPersonalFailure(.transientFailure)
        for _ in 0..<3 {
            store.begin(.personal)
            #expect(store.aggregate == .syncing)
            #expect(store.hasUnresolvedFailure)
            store.recordPersonalFailure(.transientFailure)
        }
        store.recordPersonalPending()
        store.recordPersonalUnknown()
        #expect(store.hasUnresolvedFailure)
        store.recordTeamReport(.init(scannedVaults: 1, pendingWrappers: 1))
        let token = UUID()
        store.beginTeamCycle(token: token)
        store.recordPersonalSuccess(revision: 2)
        #expect(store.hasUnresolvedFailure)
        store.completeTeamCycle(.init(), token: token)
        #expect(store.hasUnresolvedFailure)
        store.recordTeamReport(.init(scannedVaults: 1, synchronizedVaults: 1))
        #expect(!store.hasUnresolvedFailure)

        store.recordPersonalFailure(.conflict)
        store.begin(.personal)
        #expect(store.hasUnresolvedFailure)
        store.setPrerequisite(.personal, lifecycle: .disabled)
        #expect(!store.hasUnresolvedFailure)
        store.recordTeamFailure()
        store.begin(.team)
        store.invalidateSession()
        #expect(!store.hasUnresolvedFailure)
    }

    @Test("An unconfirmed session cleanup remains visible across account changes")
    func cleanupWarningSurvivesAccountChanges() {
        let store = SyncPresentationStore()
        store.reportUnconfirmedSessionCleanup()
        store.invalidateSession()
        store.setAccount(endpoint: "https://example.invalid", deviceID: UUID().uuidString)
        #expect(store.unconfirmedSessionCleanup)
        store.acknowledgeUnconfirmedSessionCleanup()
        #expect(!store.unconfirmedSessionCleanup)
    }

    @Test("Aggregate preserves the most urgent scope")
    func aggregatePriority() {
        let store = SyncPresentationStore()
        store.recordPersonalSuccess(revision: 3)
        store.recordTeamReport(.init(scannedVaults: 2, failures: 1))
        #expect(store.aggregate == .error)
        store.recordTeamReport(.init(scannedVaults: 2, conflicts: 1))
        #expect(store.aggregate == .conflict)
        store.recordTeamReport(.init(scannedVaults: 2, pendingWrappers: 1))
        #expect(store.aggregate == .security)
    }

    @Test("A confirmed Team cannot hide a locked or signed-out Personal Vault")
    func aggregatePrerequisite() {
        let store = SyncPresentationStore()
        store.recordTeamReport(.init(scannedVaults: 1, synchronizedVaults: 1))
        store.setPrerequisite(.personal, lifecycle: .locked)
        #expect(store.aggregate == .locked)
        store.setPrerequisite(.personal, lifecycle: .signedOut)
        #expect(store.aggregate == .signedOut)
    }

    @Test("Personal conflict stays scoped and outranks a confirmed Team")
    func personalConflict() {
        let store = SyncPresentationStore()
        store.recordTeamReport(.init(scannedVaults: 1, synchronizedVaults: 1))
        store.recordPersonalFailure(.conflict)
        #expect(store.personal.lifecycle == .conflict)
        #expect(store.team.lifecycle == .synced)
        #expect(store.aggregate == .conflict)
    }

    @Test("Crypto failure is not mislabeled as a missing wrapper")
    func cryptoFailureCategory() {
        #expect(SyncIssue.classifyPersonal(SelectiveRemotePersonalVaultError.cryptoFailure) == .unknownFailure)
        #expect(SyncIssue.classifyPersonal(SelectiveRemotePersonalVaultError.uploadConflict(2)) == .conflict)
    }

    @Test("Write stop remains typed for Personal and Team without misclassifying other errors")
    func writeStopPresentation() {
        let stop = SelectiveRemoteCloudError.serviceError(503, "vault_write_temporarily_unavailable")
        #expect(SyncIssue.classifyPersonal(stop) == .writeTemporarilyUnavailable)
        #expect(SyncIssue.classifyPersonal(SelectiveRemoteCloudError.serviceError(400, "vault_write_temporarily_unavailable")) == .unknownFailure)
        #expect(SyncIssue.classifyPersonal(SelectiveRemoteCloudError.serviceError(503, "other")) == .unknownFailure)
        let store = SyncPresentationStore()
        store.recordPersonalFailure(.classifyPersonal(stop))
        #expect(store.personal.issue == .writeTemporarilyUnavailable)
        #expect(store.personal.lifecycle == .error)
        var report = SelectiveRemoteTeamVaultAutoSyncReport(scannedVaults: 1, failures: 1)
        report.recordWriteStop(SelectiveRemoteCloudError.serviceError(400, "vault_write_temporarily_unavailable"))
        report.recordWriteStop(SelectiveRemoteCloudError.serviceError(503, "other"))
        #expect(!report.writeTemporarilyUnavailable)
        report.recordWriteStop(stop)
        store.recordTeamReport(report)
        #expect(store.team.issue == .writeTemporarilyUnavailable)
        #expect(store.team.lifecycle == .error)
        #expect(SyncIssue.writeTemporarilyUnavailable.message(english: true)?.contains("temporarily unavailable") == true)
        #expect(SyncIssue.writeTemporarilyUnavailable.message(english: false)?.contains("временно недоступна") == true)
    }

    @Test("Devices recovery route drops inherited query and fragment")
    func devicesRoute() {
        let endpoint = URL(string: "https://cloud.example.test/base?token=secret#fragment")!
        let url = SelectiveRemoteCloudPortalURL.devices(endpoint: endpoint)
        #expect(url?.absoluteString == "https://cloud.example.test/app/devices")
    }

    @Test("A report with no session cannot claim synchronization")
    func zeroReportUnknown() {
        let store = SyncPresentationStore()
        store.recordTeamReport(.init())
        #expect(store.team.lifecycle == .unknown)
        #expect(store.team.appliedRevision == nil)
        #expect(store.team.pendingLocalChanges == nil)
        #expect(store.team.materialization == .unknown)
    }

    @Test("Account switch discards live state and old global history")
    func accountSwitchInvalidates() {
        let store = SyncPresentationStore()
        store.setAccount(endpoint: "https://one.example", deviceID: "one")
        store.recordPersonalSuccess(revision: 7)
        store.setAccount(endpoint: "https://two.example", deviceID: "two")
        #expect(store.personal.lifecycle == .unknown)
        #expect(store.personal.appliedRevision == nil)
        #expect(store.personal.lastConfirmedAt == nil)
        #expect(!store.matchesAccount(endpoint: "https://one.example", deviceID: "one"))
        #expect(store.matchesAccount(endpoint: "https://two.example", deviceID: "two"))
    }

    @Test("Session reset rejects an in-flight confirmation on the same device")
    func sessionResetInvalidatesGeneration() {
        let store = SyncPresentationStore()
        store.setAccount(endpoint: "https://one.example", deviceID: "same-device")
        let oldGeneration = store.generation
        let oldCycle = UUID()
        store.beginTeamCycle(token: oldCycle)
        store.invalidateSession()
        store.recordPersonalSuccess(revision: 7, generation: oldGeneration)
        store.completeTeamCycle(.init(scannedVaults: 1, synchronizedVaults: 1), token: oldCycle)
        #expect(store.generation != oldGeneration)
        #expect(store.personal.lifecycle == .unknown)
        #expect(store.team.lifecycle == .unknown)
    }

    @Test("Retry routes to the exact existing scope notification once")
    func scopedRetry() {
        let store = SyncPresentationStore()
        let personal = SyncNotificationCounter()
        let team = SyncNotificationCounter()
        let p = NotificationCenter.default.addObserver(forName: .selectiveRemotePersonalVaultSyncNow, object: nil, queue: nil) { _ in personal.increment() }
        let t = NotificationCenter.default.addObserver(forName: .selectiveRemoteTeamVaultSyncNow, object: nil, queue: nil) { _ in team.increment() }
        defer { NotificationCenter.default.removeObserver(p); NotificationCenter.default.removeObserver(t) }
        store.retry(.personal)
        store.retry(.personal)
        #expect(personal.value == 1)
        #expect(team.value == 0)
        store.retry(.team)
        #expect(team.value == 1)
    }

    @Test("Complete Team cycle confirms aggregate without inventing a revision")
    func materializationEvidence() {
        let store = SyncPresentationStore()
        store.recordTeamReport(.init(scannedVaults: 1, synchronizedVaults: 1))
        #expect(store.team.lifecycle == .synced)
        #expect(store.team.materialization == .confirmed)
        #expect(store.team.lastConfirmedAt != nil)
        #expect(store.team.appliedRevision == nil)
        #expect(store.team.checkedVaultCount == 1)
        store.recordTeamReport(.init(scannedVaults: 1, pendingWrappers: 1))
        #expect(store.team.lifecycle == .security)
        #expect(store.team.materialization == .hiddenFailClosed)
    }

    @Test("Incomplete Team cycle stays unknown")
    func incompleteTeamCycle() {
        let store = SyncPresentationStore()
        store.recordTeamReport(.init(scannedVaults: 2, synchronizedVaults: 1))
        #expect(store.team.lifecycle == .unknown)
        #expect(store.team.materialization == .unknown)
        #expect(store.team.pendingLocalChanges == nil)
    }

    @Test("A confirmed Team does not hide Personal Vault setup")
    func personalSetupRemainsVisible() {
        let store = SyncPresentationStore()
        store.recordTeamReport(.init(scannedVaults: 3, synchronizedVaults: 3))
        store.setPrerequisite(.personal, lifecycle: .setupRequired)

        #expect(store.aggregate == .setupRequired)
        #expect(store.team.lifecycle == .synced)
        #expect(store.team.checkedVaultCount == 3)
        store.retry(.personal)
        #expect(store.personal.lifecycle == .setupRequired)
    }

    @Test("Settings clears obsolete Personal Vault setup without confirming a sync")
    func connectedVaultSupersedesAnOlderSetupCheck() {
        let store = SyncPresentationStore()
        let endpoint = "https://cloud.example.test"
        let deviceID = UUID().uuidString
        store.setAccount(endpoint: endpoint, deviceID: deviceID)
        store.recordTeamReport(.init(scannedVaults: 3, synchronizedVaults: 3))
        let check = store.beginPersonalSetupCheck()
        store.recordPersonalSetupRequired(check: check)
        #expect(store.aggregate == .setupRequired)

        store.recordPersonalVaultConnected(endpoint: endpoint, deviceID: deviceID, generation: store.generation)
        store.recordPersonalSetupRequired(check: check)
        #expect(store.personal.lifecycle == .unknown)
        #expect(store.aggregate == .unknown)
        #expect(store.personal.lastConfirmedAt == nil)
        #expect(store.isPersonalVaultConnected)
        #expect(store.team.lifecycle == .synced)

        store.recordPersonalSetupRequired(check: store.beginPersonalSetupCheck())
        #expect(store.personal.lifecycle == .setupRequired)
        #expect(!store.isPersonalVaultConnected)
    }

    @Test("Connection evidence from a different session or device keeps setup visible")
    func staleConnectionDoesNotResolvePersonalSetup() {
        let store = SyncPresentationStore()
        let endpoint = "https://cloud.example.test"
        let deviceID = UUID().uuidString
        store.setAccount(endpoint: endpoint, deviceID: deviceID)
        let oldGeneration = store.generation
        store.invalidateSession()
        store.recordPersonalSetupRequired(check: store.beginPersonalSetupCheck())

        store.recordPersonalVaultConnected(endpoint: endpoint, deviceID: deviceID, generation: oldGeneration)
        store.recordPersonalVaultConnected(endpoint: endpoint, deviceID: UUID().uuidString, generation: store.generation)
        #expect(store.personal.lifecycle == .setupRequired)
        #expect(!store.isPersonalVaultConnected)
    }

    @Test("Two initial import conflicts survive background checks beside confirmed Team Vaults")
    func initialImportConflictsSurviveBackgroundChecks() {
        let store = SyncPresentationStore()
        let endpoint = "https://cloud.example.test"
        let deviceID = UUID().uuidString
        store.setAccount(endpoint: endpoint, deviceID: deviceID)
        store.recordTeamReport(.init(scannedVaults: 3, synchronizedVaults: 3))
        let earlierCheck = store.beginPersonalSetupCheck()
        let differences = ["Example SSH host", "Example forwarding rule"].map {
            PersonalVaultImportDifference(id: UUID(), title: $0, profileFields: [],
                                          credentials: [:], deletedInCloud: false)
        }

        store.recordPersonalImportConflict(differences, endpoint: endpoint, deviceID: deviceID, generation: store.generation)
        store.recordPersonalSetupRequired(check: earlierCheck)
        store.begin(.personal)
        store.recordPersonalPending()
        store.recordPersonalUnknown()
        store.recordPersonalSetupRequired(check: store.beginPersonalSetupCheck(), initialDownload: true)

        #expect(store.personal.lifecycle == .conflict)
        #expect(store.aggregate == .conflict)
        #expect(store.personalImportDifferences.map(\.id) == differences.map(\.id))
        #expect(store.personal.lastConfirmedAt == nil)
        #expect(store.team.lifecycle == .synced)

        store.recordPersonalVaultConnected(endpoint: endpoint, deviceID: deviceID, generation: store.generation)
        #expect(store.personal.lifecycle == .conflict)
        #expect(store.personalImportDifferences.count == 2)
        store.recordPersonalImportApplied(endpoint: endpoint, deviceID: deviceID, generation: store.generation)
        #expect(store.personal.lifecycle == .unknown)
        #expect(store.personalImportDifferences.isEmpty)
        #expect(store.personal.lastConfirmedAt == nil)
    }

    @Test("Import conflict details cannot cross a device or session change")
    func staleInitialImportConflictIsRejected() {
        let store = SyncPresentationStore()
        let endpoint = "https://cloud.example.test"
        let deviceID = UUID().uuidString
        let difference = PersonalVaultImportDifference(id: UUID(), title: "Example",
                                                       profileFields: [], credentials: [:], deletedInCloud: false)
        store.setAccount(endpoint: endpoint, deviceID: deviceID)
        let oldGeneration = store.generation
        store.recordPersonalImportConflict([difference], endpoint: endpoint, deviceID: deviceID, generation: oldGeneration)
        #expect(store.personalImportDifferences.count == 1)

        store.invalidateSession()
        store.recordPersonalSetupRequired(check: store.beginPersonalSetupCheck(), initialDownload: true)
        store.recordPersonalImportConflict([difference], endpoint: endpoint, deviceID: deviceID, generation: oldGeneration)
        store.recordPersonalImportConflict([difference], endpoint: endpoint, deviceID: UUID().uuidString, generation: store.generation)
        #expect(store.personal.lifecycle == .initialDownloadRequired)
        #expect(store.personalImportDifferences.isEmpty)
    }

    @Test("An obsolete setup result ends its in-flight check")
    func obsoleteSetupFinishesChecking() {
        let store = SyncPresentationStore()
        let endpoint = "https://cloud.example.test"
        let deviceID = UUID().uuidString
        store.setAccount(endpoint: endpoint, deviceID: deviceID)
        let check = store.beginPersonalSetupCheck()
        store.begin(.personal)
        store.recordPersonalVaultConnected(endpoint: endpoint, deviceID: deviceID, generation: store.generation)

        #expect(store.personal.lifecycle == .syncing)
        store.recordPersonalSetupRequired(check: check)
        #expect(store.personal.lifecycle == .unknown)
        #expect(store.personal.lastConfirmedAt == nil)

        let superseded = store.beginPersonalSetupCheck()
        let current = store.beginPersonalSetupCheck()
        store.begin(.personal)
        store.recordPersonalSetupRequired(check: superseded)
        #expect(store.personal.lifecycle == .syncing)
        store.recordPersonalSetupRequired(check: current)
        #expect(store.personal.lifecycle == .setupRequired)
    }

    @Test("Lifecycle has distinct Russian and English labels")
    func localizedLabels() {
        #expect(SyncLifecycle.security.title(english: true) == "Action required")
        #expect(SyncLifecycle.security.title(english: false) == "Требуется действие")
        #expect(SyncLifecycle.unknown.title(english: true) == "Awaiting check")
        #expect(SyncLifecycle.unknown.title(english: false) == "Ожидает проверки")
    }
}

private final class SyncNotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
