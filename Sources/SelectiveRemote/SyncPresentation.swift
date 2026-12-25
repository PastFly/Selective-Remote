import Combine
import Foundation

enum SyncScope: Equatable, Sendable {
    case personal
    case team
}

enum SyncLifecycle: Equatable, Sendable {
    case security, error, conflict, offline, syncing, pending, synced, unknown
    case signedOut, locked, disabled, setupRequired, initialDownloadRequired

    var isFailure: Bool {
        self == .security || self == .error || self == .conflict
    }

    var priority: Int {
        switch self {
        case .security: 7
        case .error: 6
        case .conflict: 5
        case .offline: 4
        case .syncing: 3
        case .pending: 2
        case .synced: 1
        case .unknown, .signedOut, .locked, .disabled, .setupRequired, .initialDownloadRequired: 0
        }
    }

    func title(english: Bool) -> String {
        switch self {
        case .security: english ? "Action required" : "Требуется действие"
        case .error: english ? "Sync failed" : "Ошибка синхронизации"
        case .conflict: english ? "Conflict needs review" : "Конфликт требует проверки"
        case .offline: english ? "Offline" : "Нет сети"
        case .syncing: english ? "Checking…" : "Проверка…"
        case .pending: english ? "Changes awaiting confirmation" : "Изменения ожидают подтверждения"
        case .synced: english ? "Confirmed on this Mac" : "Подтверждено на этом Mac"
        case .unknown: english ? "Awaiting check" : "Ожидает проверки"
        case .signedOut: english ? "Sign in required" : "Требуется вход"
        case .locked: english ? "Unlock required" : "Требуется разблокировка"
        case .disabled: english ? "Sync disabled" : "Синхронизация выключена"
        case .setupRequired: english ? "Personal Vault needs setup" : "Нужно подключить личный Vault"
        case .initialDownloadRequired: english ? "Finish connecting Personal Vault" : "Нужно завершить подключение личного Vault"
        }
    }
}

enum SyncIssue: Equatable, Sendable {
    case vaultLocked, sessionExpired, keyOrWrapperMissing, rotationRequired
    case conflict, transientFailure, unknownFailure, writeTemporarilyUnavailable
    case personalVaultWriteUnsupported

    static func isWriteTemporarilyUnavailable(_ error: Error) -> Bool {
        guard let cloudError = error as? SelectiveRemoteCloudError,
              case .serviceError(503, "vault_write_temporarily_unavailable") = cloudError else { return false }
        return true
    }

    func message(english: Bool) -> String? {
        if self == .personalVaultWriteUnsupported {
            return UpdateLocalization.key(AppCopy.personalVaultWriteUnsupported, english: english)
        }
        guard self == .writeTemporarilyUnavailable else { return nil }
        return english
            ? "Writing to Cloud is temporarily unavailable to protect your data. Keep your local copies."
            : "Запись в Cloud временно недоступна для защиты данных. Сохраните локальные копии."
    }

    static func classifyPersonal(_ error: Error) -> Self {
        if error as? SelectiveRemoteCloudError == .personalVaultWriteUnsupported { return .personalVaultWriteUnsupported }
        if isWriteTemporarilyUnavailable(error) { return .writeTemporarilyUnavailable }
        if case .conflicts = error as? SelectiveRemotePersonalVaultImportError { return .conflict }
        if let error = error as? SelectiveRemotePersonalVaultError {
            switch error {
            case .uploadConflict, .remoteVaultNotEmpty, .legacyStorageNeedsReview: return .conflict
            case .invalidEnvelope, .cryptoFailure, .invalidRecoveryPhrase, .emptyLocalVault,
                 .legacyMigrationRequiresLocalData: return .unknownFailure
            }
        }
        if (error as? SelectiveRemoteCloudError)?.isAuthenticationLoss == true {
            return .sessionExpired
        }
        return .unknownFailure
    }
}

enum SyncMaterialization: Equatable, Sendable {
    case unknown, confirmed, hiddenFailClosed
}

struct SyncScopeSnapshot: Equatable, Sendable {
    let scope: SyncScope
    let lifecycle: SyncLifecycle
    let issue: SyncIssue?
    let lastConfirmedAt: Date?
    let appliedRevision: Int?
    let observedRemoteRevision: Int?
    let observedAt: Date?
    let pendingLocalChanges: Bool?
    let materialization: SyncMaterialization
    let checkedVaultCount: Int?
    let hasUnresolvedFailure: Bool

