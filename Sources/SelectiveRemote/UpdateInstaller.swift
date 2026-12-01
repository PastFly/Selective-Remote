import AppKit
import CoreServices
import CryptoKit
import Foundation
import OSLog

enum UpdateLocalization {
    static var usesEnglish: Bool {
        switch UserDefaults.standard.string(forKey: "SelectiveRemote.applicationLanguage.v1") {
        case "english": true
        case "russian": false
        default:
            Locale.preferredLanguages.first?.lowercased().hasPrefix("en") == true
        }
    }

    static func text(ru: String, en: String) -> String {
        usesEnglish ? en : ru
    }

    static func key(_ key: String, english: Bool = usesEnglish) -> String {
        guard let copy = AppCopy.translations[key] else { return key }
        return english ? copy.en : copy.ru
    }

    static func formatted(_ key: String, english: Bool = usesEnglish, _ arguments: CVarArg...) -> String {
        String(
            format: self.key(key, english: english),
            locale: Locale(identifier: english ? "en_US" : "ru_RU"),
            arguments: arguments
        )
    }

    static var locale: Locale {
        Locale(identifier: usesEnglish ? "en_US" : "ru_RU")
    }

    static func dateTime(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .day()
                .month(.abbreviated)
                .year()
                .hour()
                .minute()
                .second()
                .locale(locale)
        )
    }

    static func dateTimeShort(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .day()
                .month(.abbreviated)
                .year()
                .hour()
                .minute()
                .locale(locale)
        )
    }

    static func timeShort(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .hour()
                .minute()
                .locale(locale)
        )
    }

    static func cloudTimestamp(_ raw: String, english: Bool = usesEnglish) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let date else { return raw }
        return date.formatted(
            .dateTime.day().month(.abbreviated).year().hour().minute()
                .locale(Locale(identifier: english ? "en_US" : "ru_RU"))
        )
    }
}


enum UpdateDownloadStage: Equatable, Sendable {
    case idle
    case downloading
    case verifying
    case ready
    case installing
}

enum UpdateDMGRetention: Equatable, Sendable {
    case removeAfterInstallation
    case keepAfterInstallation

    var removesDMG: Bool { self == .removeAfterInstallation }
}

struct UpdateNotificationPolicy {
    static let minimumRepeatInterval: TimeInterval = 24 * 60 * 60

    static func shouldNotify(
        version: String,
        seenVersion: String?,
        lastVersion: String?,
        lastDate: Date?,
        now: Date = Date(),
        minimumInterval: TimeInterval = minimumRepeatInterval
    ) -> Bool {
        guard seenVersion != version else { return false }
        guard lastVersion == version else { return true }
        guard let lastDate else { return true }
        return now.timeIntervalSince(lastDate) >= minimumInterval
    }
}

enum UpdateInstallerError: LocalizedError, Sendable {
    case invalidHTTPResponse
    case invalidDownload
    case checksumUnavailable
    case checksumMismatch
    case commandFailed(String)
    case mountedVolumeMissing
    case applicationMissing
    case invalidApplicationSignature
    case bundleIdentifierMismatch
    case bundleReleaseMismatch
    case missingPublisherIdentity
    case invalidPublisherIdentity
    case translocatedApplication
    case installationRequiresManualReplacement
    case platformRequiresManualCommunityInstallation
    case installerLaunchFailed
    case communityStorageChanged

