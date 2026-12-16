import AppKit
import CryptoKit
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

    @Test func downloadProgressUsesTheResponseSizeWhenThereIsNoPublishedSize() {
        let progress = UpdateDownloadProgress(
            receivedBytes: 2_621_440, responseByteCount: 3_145_728, publishedByteCount: nil
        )
        #expect(progress.detail(locale: Locale(identifier: "en_US")) == "83%")
    }

    @Test func downloadProgressUsesTheSignedSizeForAResponseWithoutContentLength() {
        let progress = UpdateDownloadProgress(
            receivedBytes: 750_000, responseByteCount: NSURLSessionTransferSizeUnknown, publishedByteCount: 3_000_000
        )
        #expect(progress.fractionCompleted == 0.25)
        #expect(progress.detail(locale: Locale(identifier: "ru_RU")) == "25%")
    }

    @Test func downloadProgressShowsBytesWhenThereIsNoTotalAndAvoidsFalseZero() {
        let unknownTotal = UpdateDownloadProgress(
            receivedBytes: 2_000_000, responseByteCount: NSURLSessionTransferSizeUnknown, publishedByteCount: nil
        )
        #expect(unknownTotal.fractionCompleted == nil)
        #expect(unknownTotal.detail(locale: Locale(identifier: "en_US"))?.contains("MB") == true)
        #expect(unknownTotal.detail(locale: Locale(identifier: "ru_RU"))?.contains("МБ") == true)

        let early = UpdateDownloadProgress(
            receivedBytes: 65_536, responseByteCount: 45_000_000, publishedByteCount: nil
        )
        #expect(early.detail(locale: Locale(identifier: "en_US")) == "<1%")

        let waiting = UpdateDownloadProgress(
            receivedBytes: 0, responseByteCount: 45_000_000, publishedByteCount: nil
        )
        #expect(waiting.fractionCompleted == nil)
        #expect(waiting.detail(locale: Locale(identifier: "en_US")) == nil)
    }

    @Test @MainActor func settingsCloseGuardRestoresOnlyItsOwnChanges() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let coordinator = SettingsWindowCloseGuard.Coordinator()
        for enabled in [true, false] {
            let closeButton = try #require(window.standardWindowButton(.closeButton))
            closeButton.isEnabled = enabled
            coordinator.update(window: window, preventsClosing: false)
            #expect(closeButton.isEnabled == enabled)
            coordinator.update(window: window, preventsClosing: true)
            coordinator.update(window: window, preventsClosing: true)
            #expect(!window.styleMask.contains(.closable))
            coordinator.update(window: window, preventsClosing: false)
            #expect(window.styleMask.contains(.closable))
            #expect(window.standardWindowButton(.closeButton)?.isEnabled == enabled)
        }
        window.styleMask.remove(.closable)
        coordinator.update(window: window, preventsClosing: true)
        coordinator.restore()
        #expect(!window.styleMask.contains(.closable))
    }

    @Test @MainActor func settingsCloseGuardFollowsTheAttachedWindow() async {
        func finishPendingMainQueueWork() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.standardWindowButton(.closeButton)?.isEnabled = false
        let view = SettingsWindowCloseGuard.WindowView(frame: .zero)
        let coordinator = SettingsWindowCloseGuard.Coordinator()
        view.coordinator = coordinator
        view.preventsClosing = true
        #expect(!window.styleMask.contains(.resizable))
        window.contentView?.addSubview(view)
        #expect(window.styleMask.contains(.resizable))
        #expect(!window.styleMask.contains(.closable))

        let center = NotificationCenter.default
        window.styleMask.remove(.resizable)
        window.styleMask.insert(.closable)
        window.standardWindowButton(.closeButton)?.isEnabled = true
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        // SwiftUI can reset both flags before first presentation finishes.
        window.styleMask.remove(.resizable)
        window.styleMask.insert(.closable)
        await finishPendingMainQueueWork()
        #expect(window.styleMask.contains(.resizable))
        #expect(!window.styleMask.contains(.closable))

        view.preventsClosing = false
        #expect(window.styleMask.contains([.resizable, .closable]))
        #expect(window.standardWindowButton(.closeButton)?.isEnabled == false)

        view.preventsClosing = true
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        view.removeFromSuperview()
        #expect(window.styleMask.contains([.resizable, .closable]))

        let otherWindow = NSWindow(contentRect: window.frame, styleMask: [.titled, .closable],
                                   backing: .buffered, defer: false)
        view.preventsClosing = false
        #expect(!otherWindow.styleMask.contains(.resizable))
        otherWindow.contentView?.addSubview(view)
        #expect(otherWindow.styleMask.contains([.resizable, .closable]))

        window.styleMask.remove(.resizable)
        otherWindow.styleMask.remove(.resizable)
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        await finishPendingMainQueueWork()
        #expect(!window.styleMask.contains(.resizable))
        #expect(!otherWindow.styleMask.contains(.resizable))

        center.post(name: NSWindow.didBecomeKeyNotification, object: otherWindow)
        await finishPendingMainQueueWork()
        #expect(otherWindow.styleMask.contains([.resizable, .closable]))
        #expect(!window.styleMask.contains(.resizable))
    }

    @Test @MainActor func settingsCloseGuardRespectsNativeSheetState() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet)
        let coordinator = SettingsWindowCloseGuard.Coordinator()
        coordinator.update(window: window, preventsClosing: false)
        #expect(window.standardWindowButton(.closeButton)?.isEnabled == false)
        coordinator.update(window: window, preventsClosing: true)
        coordinator.restore()
        #expect(window.attachedSheet === sheet)
        #expect(window.standardWindowButton(.closeButton)?.isEnabled == false)
        window.endSheet(sheet)
        #expect(window.standardWindowButton(.closeButton)?.isEnabled == true)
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
        #expect(view.contains("Button(UpdateLocalization.text(ru: \"Сохранить DMG…\", en: \"Save DMG…\"))"))
        #expect(view.contains("Пользовательский каталог · DMG сохраняется после установки"))
        #expect(view.contains("Место автоматической загрузки"))
        #expect(view.contains("Использовать системный каталог"))
        #expect(model.contains("retention: downloadedUpdateUsesCustomDestination"))
        #expect(installationScript.contains("if [ \"$CLEANUP_DMG\" = \"1\" ]; then"))
        #expect(app.contains("preventsClosing: model.updatePreventsClosingSettings"))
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

    @Test("Unattended updates wait for safe idle and Community installs after a click")
    func automaticUpdatesWaitForSafeIdle() throws {
        let model = try repositorySource("Sources/SelectiveRemote/AppModel.swift")
        let view = try repositorySource("Sources/SelectiveRemote/UpdateExperienceView.swift")

        #expect(model.contains("supportsAutomaticUpdateInstallation && automaticallyCheckForUpdates"))
        #expect(model.contains("guard isIdleForAutomaticUpdate else"))
        #expect(model.contains("runningLocalTerminalCount == 0"))
        #expect(model.contains("sftpWorkspace.activeTransferCount == 0 && NSApp?.modalWindow == nil"))
        #expect(model.contains("mountValidatedDMG(downloadedUpdateDMGURL, expected: manifest)"))
        #expect(model.contains("guard let manifest = availableOfficialUpdate"))
        #expect(model.contains("mountValidatedCommunityDMG("))
        #expect(model.contains("expected: community"))
        let content = try repositorySource("Sources/SelectiveRemote/ContentView.swift")
        #expect(!content.contains("updates.alert.title"))
        #expect(content.contains(".popover(isPresented: $model.showsUpdatePopover"))
        #expect(view.contains("model.canInstallAvailableUpdateAndRestart"))
        #expect(view.contains("model.canOpenDownloadedCommunityUpdate"))
        #expect(view.contains("when there are no active sessions or transfers"))
    }

    @Test("A verified Community image is staged under the host's launch policy",
          .enabled(if: ProcessInfo.processInfo.environment["SR_TEST_DISPOSABLE_COMMUNITY_IMAGE"] == "1"))
    func stagesVerifiedCommunityImage() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }

        let updateSource = directory.appending(path: "source")
        let candidate = updateSource.appending(path: "Selective Remote.app")
        let origin = directory.appending(path: "Installed Fixture.app")
        let identifier = "local.selectiveremote.test.community-install"
        let publicKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let feedURL = "https://updates.example.test/stable.json"
        let source = directory.appending(path: "fixture.c")
        try "int main(void) { return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        for (bundle, build) in [(origin, "177"), (candidate, "178")] {
            let contents = bundle.appending(path: "Contents")
            let executables = contents.appending(path: "MacOS")
            try files.createDirectory(at: executables, withIntermediateDirectories: true)
            try runFixtureTool("/usr/bin/clang", [
                source.path, "-o", executables.appending(path: "Fixture").path,
            ])
            let info: [String: Any] = [
                "CFBundleIdentifier": identifier, "CFBundleExecutable": "Fixture",
                "CFBundlePackageType": "APPL", "CFBundleVersion": build, "CFBundleShortVersionString": "0.32.15",
                "SelectiveRemoteCommunityUpdatePublicKey": publicKey,
                "SelectiveRemoteCommunityUpdateFeedURL": feedURL,
                "SelectiveRemoteCommunityUpdateStorageEpoch": 1,
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appending(path: "Info.plist"))
            try runFixtureTool("/usr/bin/codesign", ["--force", "--sign", "-", bundle.path])
        }

        let image = directory.appending(path: "SignedFixture.dmg")
        try runFixtureTool("/usr/bin/hdiutil", [
            "create", "-quiet", "-format", "UDZO", "-srcfolder", updateSource.path,
            "-volname", "Selective Remote Staged Update Fixture", image.path,
        ])
        let bytes = try Data(contentsOf: image)
        let installedBundle = try #require(Bundle(url: origin))
        let update = CommunitySignedUpdate(
            manifest: .init(version: "0.32.15", build: 178,
                            downloadURL: try #require(URL(string: "https://updates.example.test/fixture.dmg")),
                            releaseNotesURL: nil, releaseNotesHistoryURL: nil, releaseNotesHistoryENURL: nil,
                            minimumMacOS: nil),
            sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
            byteCount: Int64(bytes.count), storageEpoch: 1, bundleIdentifier: identifier
        )
        let prepared = try await UpdateInstaller.mountValidatedCommunityDMG(
            image, expected: update, installedBundle: installedBundle
        )
        defer {
            try? runFixtureTool("/usr/bin/hdiutil", ["detach", prepared.mountURL.path])
            if let staging = prepared.privateImageDirectory { try? files.removeItem(at: staging) }
        }
        #expect(prepared.dmgURL == image)
        #expect(try Data(contentsOf: image) == bytes)
        #expect(Bundle(url: prepared.appURL)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "178")
        #expect(try UpdatePublisherVerifier.communityRequirement(at: prepared.appURL) == prepared.publisherRequirement)
        try runFixtureTool("/usr/bin/xattr", ["-p", "com.apple.quarantine", prepared.appURL.path])
    }

    private func runFixtureTool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        _ = try #require(process.terminationStatus == 0, Comment(rawValue: String(decoding: data, as: UTF8.self)))
    }

    @Test("A running Community copy uses only its confirmed installed application")
    func confirmedCommunityInstallRequiresBothIdentities() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        let installed = root.appending(path: "Applications/Selective Remote.app", directoryHint: .isDirectory)
        let running = root.appending(path: "Running/Selective Remote.app", directoryHint: .isDirectory)
        let executable = installed.appending(path: "Contents/MacOS/Fixture")
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let code = root.appending(path: "fixture.c")
        try "int main(void) { return 0; }\n".write(to: code, atomically: true, encoding: .utf8)
        try runFixtureTool("/usr/bin/clang", [code.path, "-o", executable.path])
        let info: [String: Any] = [
            "CFBundleIdentifier": "local.selectiveremote.test.installed-copy", "CFBundleExecutable": "Fixture",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "178", "CFBundleShortVersionString": "0.32.15",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: installed.appending(path: "Contents/Info.plist"))
        try runFixtureTool("/usr/bin/codesign", ["--force", "--sign", "-", installed.path])
        try files.createDirectory(at: running.deletingLastPathComponent(), withIntermediateDirectories: false)
        try files.copyItem(at: installed, to: running)
        let suite = "local.selectiveremote.test.installed-copy.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let requirement = try UpdatePublisherVerifier.communityRequirement(at: installed)
        let runningCodeMatches: (String) -> Bool = { $0 == requirement }
        #expect(CommunityInstalledApplication.confirmed(running: running, installed: installed,
                                                        defaults: defaults, runningCodeMatches: runningCodeMatches) == nil)
        #expect(CommunityInstalledApplication.verify(running: running, installed: installed,
                                                     runningCodeMatches: { _ in false }) == nil)
        let proof = try #require(CommunityInstalledApplication.verify(
            running: running, installed: installed, runningCodeMatches: runningCodeMatches
        ))
        try proof.remember(in: defaults)
        #expect(CommunityInstalledApplication.confirmed(running: running, installed: installed,
                                                        defaults: defaults, runningCodeMatches: runningCodeMatches) == proof)

        let impostor = root.appending(path: "Other/Selective Remote.app", directoryHint: .isDirectory)
        try files.createDirectory(at: impostor.deletingLastPathComponent(), withIntermediateDirectories: false)
        try files.copyItem(at: installed, to: impostor)
        var differentInfo = info
        differentInfo["CFBundleVersion"] = "179"
        try PropertyListSerialization.data(fromPropertyList: differentInfo, format: .xml, options: 0)
            .write(to: impostor.appending(path: "Contents/Info.plist"))
        try runFixtureTool("/usr/bin/codesign", ["--force", "--sign", "-", impostor.path])
        #expect(CommunityInstalledApplication.confirmed(running: impostor, installed: installed,
                                                        defaults: defaults, runningCodeMatches: runningCodeMatches) == nil)

        let original = root.appending(path: "Parked.app", directoryHint: .isDirectory)
        try files.moveItem(at: installed, to: original)
        try files.copyItem(at: running, to: installed)
        #expect(try UpdatePublisherVerifier.communityRequirement(at: installed) == requirement)
        #expect(CommunityInstalledApplication.confirmed(running: running, installed: installed,
                                                        defaults: defaults, runningCodeMatches: runningCodeMatches) == nil)
    }

    @Test("Opening a signed Community image rechecks its bytes and refuses links")
    @MainActor
    func communityImageRechecksTheDownloadedFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("update.dmg")
        let link = directory.appendingPathComponent("link.dmg")
        let data = Data("verified Community test fixture".utf8)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let key = Curve25519.Signing.PrivateKey()
        let feedURL = try #require(URL(string: "https://updates.example.test/stable.json"))
        let trust = try #require(CommunityUpdateTrust(
            publicKey: key.publicKey.rawRepresentation,
            feedURL: feedURL,
            bundleIdentifier: "local.selectiveremote",
            storageEpoch: 1
        ))
        let payload = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "purpose": "selective-remote-community-update",
            "bundleIdentifier": "local.selectiveremote",
            "channel": "stable",
            "version": "0.32.13",
            "build": 176,
            "minimumMacOS": "13.0",
            "downloadURL": "https://updates.example.test/update.dmg",
            "sha256": digest,
            "byteCount": data.count,
            "storageEpoch": 1
        ])
        let envelope = try JSONSerialization.data(withJSONObject: [
            "payload": payload.base64EncodedString(),
            "signature": key.signature(for: payload).base64EncodedString()
        ])
        let update = try trust.verifiedUpdate(from: envelope, channel: .stable)

        try data.write(to: image)
        try await UpdateInstaller.verifyCommunityImage(image, matching: update)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)
        await #expect(throws: UpdateInstallerError.self) {
            try await UpdateInstaller.verifyCommunityImage(link, matching: update)
        }

        var tampered = data
        tampered[0] ^= 1
        try tampered.write(to: image)
        await #expect(throws: UpdateInstallerError.self) {
            try await UpdateInstaller.verifyCommunityImage(image, matching: update)
        }

        try data.dropLast().write(to: image)
        await #expect(throws: UpdateInstallerError.self) {
            try await UpdateInstaller.verifyCommunityImage(image, matching: update)
        }
    }
}