    init(scope: SyncScope, lifecycle: SyncLifecycle, issue: SyncIssue?,
         lastConfirmedAt: Date?, appliedRevision: Int?,
         observedRemoteRevision: Int?, observedAt: Date?,
         pendingLocalChanges: Bool?, materialization: SyncMaterialization,
         checkedVaultCount: Int? = nil, previousFailure: Bool = false) {
        self.scope = scope
        self.lifecycle = lifecycle
        self.issue = issue
        self.lastConfirmedAt = lastConfirmedAt
        self.appliedRevision = appliedRevision
        self.observedRemoteRevision = observedRemoteRevision
        self.observedAt = observedAt
        self.pendingLocalChanges = pendingLocalChanges
        self.materialization = materialization
        self.checkedVaultCount = checkedVaultCount
        // A check in progress isn't evidence of recovery. Keep this cue local
        // to the affected scope without changing its lifecycle or notifications.
        switch lifecycle {
        case .syncing, .pending, .unknown, .offline:
            hasUnresolvedFailure = previousFailure
        default:
            hasUnresolvedFailure = lifecycle.isFailure
        }
    }

    static func unknown(_ scope: SyncScope) -> Self {
        .init(scope: scope, lifecycle: .unknown, issue: nil, lastConfirmedAt: nil,
              appliedRevision: nil, observedRemoteRevision: nil, observedAt: nil,
              pendingLocalChanges: nil, materialization: .unknown,
              checkedVaultCount: nil)
    }
}

struct PersonalVaultImportDifference: Identifiable {
    let id: UUID
    let title: String
    let profileFields: [String]
    let credentials: [KeychainCredentialKind: SelectiveRemotePersonalVaultImportPlan.CredentialDifference]
    let deletedInCloud: Bool
}

@MainActor
final class SyncPresentationStore: ObservableObject {
    static let shared = SyncPresentationStore()

    @Published private(set) var personal = SyncScopeSnapshot.unknown(.personal)
    @Published private(set) var isPersonalVaultConnected = false
    @Published private(set) var team = SyncScopeSnapshot.unknown(.team)
    @Published private(set) var personalImportDifferences: [PersonalVaultImportDifference] = []
    @Published private(set) var unconfirmedSessionCleanup = false
    private(set) var generation = UUID()
    private var accountKey: String?
    private var activeTeamCycle: (token: UUID, generation: UUID)?
    private var activePersonalSetupCheck: (token: UUID, connectionVerified: Bool)?

    func reportUnconfirmedSessionCleanup() { unconfirmedSessionCleanup = true }
    func acknowledgeUnconfirmedSessionCleanup() { unconfirmedSessionCleanup = false }

    var hasUnresolvedFailure: Bool { personal.hasUnresolvedFailure || team.hasUnresolvedFailure }

    var aggregate: SyncLifecycle {
        let scopes = [personal.lifecycle, team.lifecycle]
        if let urgent = scopes.filter(\.isFailure)
            .max(by: { $0.priority < $1.priority }) { return urgent }
        for prerequisite in [SyncLifecycle.locked, .signedOut, .setupRequired, .initialDownloadRequired, .disabled] {
            if scopes.contains(prerequisite) { return prerequisite }
        }
        let highest = scopes.max { $0.priority < $1.priority } ?? .unknown
        return highest == .synced && !scopes.allSatisfy({ $0 == .synced })
            ? .unknown : highest
    }

    func setAccount(endpoint: String?, deviceID: String?) {
        let next = Self.accountKey(endpoint: endpoint, deviceID: deviceID)
        guard next != accountKey else { return }
        accountKey = next
        invalidateSession()
    }

    func invalidateSession() {
        generation = UUID()
        activeTeamCycle = nil
        activePersonalSetupCheck = nil
        isPersonalVaultConnected = false
        personalImportDifferences = []
        personal = .unknown(.personal)
        team = .unknown(.team)
    }

    func matchesAccount(endpoint: String, deviceID: String) -> Bool {
        accountKey != nil && accountKey == Self.accountKey(endpoint: endpoint, deviceID: deviceID)
    }