    var errorDescription: String? {
        switch self {
        case .invalidHTTPResponse:
            UpdateLocalization.text(ru: "Сервер обновлений вернул некорректный HTTP-ответ.", en: "The update server returned an invalid HTTP response.")
        case .invalidDownload:
            UpdateLocalization.text(ru: "Загруженный файл обновления не похож на корректный DMG.", en: "The downloaded update is not a valid DMG.")
        case .checksumUnavailable:
            UpdateLocalization.text(ru: "Не удалось получить SHA-256 для опубликованного DMG.", en: "The published DMG SHA-256 could not be retrieved.")
        case .checksumMismatch:
            UpdateLocalization.text(ru: "SHA-256 загруженного DMG не совпадает с опубликованным значением.", en: "The downloaded DMG SHA-256 does not match the published value.")
        case let .commandFailed(message):
            UpdateLocalization.text(ru: "Не удалось подготовить обновление: \(message)", en: "Unable to prepare the update: \(message)")
        case .mountedVolumeMissing:
            UpdateLocalization.text(ru: "DMG подключён, но точка монтирования не найдена.", en: "The DMG was mounted, but its mount point could not be found.")
        case .applicationMissing:
            UpdateLocalization.text(ru: "В DMG не найдено приложение Selective Remote.app.", en: "Selective Remote.app was not found in the DMG.")
        case .invalidApplicationSignature:
            UpdateLocalization.text(ru: "Проверка подписи приложения из DMG завершилась ошибкой.", en: "The application signature in the DMG failed verification.")
        case .bundleIdentifierMismatch:
            UpdateLocalization.text(ru: "Bundle identifier приложения в DMG не совпадает с установленным Selective Remote.", en: "The application bundle identifier in the DMG does not match the installed Selective Remote app.")
        case .bundleReleaseMismatch:
            UpdateLocalization.text(ru: "Версия, сборка или канал приложения в DMG не совпадают с объявленным обновлением.", en: "The application version, build, or channel in the DMG does not match the advertised update.")
        case .missingPublisherIdentity:
            UpdateLocalization.text(ru: "Эта сборка не содержит доверенную identity официального издателя и не может устанавливать обновления автоматически.", en: "This build does not contain a trusted official publisher identity and cannot install updates automatically.")
        case .invalidPublisherIdentity:
            UpdateLocalization.text(ru: "Издатель приложения в DMG не совпадает с официальным издателем Selective Remote. Установка остановлена.", en: "The application publisher in the DMG does not match the official Selective Remote publisher. Installation was stopped.")
        case .translocatedApplication:
            UpdateLocalization.text(ru: "Приложение запущено из App Translocation. Откройте установленную копию Selective Remote и повторите обновление.", en: "The app is running from App Translocation. Open the installed copy of Selective Remote and try again.")
        case .installationRequiresManualReplacement:
            UpdateLocalization.text(ru: "Текущая папка приложения недоступна для записи без повышения прав. DMG открыт в Finder — замените приложение вручную.", en: "The current application folder is not writable without elevated privileges. The DMG is open in Finder — replace the app manually.")
        case .platformRequiresManualCommunityInstallation:
            UpdateLocalization.text(
                ru: "macOS требует ручной установки этой сборки. Рабочая версия продолжает работу.",
                en: "macOS requires manual installation of this build. The current version is still running."
            )
        case .installerLaunchFailed:
            UpdateLocalization.text(ru: "Не удалось запустить безопасный установщик обновления.", en: "The safe update installer could not be started.")
        case .communityStorageChanged:
            UpdateLocalization.text(ru: "Новая сборка не смогла открыть те же записи Keychain. Установка остановлена.", en: "The new build could not open the same Keychain entries. Installation was stopped.")
        }
    }
}

struct MountedSelectiveRemoteUpdate: Sendable {
    let dmgURL: URL
    let mountURL: URL
    let appURL: URL
    let publisherRequirement: String
    var communityUpdate: CommunitySignedUpdate?
    var privateImageDirectory: URL?
}

private final class UpdateDownloadOperation: @unchecked Sendable {
    private let sourceURL: URL
    private let destinationURL: URL
    private let expectedByteCount: Int64?
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var finished = false
    private var cancelled = false

    init(sourceURL: URL, destinationURL: URL, expectedByteCount: Int64?) {
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.expectedByteCount = expectedByteCount
    }

