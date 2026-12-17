import AppKit
import CoreServices
import CryptoKit
import Foundation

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

struct UpdateDownloadProgress: Equatable, Sendable {
    let receivedBytes: Int64
    let responseByteCount: Int64
    let publishedByteCount: Int64?

    var fractionCompleted: Double? {
        let totalBytes = publishedByteCount ?? responseByteCount
        guard receivedBytes > 0, totalBytes > 0 else { return nil }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }

    func detail(locale: Locale) -> String? {
        guard receivedBytes > 0 else { return nil }
        if let fractionCompleted {
            let percent = Int(fractionCompleted * 100)
            return percent == 0 ? "<1%" : "\(percent)%"
        }
        return receivedBytes.formatted(.byteCount(style: .file).locale(locale))
    }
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
    case installerLaunchFailed
    case communityTrustMismatch
    case destinationInUse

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
            UpdateLocalization.text(ru: "macOS требует права на замену приложения. Скачанный DMG выбран в Finder для ручной установки.", en: "macOS requires permission to replace the app. The downloaded DMG is selected in Finder for manual installation.")
        case .installerLaunchFailed:
            UpdateLocalization.text(ru: "Не удалось завершить установку обновления.", en: "The update could not be installed.")
        case .communityTrustMismatch:
            UpdateLocalization.text(ru: "Приложение в DMG использует другой ключ или канал обновлений Community.", en: "The app in the DMG uses a different Community update key or channel.")
        case .destinationInUse:
            UpdateLocalization.text(ru: "В «Программах» уже есть другая копия Selective Remote. Запустите её для обновления.", en: "Applications already contains another copy of Selective Remote. Open that copy to update it.")
        }
    }
}

struct MountedSelectiveRemoteUpdate: Sendable {
    let dmgURL: URL
    let mountURL: URL
    let appURL: URL
    let publisherRequirement: String
    var privateImageDirectory: URL? = nil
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