    private static func accountKey(endpoint: String?, deviceID: String?) -> String? {
        guard let endpoint, let deviceID else { return nil }
        let normalized = (try? SelectiveRemoteCloudEndpoint.normalized(endpoint))?.absoluteString
            ?? endpoint
        return "\(normalized)|\(deviceID.lowercased())"
    }

    func begin(_ scope: SyncScope) {
        guard scope != .personal || personalImportDifferences.isEmpty else { return }
        update(scope, lifecycle: .syncing, issue: nil, pending: nil)
    }

    func recordPersonalSuccess(revision: Int, generation expectedGeneration: UUID? = nil) {
        guard expectedGeneration == nil || expectedGeneration == generation else { return }
        isPersonalVaultConnected = true
        if !personalImportDifferences.isEmpty { personalImportDifferences = [] }
        let now = Date()
        personal = .init(scope: .personal, lifecycle: .synced, issue: nil,
                         lastConfirmedAt: now, appliedRevision: revision,
                         observedRemoteRevision: revision, observedAt: now,
                         pendingLocalChanges: false, materialization: .confirmed,
                         checkedVaultCount: nil)
    }

    func recordPersonalFailure(_ issue: SyncIssue) {
        if issue == .sessionExpired { isPersonalVaultConnected = false }
        update(.personal, lifecycle: issue == .conflict ? .conflict :
               [.vaultLocked, .sessionExpired, .keyOrWrapperMissing, .rotationRequired].contains(issue)
                    ? .security : .error,
               issue: issue, pending: personal.pendingLocalChanges)
    }

    func recordPersonalPending() {
        guard personalImportDifferences.isEmpty else { return }
        update(.personal, lifecycle: .pending, issue: nil, pending: true)
    }

    func recordPersonalUnknown() {
        guard personalImportDifferences.isEmpty else { return }
        update(.personal, lifecycle: .unknown, issue: nil,
               pending: personal.pendingLocalChanges)
    }

    func beginPersonalSetupCheck() -> UUID {
        let token = UUID()
        activePersonalSetupCheck = (token, false)
        return token
    }

    func recordPersonalSetupRequired(check: UUID, initialDownload: Bool = false) {
        guard let active = activePersonalSetupCheck, active.token == check else { return }
        activePersonalSetupCheck = nil
        if active.connectionVerified {
            if personal.lifecycle == .syncing { recordPersonalUnknown() }
            return
        }
        if initialDownload, !personalImportDifferences.isEmpty {
            // A prerequisite check has not compared the local and Cloud records.
            if personal.lifecycle != .conflict { recordPersonalFailure(.conflict) }
            return
        }
        if !personalImportDifferences.isEmpty { personalImportDifferences = [] }
        setPrerequisite(.personal, lifecycle: initialDownload ? .initialDownloadRequired : .setupRequired)
    }

    func recordPersonalImportConflict(
        _ differences: [PersonalVaultImportDifference], endpoint: String, deviceID: String, generation: UUID,
        check: UUID? = nil
    ) {
        guard generation == self.generation, matchesAccount(endpoint: endpoint, deviceID: deviceID),
              !differences.isEmpty else { return }
        if let check {
            guard let active = activePersonalSetupCheck, active.token == check, !active.connectionVerified
            else { return }
        }
        activePersonalSetupCheck?.connectionVerified = true
        personalImportDifferences = differences
        recordPersonalFailure(.conflict)
    }

    func recordPersonalImportApplied(endpoint: String, deviceID: String, generation: UUID) {
        guard generation == self.generation, matchesAccount(endpoint: endpoint, deviceID: deviceID),
              !personalImportDifferences.isEmpty else { return }
        personalImportDifferences = []
        if personal.lifecycle == .conflict { recordPersonalUnknown() }
    }

    func recordPersonalVaultConnected(endpoint: String, deviceID: String, generation: UUID) {
        guard generation == self.generation, matchesAccount(endpoint: endpoint, deviceID: deviceID) else { return }
        isPersonalVaultConnected = true
        // Inventory verified the current Vault and key while a sync check may
        // still be returning an earlier missing-key result.
        activePersonalSetupCheck?.connectionVerified = true
        if [.setupRequired, .initialDownloadRequired].contains(personal.lifecycle) {
            recordPersonalUnknown()
        }
    }