    var fractionCompleted: Double {
        lock.lock()
        defer { lock.unlock() }
        if finished { return 1 }
        return task?.progress.fractionCompleted ?? 0
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func cancelIfOversized() {
        guard let expectedByteCount else { return }
        lock.lock()
        let downloadTask = task
        lock.unlock()
        if let downloadTask, downloadTask.countOfBytesReceived > expectedByteCount
            || downloadTask.countOfBytesExpectedToReceive > expectedByteCount {
            downloadTask.cancel()
        }
    }

    func start() async throws -> URL {
        try await withTaskCancellationHandler {
            try await startDownload()
        } onCancel: {
            cancel()
        }
    }

    private func startDownload() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: sourceURL) { [self] temporaryURL, response, error in
                defer { markFinished() }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      let temporaryURL else {
                    continuation.resume(throwing: UpdateInstallerError.invalidHTTPResponse)
                    return
                }
                do {
                    let fileManager = FileManager.default
                    try fileManager.createDirectory(
                        at: destinationURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try fileManager.moveItem(at: temporaryURL, to: destinationURL)
                    let values = try destinationURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard values.isRegularFile == true,
                          let fileSize = values.fileSize, fileSize > 1_048_576,
                          expectedByteCount.map({ Int64(fileSize) == $0 }) ?? true,
                          destinationURL.pathExtension.lowercased() == "dmg" else {
                        throw UpdateInstallerError.invalidDownload
                    }
                    continuation.resume(returning: destinationURL)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            lock.lock()
            self.task = task
            let cancelledBeforeStart = cancelled
            lock.unlock()
            if cancelledBeforeStart {
                task.cancel()
            } else {
                task.resume()
            }
        }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let downloadTask = task
        lock.unlock()
        downloadTask?.cancel()
    }

    private func markFinished() {
        lock.lock()
        finished = true
        task = nil
        lock.unlock()
    }
}

@MainActor
enum UpdateInstaller {
    static func downloadAndValidateDMG(
        from sourceURL: URL,
        destinationURL requestedDestinationURL: URL? = nil,
        publishedSHA256: String? = nil,
        publishedByteCount: Int64? = nil,
        progress: @escaping @MainActor (Double) -> Void,
        stage: @escaping @MainActor (UpdateDownloadStage) -> Void
    ) async throws -> URL {
        guard sourceURL.scheme?.lowercased() == "https",
              sourceURL.pathExtension.lowercased() == "dmg" else {
            throw UpdateInstallerError.invalidDownload
        }

        let destinationURL: URL
        if let requestedDestinationURL {
            guard requestedDestinationURL.pathExtension.lowercased() == "dmg" else {
                throw UpdateInstallerError.invalidDownload
            }
            destinationURL = requestedDestinationURL.standardizedFileURL
        } else {
            let cacheRoot = try defaultDownloadDirectoryURL()
            destinationURL = cacheRoot.appendingPathComponent(sourceURL.lastPathComponent)
        }
        let files = FileManager.default
        if let publishedSHA256,
           let attributes = try? destinationURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
           attributes.isRegularFile == true, attributes.isSymbolicLink != true,
           let fileSize = attributes.fileSize, fileSize > 1_048_576,
           publishedByteCount.map({ Int64(fileSize) == $0 }) ?? true {
            stage(.verifying)
            let cachedChecksum = try await sha256Hex(of: destinationURL)
            try Task.checkCancellation()
            if cachedChecksum == publishedSHA256 {
                try markWebDownload(destinationURL, sourceURL: sourceURL)
                progress(1)
                return destinationURL
            }
        }

        let stagingDirectory = destinationURL.deletingLastPathComponent().appendingPathComponent(
            ".selective-remote-\(UUID().uuidString)", isDirectory: true
        )
        try files.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: stagingDirectory) }
        let stagedDMG = stagingDirectory.appendingPathComponent(destinationURL.lastPathComponent)
        let operation = UpdateDownloadOperation(
            sourceURL: sourceURL, destinationURL: stagedDMG, expectedByteCount: publishedByteCount
        )
        stage(.downloading)

        let progressTask = Task { @MainActor in
            while !Task.isCancelled && !operation.isFinished {
                operation.cancelIfOversized()
                progress(min(max(operation.fractionCompleted, 0), 0.98))
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        defer { progressTask.cancel() }

        let downloadedURL = try await operation.start()
        try Task.checkCancellation()
        progress(0.985)
        stage(.verifying)
        try await validatePublishedChecksum(for: downloadedURL, sourceURL: sourceURL, publishedSHA256: publishedSHA256)
        try Task.checkCancellation()
        if publishedSHA256 != nil {
            try markWebDownload(downloadedURL, sourceURL: sourceURL)
        }
        if files.fileExists(atPath: destinationURL.path) {
            let attributes = try destinationURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
                throw UpdateInstallerError.invalidDownload
            }
            _ = try files.replaceItemAt(destinationURL, withItemAt: downloadedURL, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: downloadedURL, to: destinationURL)
        }
        progress(1)
        return destinationURL
    }