    var progress: UpdateDownloadProgress? {
        lock.lock()
        defer { lock.unlock() }
        guard let task else { return nil }
        // The task's Progress can stay at zero while the byte counters advance.
        return UpdateDownloadProgress(
            receivedBytes: task.countOfBytesReceived,
            responseByteCount: task.countOfBytesExpectedToReceive,
            publishedByteCount: expectedByteCount
        )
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
                if expectedByteCount != nil,
                   http.url.map(CommunityUpdateTrust.isSecureURL) != true {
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
        progress: @escaping @MainActor (UpdateDownloadProgress) -> Void,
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
            sourceURL: sourceURL,
            destinationURL: stagedDMG,
            expectedByteCount: publishedByteCount
        )
        stage(.downloading)

        let progressTask = Task { @MainActor in
            while !Task.isCancelled && !operation.isFinished {
                operation.cancelIfOversized()
                if let currentProgress = operation.progress {
                    progress(currentProgress)
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        defer { progressTask.cancel() }

        let downloadedURL = try await operation.start()
        try Task.checkCancellation()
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
        return destinationURL
    }

    static func mountValidatedDMG(
        _ dmgURL: URL,
        expected manifest: SelectiveRemoteUpdateManifest
    ) throws -> MountedSelectiveRemoteUpdate {
        let (mountURL, appURL) = try attachUpdateImage(dmgURL)
        let currentIdentifier = Bundle.main.bundleIdentifier
        let candidateIdentifier = Bundle(url: appURL)?.bundleIdentifier
        guard currentIdentifier != nil, candidateIdentifier == currentIdentifier else {
            try? detach(mountURL)
            throw UpdateInstallerError.bundleIdentifierMismatch
        }
        do {
            let publisher = try UpdatePublisherIdentity.official(from: .main)
            try UpdatePublisherVerifier.verifyApplication(
                at: Bundle.main.bundleURL,
                expected: publisher
            )
            try UpdatePublisherVerifier.verifyApplication(at: appURL, expected: publisher)
            guard let info = Bundle(url: appURL)?.infoDictionary,
                  UpdateBundleRelease.matches(info, manifest: manifest)
            else { throw UpdateInstallerError.bundleReleaseMismatch }
            return MountedSelectiveRemoteUpdate(
                dmgURL: dmgURL,
                mountURL: mountURL,
                appURL: appURL,
                publisherRequirement: publisher.requirementArgument
            )
        } catch {
            try? detach(mountURL)
            throw error
        }
    }

    static func mountValidatedCommunityDMG(
        _ dmgURL: URL,
        expected update: CommunitySignedUpdate,
        installedBundle: Bundle = .main
    ) async throws -> MountedSelectiveRemoteUpdate {
        let files = FileManager.default
        guard case let .configured(trust) = CommunityUpdateTrust.configuration(in: installedBundle),
              trust.bundleIdentifier == update.bundleIdentifier, trust.storageEpoch == update.storageEpoch
        else { throw UpdateInstallerError.communityTrustMismatch }
        let currentBuild = Int(installedBundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        guard currentBuild > 0, update.manifest.build > currentBuild else {
            throw UpdateInstallerError.bundleReleaseMismatch
        }

        let directory = files.temporaryDirectory.appendingPathComponent(
            "selective-remote-community-\(UUID().uuidString)", isDirectory: true
        )
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let image = directory.appendingPathComponent("Update.dmg")
        do {
            // Verify the private snapshot that will actually be mounted.
            let source = try dmgURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard source.isRegularFile == true, source.isSymbolicLink != true,
                  let size = source.fileSize, Int64(size) == update.byteCount
            else { throw UpdateInstallerError.checksumMismatch }
            try files.copyItem(at: dmgURL, to: image)
            try await verifyCommunityImage(image, matching: update)
            let (mountURL, appURL) = try attachUpdateImage(image)
            do {
                let publisherRequirement = try UpdatePublisherVerifier.communityRequirement(at: appURL)
                guard let candidate = Bundle(url: appURL), candidate.bundleIdentifier == trust.bundleIdentifier
                else { throw UpdateInstallerError.bundleIdentifierMismatch }
                guard case let .configured(candidateTrust) = CommunityUpdateTrust.configuration(in: candidate),
                      candidateTrust == trust
                else { throw UpdateInstallerError.communityTrustMismatch }
                guard let info = candidate.infoDictionary, UpdateBundleRelease.matches(info, manifest: update.manifest)
                else { throw UpdateInstallerError.bundleReleaseMismatch }
                let quarantinedApp = directory.appendingPathComponent("Selective Remote.app", isDirectory: true)
                _ = try runAndCapture("/usr/bin/ditto", arguments: [
                    "--extattr", "--qtn", appURL.path, quarantinedApp.path,
                ])
                // The replacement itself remains a downloaded app under macOS policy.
                try markWebDownload(quarantinedApp, sourceURL: update.manifest.downloadURL)
                guard try UpdatePublisherVerifier.communityRequirement(at: quarantinedApp) == publisherRequirement
                else { throw UpdateInstallerError.invalidApplicationSignature }
                return MountedSelectiveRemoteUpdate(
                    dmgURL: dmgURL, mountURL: mountURL, appURL: quarantinedApp,
                    publisherRequirement: publisherRequirement, privateImageDirectory: directory
                )
            } catch {
                try? detach(mountURL)
                throw error
            }
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private static func attachUpdateImage(_ dmgURL: URL) throws -> (URL, URL) {
        let output = try runAndCapture(
            "/usr/bin/hdiutil",
            arguments: ["attach", "-plist", "-nobrowse", "-readonly", dmgURL.path]
        )
        guard let plist = try PropertyListSerialization.propertyList(
            from: output, options: [], format: nil
        ) as? [String: Any],
        let entities = plist["system-entities"] as? [[String: Any]],
        let mountPath = entities.compactMap({ $0["mount-point"] as? String }).last else {
            throw UpdateInstallerError.mountedVolumeMissing
        }
        let mountURL = URL(filePath: mountPath, directoryHint: .isDirectory)
        let appURL = mountURL.appendingPathComponent("Selective Remote.app", isDirectory: true)
        let properties = try? appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties?.isDirectory == true, properties?.isSymbolicLink != true else {
            try? detach(mountURL)
            throw UpdateInstallerError.applicationMissing
        }
        return (mountURL, appURL)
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
        let running = Bundle.main.bundleURL.standardizedFileURL
        let files = FileManager.default
        let isCommunity = mounted.privateImageDirectory != nil
        let destination = isCommunity ? CommunityInstalledApplication.destination : running
        var scriptURL: URL?
        do {
            guard running.pathExtension.lowercased() == "app" else {
                throw UpdateInstallerError.applicationMissing
            }
            let confirmed = isCommunity && running != destination
                ? CommunityInstalledApplication.confirmed(running: running) : nil
            let origin = confirmed == nil ? running : destination
            if origin.path.contains("/AppTranslocation/") {
                throw UpdateInstallerError.translocatedApplication
            }
            let destinationInfo = try? destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if destinationInfo?.isSymbolicLink == true ||
                (origin != destination && files.fileExists(atPath: destination.path)) {
                throw UpdateInstallerError.destinationInUse
            }
            let parent = destination.deletingLastPathComponent()
            guard files.isWritableFile(atPath: parent.path),
                  origin != destination || files.isWritableFile(atPath: destination.path) else {
                throw UpdateInstallerError.installationRequiresManualReplacement
            }

            let recoveryHelper = origin.appending(path: "Contents/Helpers/SelectiveRemoteCommunityUpdate")
            var previousRequirement = ""
            var previousIdentity = ""
            var recoveryRequirement = ""
            if isCommunity {
                guard files.isExecutableFile(atPath: recoveryHelper.path) else {
                    throw UpdateInstallerError.installerLaunchFailed
                }
                previousRequirement = try confirmed?.requirement ?? UpdatePublisherVerifier.communityRequirement(at: origin)
                recoveryRequirement = try UpdatePublisherVerifier.communityRequirement(at: recoveryHelper)
                var info = stat()
                guard lstat(origin.path, &info) == 0,
                      let identity = CommunityUpdateDirectoryIdentity(at: origin, matching: info),
                      confirmed?.stillIdentifies(origin, matching: info) != false
                else { throw UpdateInstallerError.installerLaunchFailed }
                previousIdentity = identity.recordedValue
            }

            let launcher = files.temporaryDirectory.appendingPathComponent(
                "selective-remote-update-\(UUID().uuidString).sh"
            )
            scriptURL = launcher
            try UpdateInstallationScript.make().write(to: launcher, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                launcher.path,
                String(ProcessInfo.processInfo.processIdentifier),
                mounted.appURL.path,
                destination.path,
                mounted.mountURL.path,
                mounted.dmgURL.path,
                // Community keeps the original image as a fallback during macOS first-launch checks.
                retention.removesDMG && !isCommunity ? "1" : "0",
                mounted.publisherRequirement,
                origin.path,
                mounted.privateImageDirectory?.path ?? "",
                isCommunity ? recoveryHelper.path : "",
                previousRequirement,
                UpdateLocalization.usesEnglish ? "en" : "ru",
                previousIdentity,
                recoveryRequirement,
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() }
            catch { throw UpdateInstallerError.installerLaunchFailed }
        } catch {
            try? detach(mounted.mountURL)
            if let directory = mounted.privateImageDirectory { try? files.removeItem(at: directory) }
            if let scriptURL { try? files.removeItem(at: scriptURL) }
            if case UpdateInstallerError.installationRequiresManualReplacement = error {
                revealDMG(mounted.dmgURL)
            }
            throw error
        }
        NSApp.terminate(nil)
    }

    static func revealDMG(_ dmgURL: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
    }

    static func verifyCommunityImage(_ image: URL, matching update: CommunitySignedUpdate) async throws {
        let values = try image.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard image.pathExtension.lowercased() == "dmg",
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, Int64(size) == update.byteCount,
              try await sha256Hex(of: image) == update.sha256 else {
            throw UpdateInstallerError.checksumMismatch
        }
        try Task.checkCancellation()
        try markWebDownload(image, sourceURL: update.manifest.downloadURL)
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
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    var hasher = SHA256()
                    while true {
                        let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
                        if chunk.isEmpty { break }
                        hasher.update(data: chunk)
                    }
                    let digest = hasher.finalize()
                    let value = digest.map { String(format: "%02x", $0) }.joined()
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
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
