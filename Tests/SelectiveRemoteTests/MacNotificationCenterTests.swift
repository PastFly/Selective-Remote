import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Mac Notification Center")
@MainActor
struct MacNotificationCenterTests {
    private let local = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let accountA = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let accountB = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    private let profile = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    private let at = Date(timeIntervalSince1970: 1_790_621_600)

    @Test("Account change hides account issues while local host identity remains visible")
    func accountIsolation() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let center = MacNotificationCenter(defaults: defaults, installationID: local)
        center.setAccount(accountA)
        let sync = SyncPresentationStore()
        sync.recordPersonalFailure(.conflict)
        center.applySyncSnapshot(sync.personal, at: at)
        center.observeHostIdentity(profileID: profile, at: at)
        #expect(center.attentionCount == 2)
        center.setAccount(accountB)
        #expect(center.items.map(\.kind) == [.hostIdentity])
        center.setAccount(accountA)
        #expect(center.attentionCount == 2)
    }

    @Test("Cloud retries do not duplicate or re-notify until confirmed recovery")
    func cloudRetryNotification() throws {
        let suite = "SelectiveRemote.notification-retry.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = MacNotificationCenter(defaults: defaults, installationID: local)
        center.setAccount(accountA)
        let sync = SyncPresentationStore()

        sync.begin(.personal)
        center.applySyncSnapshot(sync.personal, at: at)
        #expect(center.items.isEmpty)
        sync.recordPersonalFailure(.transientFailure)
        center.applySyncSnapshot(sync.personal, at: at.addingTimeInterval(1))
        let failure = try #require(center.items.first)
        #expect(failure.kind == .syncError && center.unreadCount == 1)
        center.markRead(failure.id, at: at.addingTimeInterval(2))

        sync.begin(.personal)
        center.applySyncSnapshot(sync.personal, at: at.addingTimeInterval(3))
        sync.recordPersonalFailure(.transientFailure)
        center.applySyncSnapshot(sync.personal, at: at.addingTimeInterval(4))
        #expect(center.items.map(\.id) == [failure.id])
        #expect(center.unreadCount == 0 && center.attentionCount == 1)

        sync.recordPersonalSuccess(revision: 1)
        center.applySyncSnapshot(sync.personal, at: at.addingTimeInterval(5))
        #expect(center.unreadCount == 0 && center.attentionCount == 0)
        sync.recordPersonalFailure(.transientFailure)
        center.applySyncSnapshot(sync.personal, at: at.addingTimeInterval(6))
        #expect(center.items.filter { $0.resolvedAt == nil }.count == 1)
        #expect(center.unreadCount == 1)
    }

    @Test("The same user UUID on another Cloud endpoint cannot load prior account cues")
    func endpointIsolation() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set("https://one.example", forKey: "SelectiveRemote.cloud.endpoint.v1")
        let center = MacNotificationCenter(defaults: defaults, installationID: local)
        center.setAccount(accountA)
        center.reconcileDevices([profile], at: at)
        #expect(center.attentionCount == 1)

        defaults.set("https://two.example", forKey: "SelectiveRemote.cloud.endpoint.v1")
        center.setAccount(accountA)
        #expect(center.attentionCount == 0)

        defaults.set("https://one.example", forKey: "SelectiveRemote.cloud.endpoint.v1")
        center.setAccount(accountA)
        #expect(center.attentionCount == 1)
    }

    @Test("An explicit session reset invalidates pending work even before an account is selected")
    func nilSessionResetAdvancesRevision() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let center = MacNotificationCenter(defaults: defaults, installationID: local)
        let before = center.sessionRevision
        center.setAccount(nil)
        #expect(center.sessionRevision != before)
    }

    @Test("Invitation stays active when read and resolves only on fresh pending list")
    func invitationRead() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let center = MacNotificationCenter(defaults: defaults, installationID: local)
        center.setAccount(accountA)
        center.reconcileInvitations([(id: accountB, teamID: profile)], at: at)
        let id = center.items[0].id
        center.markRead(id, at: at.addingTimeInterval(1))
        #expect(center.attentionCount == 1)
        #expect(center.unreadCount == 0)
        center.reconcileInvitations([], at: at.addingTimeInterval(2))
        #expect(center.attentionCount == 0)
    }

    @Test("Device requests share a badge and clearing survives refresh and relaunch")
    func clearDeviceRequests() {
        let suite = "SelectiveRemote.notification-clear.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = MacNotificationCenter(defaults: defaults, installationID: local)
        first.setAccount(accountA)
        first.reconcileDevices([profile, accountB, profile], at: at)
        #expect(first.items.count == 2)
        #expect(first.attentionCount == 1)
        #expect(first.unreadCount == 1)

        first.clear(at: at.addingTimeInterval(1))
        let reloaded = MacNotificationCenter(defaults: defaults, installationID: local)
        reloaded.setAccount(accountA)
        reloaded.reconcileDevices([accountB, profile], at: at.addingTimeInterval(2))
        #expect(reloaded.items.isEmpty)
        #expect(reloaded.unreadCount == 0)

        let newRequest = UUID()
        reloaded.reconcileDevices([newRequest], complete: false, at: at.addingTimeInterval(3))
        #expect(reloaded.items.map(\.sourceID) == [newRequest.uuidString])
        #expect(reloaded.attentionCount == 1)

        reloaded.reconcileDevices([profile, accountB, newRequest], at: at.addingTimeInterval(4))
        #expect(reloaded.items.map(\.sourceID) == [newRequest.uuidString])
        #expect(reloaded.unreadCount == 1)
    }

    @Test("Read state survives local persistence without storing host details")
    func readPersistence() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let center = MacNotificationCenter(defaults: defaults, installationID: local)
        center.observeHostIdentity(profileID: profile, at: at)
        center.markRead(center.items[0].id, at: at.addingTimeInterval(1))
        let reloaded = MacNotificationCenter(defaults: defaults, installationID: local)
        #expect(reloaded.attentionCount == 1)
        #expect(reloaded.unreadCount == 0)
        let stored = defaults.data(forKey: "SelectiveRemote.notifications.local.v1") ?? Data()
        #expect(!String(decoding: stored, as: UTF8.self).contains("fingerprint"))
    }

    @Test("Personal conflict advice follows the Sync Center route without promising a resolver")
    func personalConflictGuidance() {
        let issue = NotificationKind.conflict
        #expect(issue.detail(english: true, group: .syncPersonal).contains("web version"))
        #expect(issue.detail(english: false, group: .syncPersonal).contains("в браузере"))
        for english in [true, false] {
            #expect(issue.detail(english: english, group: .syncTeamAggregate) == issue.detail(english: english))
            #expect(issue.detail(english: english, resolved: true, group: .syncPersonal)
                == issue.detail(english: english, resolved: true))
        }
    }

    @Test("Mac labels use typed kind and current language")
    func localizedLabels() {
        #expect(NotificationKind.deviceApproval.title(english: true) == "Device waiting for approval")
        #expect(NotificationKind.deviceApproval.title(english: false) == "Устройство ожидает одобрения")
        #expect(NotificationKind.hostIdentity.actionTitle(english: true) == "Review Host Key")
        #expect(NotificationKind.failClosed.detail(english: false) == "Командные Vaults остаются безопасно скрытыми.")
    }

    @Test("Cloud device decoder returns only pending IDs and never projects public keys")
    func pendingDeviceIDs() throws {
        let json = """
        {"devices":[
          {"id":"44444444-4444-4444-8444-444444444444","name":"Private Mac","platform":"macOS","app_version":"1","created_at":"2026-09-28","last_seen_at":null,"revoked_at":null,"key_registered":true,"key_approved_at":null,"public_key_algorithm":"P-256","public_key":"SECRET"},
          {"id":"33333333-3333-4333-8333-333333333333","name":"Web","platform":"web","app_version":"1","created_at":"2026-09-28","last_seen_at":null,"revoked_at":null,"key_registered":true,"key_approved_at":"2026-09-28","public_key_algorithm":"P-256","public_key":"SECRET"}
        ]}
        """
        #expect(try SelectiveRemoteCloudAPIClient.pendingDeviceIDs(from: Data(json.utf8)) == [profile])
    }
}