    static func mountValidatedDMG(
        _ dmgURL: URL,
        expected manifest: SelectiveRemoteUpdateManifest,
        communityUpdate: CommunitySignedUpdate? = nil
    ) throws -> MountedSelectiveRemoteUpdate {
        let files = FileManager.default
        var image = dmgURL
        var privateImageDirectory: URL?
        var mount: URL?
        var verified = false
        defer {
            if !verified {
                if let mount { try? detach(mount) }
                if let privateImageDirectory { try? files.removeItem(at: privateImageDirectory) }
            }
        }
        if let communityUpdate {
            guard communityUpdate.manifest == manifest,
                  let trust = CommunityUpdateTrust.configured(), trust.accepts(communityUpdate),
                  (try? UpdatePublisherIdentity.official(from: .main)) == nil
            else { throw UpdateInstallerError.invalidPublisherIdentity }

            let directory = files.temporaryDirectory.appendingPathComponent(
                "selective-remote-update-image-\(UUID().uuidString)", isDirectory: true
            )
            try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            privateImageDirectory = directory
            image = directory.appendingPathComponent("verified.dmg")
            try files.copyItem(at: dmgURL, to: image)
            try verifyCommunityImage(image, matching: communityUpdate)
        }
        let output = try runAndCapture(
            "/usr/bin/hdiutil",
            arguments: ["attach", "-plist", "-nobrowse", "-readonly", image.path]
        )
        guard let plist = try PropertyListSerialization.propertyList(
            from: output,
            options: [],
            format: nil
        ) as? [String: Any],
        let entities = plist["system-entities"] as? [[String: Any]],
        let mountPath = entities.compactMap({ $0["mount-point"] as? String }).last else {
            throw UpdateInstallerError.mountedVolumeMissing
        }

        let mountURL = URL(fileURLWithPath: mountPath, isDirectory: true)
        mount = mountURL
        let preferred = mountURL.appendingPathComponent("Selective Remote.app", isDirectory: true)
        let appURL: URL
        if FileManager.default.fileExists(atPath: preferred.path) {
            appURL = preferred
        } else {
            let candidates = (try? FileManager.default.contentsOfDirectory(
                at: mountURL,
                includingPropertiesForKeys: nil
            )) ?? []
            guard let candidate = candidates.first(where: {
                $0.pathExtension.lowercased() == "app" && $0.lastPathComponent == "Selective Remote.app"
            }) else {
                throw UpdateInstallerError.applicationMissing
            }
            appURL = candidate
        }

        let currentIdentifier = Bundle.main.bundleIdentifier
        guard let candidateBundle = Bundle(url: appURL), currentIdentifier != nil,
              candidateBundle.bundleIdentifier == currentIdentifier
        else {
            throw UpdateInstallerError.bundleIdentifierMismatch
        }
        let requirement: String
        if communityUpdate != nil {
            let values = try appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true,
                  let installedTrust = CommunityUpdateTrust.configured(),
                  let candidateTrust = CommunityUpdateTrust.configured(in: candidateBundle),
                  installedTrust.hasSameIdentity(as: candidateTrust),
                  (try? UpdatePublisherIdentity.official(from: candidateBundle)) == nil
            else { throw UpdateInstallerError.invalidPublisherIdentity }
            _ = try UpdatePublisherVerifier.communityRequirement(at: Bundle.main.bundleURL)
            requirement = try UpdatePublisherVerifier.communityRequirement(at: appURL)
        } else {
            let publisher = try UpdatePublisherIdentity.official(from: .main)
            try UpdatePublisherVerifier.verifyApplication(
                at: Bundle.main.bundleURL,
                expected: publisher
            )
            try UpdatePublisherVerifier.verifyApplication(at: appURL, expected: publisher)
            requirement = publisher.requirementArgument
        }
        guard let info = candidateBundle.infoDictionary, UpdateBundleRelease.matches(info, manifest: manifest),
              communityUpdate == nil || info["LSMinimumSystemVersion"] as? String == manifest.minimumMacOS
        else { throw UpdateInstallerError.bundleReleaseMismatch }
        verified = true
        return MountedSelectiveRemoteUpdate(
            dmgURL: dmgURL,
            mountURL: mountURL,
            appURL: appURL,
            publisherRequirement: requirement,
            communityUpdate: communityUpdate,
            privateImageDirectory: privateImageDirectory
        )
    }

