import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Cloud runtime localization", .serialized)
struct CloudRuntimeLocalizationTests {
    @Test("Personal Vault sync persists a language-neutral known error")
    func persistsKnownErrorCode() {
        LocalizationTestLanguageLock.acquire()
        defer { LocalizationTestLanguageLock.release() }
        let defaults = UserDefaults.standard
        let languageKey = "SelectiveRemote.applicationLanguage.v1"
        let previousLanguage = defaults.object(forKey: languageKey)
        let previousError = defaults.object(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey)
        defer {
            if let previousLanguage { defaults.set(previousLanguage, forKey: languageKey) }
            else { defaults.removeObject(forKey: languageKey) }
            if let previousError { defaults.set(previousError, forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) }
            else { defaults.removeObject(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) }
        }

        defaults.set("russian", forKey: languageKey)
        SelectiveRemotePersonalVaultSyncStatus.recordError(SelectiveRemotePersonalVaultError.emptyLocalVault)
        #expect(defaults.string(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) == "personalVault.emptyLocalVault")
        #expect(SelectiveRemotePersonalVaultSyncStatus.message(for: defaults.string(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) ?? "") == "На этом Mac нет заполненных Hosts, Snippets или Forwarding для отправки.")

        defaults.set("english", forKey: languageKey)
        #expect(SelectiveRemotePersonalVaultSyncStatus.message(for: defaults.string(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) ?? "") == "This Mac has no populated Hosts, Snippets or Forwarding records to upload.")

        SelectiveRemotePersonalVaultSyncStatus.recordError(SelectiveRemotePersonalVaultError.uploadConflict(7))
        #expect(defaults.string(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) == "personalVault.uploadConflict:7")
        defaults.set("russian", forKey: languageKey)
        #expect(SelectiveRemotePersonalVaultSyncStatus.message(for: defaults.string(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) ?? "") == "Cloud Vault изменился до ревизии 7. Локальные данные не перезаписаны.")

        SelectiveRemotePersonalVaultSyncStatus.recordError(SelectiveRemotePersonalVaultImportError.conflicts([UUID()]))
        let conflict = defaults.string(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) ?? ""
        #expect(conflict == "personalVault.editConflict")
        #expect(SelectiveRemotePersonalVaultSyncStatus.message(for: conflict).contains("Черновик остался на этом Mac"))
        defaults.set("english", forKey: languageKey)
        #expect(SelectiveRemotePersonalVaultSyncStatus.message(for: conflict).contains("Your draft is still on this Mac"))
        defaults.set("russian", forKey: languageKey)

        SelectiveRemotePersonalVaultSyncStatus.recordError(SelectiveRemoteCloudError.personalVaultWriteUnsupported)
        let stored = defaults.string(forKey: SelectiveRemotePersonalVaultSyncStatus.errorKey) ?? ""
        #expect(stored == AppCopy.personalVaultWriteUnsupported)
        #expect(SelectiveRemotePersonalVaultSyncStatus.message(for: stored) == SyncIssue.personalVaultWriteUnsupported.message(english: false))
        defaults.set("english", forKey: languageKey)
        #expect(SelectiveRemotePersonalVaultSyncStatus.message(for: stored) == SyncIssue.personalVaultWriteUnsupported.message(english: true))
    }

    @Test("Team status re-renders after RU to EN switch")
    func teamStatusRendersCurrentLanguage() {
        #expect(SelectiveRemoteCloudTeamStatus.teamCreated.message(english: false) == "Команда создана.")
        #expect(SelectiveRemoteCloudTeamStatus.teamCreated.message(english: true) == "Team created.")
        #expect(SelectiveRemoteCloudTeamStatus.synchronized(received: 2, uploaded: 1, granted: 3).message(english: false) == "Team Vaults синхронизированы: получено 2, отправлено 1, предоставлено доступов 3.")
        #expect(SelectiveRemoteCloudTeamStatus.synchronized(received: 2, uploaded: 1, granted: 3).message(english: true) == "Team Vaults synchronized: 2 received, 1 uploaded, 3 access grants.")
    }

    @Test("Only an unnamed team invitation uses the localized fallback")
    func teamInvitationPreservesSuppliedName() {
        var invitation = SelectiveRemoteCloudTeamInvitation(
            id: UUID(), teamID: UUID(), teamName: nil, type: .username, targetUsername: nil,
            role: .viewer, status: "pending", createdAt: "", expiresAt: "", acceptanceURL: nil
        )
        #expect(invitation.displayTeamName(english: false) == "Команда")
        #expect(invitation.displayTeamName(english: true) == "Team")
        invitation.teamName = "Team Север"
        #expect(invitation.displayTeamName(english: false) == "Team Север")
        #expect(invitation.displayTeamName(english: true) == "Team Север")
    }
}