    func beginTeamCycle(token: UUID) {
        activeTeamCycle = (token, generation)
        begin(.team)
    }

    func completeTeamCycle(_ report: SelectiveRemoteTeamVaultAutoSyncReport,
                           token: UUID) {
        guard activeTeamCycle?.token == token,
              activeTeamCycle?.generation == generation else { return }
        activeTeamCycle = nil
        recordTeamReport(report)
    }

    func failTeamCycle(token: UUID) {
        guard activeTeamCycle?.token == token,
              activeTeamCycle?.generation == generation else { return }
        activeTeamCycle = nil
        recordTeamFailure()
    }

    func recordTeamReport(_ report: SelectiveRemoteTeamVaultAutoSyncReport) {
        let lifecycle: SyncLifecycle
        let issue: SyncIssue?
        if report.rotations > 0 || report.pendingWrappers > 0 {
            lifecycle = .security
            issue = report.rotations > 0 ? .rotationRequired : .keyOrWrapperMissing
        } else if report.failures > 0 {
            lifecycle = .error
            issue = report.writeTemporarilyUnavailable ? .writeTemporarilyUnavailable : .unknownFailure
        } else if report.conflicts > 0 {
            lifecycle = .conflict
            issue = .conflict
        } else if report.scannedVaults > 0 &&
                  report.synchronizedVaults + report.uploadedVaults + report.emptyVaults
                    == report.scannedVaults {
            lifecycle = .synced
            issue = nil
        } else {
            lifecycle = .unknown
            issue = nil
        }
        let now = Date()
        team = .init(scope: .team, lifecycle: lifecycle, issue: issue,
                     lastConfirmedAt: lifecycle == .synced ? now : team.lastConfirmedAt,
                     appliedRevision: nil,
                     observedRemoteRevision: nil, observedAt: now,
                     pendingLocalChanges: lifecycle == .synced ? false : nil,
                     materialization: report.pendingWrappers > 0 || report.rotations > 0
                        ? .hiddenFailClosed : lifecycle == .synced ? .confirmed : .unknown,
                     checkedVaultCount: report.scannedVaults > 0 ? report.scannedVaults : nil,
                     previousFailure: team.hasUnresolvedFailure)
    }

    func recordTeamFailure(_ issue: SyncIssue = .unknownFailure) {
        update(.team, lifecycle: .error, issue: issue, pending: nil)
    }

    func setPrerequisite(_ scope: SyncScope, lifecycle: SyncLifecycle) {
        guard [.signedOut, .locked, .disabled, .setupRequired, .initialDownloadRequired, .unknown].contains(lifecycle)
        else { return }
        if scope == .personal, [.signedOut, .setupRequired, .initialDownloadRequired].contains(lifecycle) {
            isPersonalVaultConnected = false
        }
        update(scope, lifecycle: lifecycle, issue: nil, pending: nil)
    }

    func retry(_ scope: SyncScope) {
        let snapshot = scope == .personal ? personal : team
        guard ![.syncing, .signedOut, .locked, .disabled, .setupRequired, .initialDownloadRequired].contains(snapshot.lifecycle),
              scope != .personal || snapshot.lifecycle != .conflict || personalImportDifferences.isEmpty else { return }
        begin(scope)
        NotificationCenter.default.post(
            name: scope == .personal ? .selectiveRemotePersonalVaultSyncNow :
                .selectiveRemoteTeamVaultSyncNow,
            object: nil
        )
    }

    private func update(_ scope: SyncScope, lifecycle: SyncLifecycle,
                        issue: SyncIssue?, pending: Bool?) {
        let old = scope == .personal ? personal : team
        let next = SyncScopeSnapshot(scope: scope, lifecycle: lifecycle, issue: issue,
                                     lastConfirmedAt: old.lastConfirmedAt,
                                     appliedRevision: old.appliedRevision,
                                     observedRemoteRevision: old.observedRemoteRevision,
                                     observedAt: Date(), pendingLocalChanges: pending,
                                     materialization: old.materialization,
                                     checkedVaultCount: old.checkedVaultCount,
                                     previousFailure: old.hasUnresolvedFailure)
        if scope == .personal { personal = next } else { team = next }
    }
}
