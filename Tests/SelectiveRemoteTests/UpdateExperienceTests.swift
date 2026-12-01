import Foundation
import Testing
@testable import SelectiveRemote

struct UpdateExperienceTests {
    private func repositorySource(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test func notificationPolicyNotifiesForANewVersion() {
        #expect(UpdateNotificationPolicy.shouldNotify(
            version: "0.21.5",
            seenVersion: nil,
            lastVersion: "0.21.4",
            lastDate: Date(),
            now: Date()
        ))
    }

    @Test func notificationPolicySuppressesRepeatedNotificationWithinADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(!UpdateNotificationPolicy.shouldNotify(
            version: "0.21.5",
            seenVersion: nil,
            lastVersion: "0.21.5",
            lastDate: now.addingTimeInterval(-60 * 60),
            now: now
        ))
    }

    @Test func notificationPolicyAllowsSameVersionAfterADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(UpdateNotificationPolicy.shouldNotify(
            version: "0.21.5",
            seenVersion: nil,
            lastVersion: "0.21.5",
            lastDate: now.addingTimeInterval(-(25 * 60 * 60)),
            now: now
        ))
    }

    @Test func notificationPolicySuppressesVersionAlreadySeenInUpdateUI() {
        #expect(!UpdateNotificationPolicy.shouldNotify(
            version: "0.21.5",
            seenVersion: "0.21.5",
            lastVersion: "0.21.4",
            lastDate: nil,
            now: Date()
        ))
    }

    @Test("Manual update download uses a native save panel and keeps Settings open")
    func manualUpdateDestinationAndProgressRegression() throws {
        let model = try repositorySource("Sources/SelectiveRemote/AppModel.swift")
        let installer = try repositorySource("Sources/SelectiveRemote/UpdateInstaller.swift")
        let installationScript = try repositorySource(
            "Sources/SelectiveRemote/UpdatePublisherVerification.swift"
        )
        let view = try repositorySource("Sources/SelectiveRemote/UpdateExperienceView.swift")
        let app = try repositorySource("Sources/SelectiveRemote/SelectiveRemoteApp.swift")
        let strings = try repositorySource("Resources/en.lproj/Localizable.strings")

        #expect(model.contains("func downloadAvailableUpdateChoosingDestination()"))
        #expect(model.contains("let panel = NSSavePanel()"))
        #expect(model.contains("panel.allowedContentTypes = [.diskImage]"))
        #expect(model.contains("downloadedUpdateUsesCustomDestination = userSelectedDestination"))
        #expect(model.contains("func chooseAutomaticUpdateDownloadDirectory()"))
        #expect(model.contains("SelectiveRemote.update.autoDownloadDirectory.v1"))
        #expect(model.contains("destinationURL != nil"))
        #expect(installer.contains("destinationURL requestedDestinationURL: URL? = nil"))
        #expect(installer.contains("requestedDestinationURL.standardizedFileURL"))
        #expect(view.contains("Button(\"Сохранить DMG…\")"))
        #expect(view.contains("Пользовательский каталог · DMG сохраняется после установки"))
        #expect(view.contains("Место автоматической загрузки"))
        #expect(view.contains("Использовать системный каталог"))
        #expect(model.contains("retention: downloadedUpdateUsesCustomDestination"))
        #expect(installationScript.contains("if [ \"$CLEANUP_DMG\" = \"1\" ]; then"))
        #expect(app.contains("preventsClosing: model.isUpdateOperationInProgress"))
        for key in [
            "Автоматически загружать найденные обновления",
            "Место автоматической загрузки",
            "Выбрать пользовательский каталог…",
            "Использовать системный каталог"
        ] {
            #expect(strings.contains("\"\(key)\" ="))
        }
    }

    @Test("Only updater-managed DMGs are removed after installation")
    func updateDMGRetentionPolicy() {
        #expect(UpdateDMGRetention.removeAfterInstallation.removesDMG)
        #expect(!UpdateDMGRetention.keepAfterInstallation.removesDMG)
    }

    @Test("Channel changes invalidate earlier checks, downloads, and installation requests")
    func updateChannelPickerInvalidatesPriorRequests() throws {
        let model = try repositorySource("Sources/SelectiveRemote/AppModel.swift")
        let view = try repositorySource("Sources/SelectiveRemote/UpdateExperienceView.swift")

        #expect(view.contains(".tag(UpdateChannel.stable)"))
        #expect(view.contains(".tag(UpdateChannel.prerelease)"))
        #expect(view.contains("model.selectUpdateChannel($0)"))
        #expect(model.contains("func selectUpdateChannel(_ channel: UpdateChannel)"))
        #expect(model.contains("updateChannelGeneration = UUID()"))
        #expect(model.contains("updateRequestTask?.cancel()"))
        #expect(model.contains("updateDownloadTask?.cancel()"))
        #expect(model.contains("channel: channel,"))
        #expect(model.contains("self.updateChannelGeneration == generation"))
    }

    @Test("Automatic updates wait for idle and require separate opt-in for signed Community")
    func automaticUpdatesWaitForSafeIdle() throws {
        let model = try repositorySource("Sources/SelectiveRemote/AppModel.swift")
        let view = try repositorySource("Sources/SelectiveRemote/UpdateExperienceView.swift")

        #expect(model.contains("supportsAutomaticUpdateInstallation && automaticallyCheckForUpdates"))
        #expect(model.contains("guard isIdleForAutomaticUpdate else"))
        #expect(model.contains("runningLocalTerminalCount == 0"))
        #expect(model.contains("sftpWorkspace.activeTransferCount == 0 && NSApp?.modalWindow == nil"))
        #expect(model.contains("downloadedUpdateDMGURL, expected: manifest, communityUpdate: candidate.communityUpdate"))
        #expect(model.contains("availableCommunityUpdate?.sha256"))
        #expect(model.contains("automaticallyInstallCommunityUpdates = UserDefaults.standard.bool"))
        #expect(view.contains("isOn: $model.automaticallyInstallCommunityUpdates"))
        #expect(view.contains("when there are no active sessions or transfers"))
        #expect(view.contains("model.openDownloadedCommunityUpdate()"))
    }
}