    static func discard(_ mounted: MountedSelectiveRemoteUpdate) {
        try? detach(mounted.mountURL)
        if let directory = mounted.privateImageDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func defaultDownloadDirectoryURL(
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        .appendingPathComponent("Selective Remote", isDirectory: true)
        .appendingPathComponent("Updates", isDirectory: true)
    }

    static func installAndRestart(
        _ mounted: MountedSelectiveRemoteUpdate,
        retention: UpdateDMGRetention
    ) throws {
        let destination = Bundle.main.bundleURL.standardizedFileURL
        if let nativelyVerifiedUpdate = mounted.communityUpdate {
            try installCommunityAndRestart(
                mounted, update: nativelyVerifiedUpdate, destination: destination, retention: retention
            )
            return
        }
        guard destination.pathExtension.lowercased() == "app" else {
            try? detach(mounted.mountURL)
            throw UpdateInstallerError.applicationMissing
        }
        if destination.path.contains("/AppTranslocation/") {
            NSWorkspace.shared.activateFileViewerSelecting([mounted.appURL])
            throw UpdateInstallerError.translocatedApplication
        }
        let parent = destination.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            NSWorkspace.shared.activateFileViewerSelecting([mounted.appURL])
            throw UpdateInstallerError.installationRequiresManualReplacement
        }

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("selective-remote-update-\(UUID().uuidString).sh")
        let script = UpdateInstallationScript.make()
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: scriptURL.path
            )
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                scriptURL.path,
                String(ProcessInfo.processInfo.processIdentifier),
                mounted.appURL.path,
                destination.path,
                mounted.mountURL.path,
                mounted.dmgURL.path,
                retention.removesDMG ? "1" : "0",
                mounted.publisherRequirement,
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch {
            try? detach(mounted.mountURL)
            throw UpdateInstallerError.installerLaunchFailed
        }
        NSApp.terminate(nil)
    }

    private static func installCommunityAndRestart(
        _ mounted: MountedSelectiveRemoteUpdate,
        update: CommunitySignedUpdate,
        destination: URL,
        retention: UpdateDMGRetention
    ) throws {
        var releasedImage = false
        defer { if !releasedImage { discard(mounted) } }
        let files = FileManager.default
        guard destination.pathExtension == "app",
              destination.resolvingSymlinksInPath().path == destination.path,
              !destination.path.contains("/AppTranslocation/")
        else { throw UpdateInstallerError.translocatedApplication }
        let parent = destination.deletingLastPathComponent()
        guard files.isWritableFile(atPath: parent.path) else {
            revealDMG(mounted.dmgURL)
            throw UpdateInstallerError.installationRequiresManualReplacement
        }

        // Stage beside the destination so each rename stays on one volume.
        let working = parent.appendingPathComponent(
            CommunityUpdateLaunchTrial.directoryPrefix + UUID().uuidString, isDirectory: true
        )
        try files.createDirectory(at: working, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        var handedOff = false
        defer { if !handedOff { try? files.removeItem(at: working) } }
        let logger = CommunityUpdateLaunchTrial.logger
        logger.notice("Preparing Community update in a private directory")
        let candidate = working.appendingPathComponent("candidate.app", isDirectory: true)
        _ = try runAndCapture("/usr/bin/ditto", arguments: [mounted.appURL.path, candidate.path])
        logger.notice("Copied the signed Community candidate")
        try markWebDownload(candidate, sourceURL: update.manifest.downloadURL)
        logger.notice("Recorded the candidate download quarantine")
        guard try UpdatePublisherVerifier.communityRequirement(at: candidate) == mounted.publisherRequirement
        else { throw UpdateInstallerError.invalidApplicationSignature }

        logger.notice("Verified the copied Community candidate signature")
        guard permitsAutomaticLaunch(of: candidate) else {
            logger.notice("macOS policy requires manual Community installation")
            throw UpdateInstallerError.platformRequiresManualCommunityInstallation
        }
        let nonce = try CommunityUpdateLaunchTrial.writeTicket(
            to: working, destination: destination, manifest: update.manifest
        )
        logger.notice("Wrote the local storage trial ticket")
        let previousRequirement = try UpdatePublisherVerifier.communityRequirement(at: destination)
        try detach(mounted.mountURL)
        logger.notice("Verified the original application and detached the Community image")
        if let directory = mounted.privateImageDirectory { try? files.removeItem(at: directory) }
        releasedImage = true
        let script = working.appendingPathComponent("install.sh")
        try CommunityUpdateInstallationScript.make().write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            script.path,
            String(ProcessInfo.processInfo.processIdentifier),
            working.path,
            destination.path,
            mounted.publisherRequirement,
            nonce.uuidString,
            mounted.dmgURL.path,
            retention.removesDMG ? "1" : "0",
            update.sha256,
            previousRequirement,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { throw UpdateInstallerError.installerLaunchFailed }
        handedOff = true
        logger.notice("Started the Community installer and requested application termination")
        NSApp.terminate(nil)
    }

    static func revealDMG(_ dmgURL: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
    }

    static func verifyCommunityImage(_ image: URL, matching update: CommunitySignedUpdate) throws {
        let values = try image.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, Int64(size) == update.byteCount,
              try sha256HexOfFile(image) == update.sha256
        else { throw UpdateInstallerError.checksumMismatch }
        try markWebDownload(image, sourceURL: update.manifest.downloadURL)
    }

    private static func permitsAutomaticLaunch(of app: URL) -> Bool {
        let assessment = Process()
        let finished = DispatchSemaphore(value: 0)
        assessment.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        assessment.arguments = ["--assess", "--type", "execute", app.path]
        assessment.standardOutput = FileHandle.nullDevice
        assessment.standardError = FileHandle.nullDevice
        assessment.terminationHandler = { _ in finished.signal() }
        do { try assessment.run() }
        catch { return false }
        guard finished.wait(timeout: .now() + .seconds(10)) == .success else {
            if assessment.isRunning { assessment.terminate() }
            return false
        }
        return assessment.terminationReason == .exit && assessment.terminationStatus == 0
    }

    private static func markWebDownload(_ file: URL, sourceURL: URL) throws {
        var file = file
        var values = try file.resourceValues(forKeys: [.quarantinePropertiesKey])
        guard values.quarantineProperties == nil else { return }
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineDataURLKey as String: sourceURL
        ]
        try file.setResourceValues(values)
    }

    private static func validatePublishedChecksum(
        for dmgURL: URL,
        sourceURL: URL,
        publishedSHA256: String?
    ) async throws {
        let expected: String
        if let publishedSHA256 {
            expected = publishedSHA256
        } else {
            expected = try await fetchPublishedChecksum(for: sourceURL)
        }
        let actual = try await sha256Hex(of: dmgURL)
        guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
            throw UpdateInstallerError.checksumMismatch
        }
    }

    private static func fetchPublishedChecksum(for sourceURL: URL) async throws -> String {
        guard let checksumURL = URL(string: sourceURL.absoluteString + ".sha256") else {
            throw UpdateInstallerError.checksumUnavailable
        }
        let (data, response) = try await URLSession.shared.data(from: checksumURL)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              let expected = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init),
              expected.count == 64 else {
            throw UpdateInstallerError.checksumUnavailable
        }
        return expected
    }

    private static func sha256Hex(of url: URL) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    continuation.resume(returning: try sha256HexOfFile(url))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func sha256HexOfFile(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func runAndCapture(_ executable: String, arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        if process.terminationStatus != 0 {
            let errorData = errors.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty ?? "\(executable) exited with \(process.terminationStatus)"
            throw UpdateInstallerError.commandFailed(message)
        }
        return data
    }

    private static func detach(_ mountURL: URL) throws {
        _ = try runAndCapture("/usr/bin/hdiutil", arguments: ["detach", mountURL.path])
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
