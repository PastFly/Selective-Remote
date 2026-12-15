import AppKit
import Darwin
import Foundation

private enum FileIdentity {
    case missing
    case present(stat)
    case unreadable

    init(at url: URL) {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            self = .present(info)
        } else {
            self = errno == ENOENT ? .missing : .unreadable
        }
    }

    var directoryID: String? {
        guard case let .present(info) = self,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }
}

private func exclusiveMove(_ source: URL, to destination: URL) -> Bool {
    let sourceDirectory = source.deletingLastPathComponent().resolvingSymlinksInPath()
    let destinationDirectory = destination.deletingLastPathComponent().resolvingSymlinksInPath()
    let oldFD = open(sourceDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard oldFD >= 0 else { return false }
    defer { close(oldFD) }
    let newFD = open(destinationDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard newFD >= 0 else { return false }
    defer { close(newFD) }

    return renameatx_np(
        oldFD, source.lastPathComponent, newFD, destination.lastPathComponent,
        UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
    ) == 0
}

private struct PendingUpdate {
    enum RestoreError: Error {
        case workspaceBusy
        case storageStarted
        case installedCopyChanged
        case previousCopyUnavailable
        case moveFailed
    }

    let destination: URL
    let origin: URL
    let work: URL
    let candidateRequirement: String
    let previousRequirement: String
    let russian: Bool
    let installedID: String
    let bundleIdentifier: String
    let executableName: String
    private let workID: String

    var previous: URL {
        origin == destination ? work.appending(path: "Previous.app", directoryHint: .isDirectory) : origin
    }

    init?(_ arguments: [String]) {
        guard arguments.count == 7, arguments[0...2].allSatisfy({ $0.hasPrefix("/") }) else { return nil }
        destination = URL(filePath: arguments[0], directoryHint: .isDirectory).standardizedFileURL
        origin = URL(filePath: arguments[1], directoryHint: .isDirectory).standardizedFileURL
        work = URL(filePath: arguments[2], directoryHint: .isDirectory).standardizedFileURL
        candidateRequirement = arguments[3]
        previousRequirement = arguments[4]
        russian = arguments[5].lowercased().hasPrefix("ru")
        installedID = arguments[6]
        guard !candidateRequirement.isEmpty, !previousRequirement.isEmpty, !installedID.isEmpty,
              destination.lastPathComponent == "Selective Remote.app",
              origin.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              work.deletingLastPathComponent().resolvingSymlinksInPath() ==
                destination.deletingLastPathComponent().resolvingSymlinksInPath(),
              work.lastPathComponent.hasPrefix(".selective-remote-update."),
              case let .present(info) = FileIdentity(at: work),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == getuid(), info.st_mode & 0o077 == 0
        else { return nil }
        workID = "\(info.st_dev):\(info.st_ino)"

        let previousURL = origin == destination ? work.appending(path: "Previous.app") : origin
        guard let backup = Bundle(url: previousURL),
              let identifier = backup.bundleIdentifier,
              let executable = backup.executableURL,
              Self.signatureMatches(previousURL, requirement: previousRequirement)
        else { return nil }
        bundleIdentifier = identifier
        executableName = executable.lastPathComponent
    }

    private func matchesInstalledCopy() -> Bool {
        FileIdentity(at: destination).directoryID == installedID &&
            Self.signatureMatches(destination, requirement: candidateRequirement)
    }

    func canLaunch() -> Bool {
        guard let fd = openWorkDirectory() else { return false }
        defer { close(fd) }
        return expectedCopyMatches(in: fd) && matchesInstalledCopy()
    }

    func started() -> Bool {
        guard let fd = openWorkDirectory() else { return false }
        defer { close(fd) }
        guard case let .present(info) = marker("Started", in: fd),
              privateRegularFile(info),
              expectedCopyMatches(in: fd)
        else { return false }
        return matchesInstalledCopy()
    }

    @MainActor func restore() throws -> URL {
        let lease: NativeStorageLease
        do { lease = try NativeStorageLease() }
        catch { throw RestoreError.workspaceBusy }
        defer { withExtendedLifetime(lease) {} }

        guard !appIsRunning() else { throw RestoreError.workspaceBusy }
        guard let fd = openWorkDirectory() else { throw RestoreError.installedCopyChanged }
        defer { close(fd) }
        guard expectedCopyMatches(in: fd) else { throw RestoreError.installedCopyChanged }
        guard case .missing = marker("Initializing", in: fd),
              case .missing = marker("Started", in: fd)
        else { throw RestoreError.storageStarted }
        guard let previousID = FileIdentity(at: previous).directoryID,
              Self.signatureMatches(previous, requirement: previousRequirement)
        else { throw RestoreError.previousCopyUnavailable }

        let failed = work.appending(path: "Failed.app", directoryHint: .isDirectory)
        let movedCandidate: Bool
        switch FileIdentity(at: destination) {
        case .missing:
            // Gatekeeper or the user may have moved the candidate to Trash.
            movedCandidate = false
        case .present:
            guard matchesInstalledCopy() else { throw RestoreError.installedCopyChanged }
            guard FileIdentity(at: work).directoryID == workID,
                  exclusiveMove(destination, to: failed)
            else { throw RestoreError.moveFailed }
            guard FileIdentity(at: failed).directoryID == installedID else {
                _ = exclusiveMove(failed, to: destination)
                throw RestoreError.installedCopyChanged
            }
            movedCandidate = true
        case .unreadable:
            throw RestoreError.installedCopyChanged
        }

        if origin == destination {
            guard FileIdentity(at: work).directoryID == workID else { throw RestoreError.moveFailed }
            guard exclusiveMove(previous, to: destination) else {
                if movedCandidate, FileIdentity(at: failed).directoryID == installedID {
                    _ = exclusiveMove(failed, to: destination)
                }
                throw RestoreError.moveFailed
            }
            guard FileIdentity(at: destination).directoryID == previousID,
                  Self.signatureMatches(destination, requirement: previousRequirement)
            else { throw RestoreError.moveFailed }
        }
        return origin
    }

    private func openWorkDirectory() -> Int32? {
        let fd = open(work.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var directory = stat()
        guard fstat(fd, &directory) == 0, "\(directory.st_dev):\(directory.st_ino)" == workID,
              directory.st_uid == getuid(), directory.st_mode & 0o077 == 0
        else { close(fd); return nil }
        return fd
    }

    private func marker(_ name: String, in fd: Int32) -> FileIdentity {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return .present(info) }
        return errno == ENOENT ? .missing : .unreadable
    }

    private func expectedCopyMatches(in directory: Int32) -> Bool {
        let file = openat(directory, "Expected", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { return false }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, privateRegularFile(info) else { return false }
        let expected = Array(installedID.utf8) + [0x0A]
        guard expected.count < 64, info.st_size == expected.count else { return false }
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = bytes.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
        guard count == expected.count, bytes.prefix(count).elementsEqual(expected),
              case let .present(current) = marker("Expected", in: directory)
        else { return false }
        return privateRegularFile(current) && current.st_ino == info.st_ino && current.st_dev == info.st_dev
    }

    private func privateRegularFile(_ info: stat) -> Bool {
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) &&
            info.st_uid == getuid() && info.st_mode & 0o077 == 0 && info.st_nlink == 1
    }

    @MainActor func appIsRunning() -> Bool {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains(where: { $0.processIdentifier != ownPID && !$0.isTerminated }) {
            return true
        }
        // A process waiting in system launch checks may not be registered with Launch Services yet.
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/pgrep")
        process.arguments = ["-u", String(getuid()), "-x", NSRegularExpression.escapedPattern(for: executableName)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { return true }
        process.waitUntilExit()
        return process.terminationReason != .exit || process.terminationStatus != 1
    }

    private static func signatureMatches(_ bundle: URL, requirement: String) -> Bool {
        guard FileIdentity(at: bundle).directoryID != nil else { return false }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--deep", "--strict", "-R", requirement, bundle.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { return false }
        process.waitUntilExit()
        return process.terminationReason == .exit && process.terminationStatus == 0
    }
}

@MainActor
private final class RecoveryController: NSObject, NSApplicationDelegate {
    private let update: PendingUpdate
    private var window: NSWindow?
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let retryButton = NSButton()
    private let restoreButton = NSButton()
    private let showCopiesButton = NSButton()
    private var watch: Timer?
    private var launchDeadline = Date.distantFuture
    private var launchInFlight = false
    private var diskRestored = false

    init(update: PendingUpdate) {
        self.update = update
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        watch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollLaunch() }
        }
        pollLaunch()
        launchCandidate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A login shutdown or a deliberate Quit leaves the pending transaction on disk.
        Darwin.exit(diskRestored ? 20 : 1)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            window?.makeKeyAndOrderFront(nil)
            sender.activate()
        }
        return false
    }

    private func launchCandidate() {
        guard !launchInFlight, !diskRestored else { return }
        guard !update.appIsRunning() else {
            showRecovery(message(
                "Другая копия приложения ещё открыта. Закройте её, затем повторите запуск.",
                "Another copy of the app is still open. Close it and retry launching the update."
            ))
            return
        }
        guard update.canLaunch() else {
            showRecovery(message(
                "Не удалось проверить обновление в «Программах». Можно попробовать восстановить предыдущую версию.",
                "The update in Applications could not be verified. You can try restoring the previous version."
            ))
            return
        }
        launchInFlight = true
        retryButton.isEnabled = false
        launchDeadline = Date().addingTimeInterval(12)
        let configuration = exactConfiguration()
        configuration.arguments = ["--selective-remote-update-started", update.work.path]
        NSWorkspace.shared.openApplication(at: update.destination, configuration: configuration) { [weak self] _, error in
            let failed = error != nil
            Task { @MainActor in
                guard let self, !self.diskRestored else { return }
                self.launchInFlight = false
                self.retryButton.isEnabled = true
                if failed, !self.update.started() { self.showRecovery(self.instructions) }
            }
        }
    }

    private func pollLaunch() {
        guard !diskRestored else { return }
        if update.started() { Darwin.exit(0) }
        if window == nil, Date() >= launchDeadline { showRecovery(instructions) }
    }

    @objc private func retry() {
        if diskRestored {
            openRestoredApp(at: update.origin)
        } else {
            showCopiesButton.isHidden = true
            detail.stringValue = instructions
            launchCandidate()
        }
    }

    @objc private func openSystemSettings() {
        NSWorkspace.shared.open(URL(filePath: "/System/Applications/System Settings.app"))
    }

    @objc private func revealRecoveryCopies() {
        NSWorkspace.shared.activateFileViewerSelecting([update.work])
    }

    @objc private func restore() {
        guard !diskRestored else { return }
        showCopiesButton.isHidden = true
        do {
            let restored = try update.restore()
            diskRestored = true
            watch?.invalidate()
            restoreButton.isEnabled = false
            openRestoredApp(at: restored)
        } catch let error as PendingUpdate.RestoreError {
            switch error {
            case .installedCopyChanged, .previousCopyUnavailable, .moveFailed:
                showCopiesButton.isHidden = false
            case .workspaceBusy, .storageStarted:
                break
            }
            detail.stringValue = switch error {
            case .workspaceBusy:
                message(
                    "Отклоните системный запрос запуска и закройте все открытые копии Selective Remote. Затем повторите восстановление.",
                    "Dismiss the macOS launch prompt and close any open copies of Selective Remote. Then retry restoring the previous version."
                )
            case .storageStarted:
                message(
                    "Новая версия начала подготовку хранилища. Обе копии сохранены. Повторите запуск новой версии.",
                    "The new version has started preparing its storage. Both copies are saved. Retry opening the new version."
                )
            case .installedCopyChanged, .previousCopyUnavailable, .moveFailed:
                message(
                    "Не удалось безопасно восстановить предыдущую версию. Сохранённые копии доступны в папке обновления.",
                    "The previous version could not be restored safely. Saved copies are available in the update folder."
                )
            }
        } catch {
            detail.stringValue = message(
                "Не удалось завершить восстановление. Сохранённые копии доступны в папке обновления.",
                "Restoring the previous version failed. Saved copies are available in the update folder."
            )
        }
    }

    private func openRestoredApp(at url: URL) {
        let configuration = exactConfiguration()
        configuration.arguments = ["--selective-remote-update-rolled-back"]
        retryButton.isEnabled = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] application, error in
            let didSubmit = application != nil && error == nil
            Task { @MainActor in
                if didSubmit { Darwin.exit(20) }
                guard let self else { return }
                self.detail.stringValue = self.message(
                    "Предыдущая версия восстановлена. Чтобы открыть её, повторите запуск.",
                    "The previous version is restored. Retry to open it."
                )
                self.retryButton.isEnabled = true
            }
        }
    }

    private func exactConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        configuration.promptsUserIfNeeded = true
        configuration.addsToRecentItems = false
        return configuration
    }

    private var instructions: String {
        message(
            "macOS может запросить подтверждение запуска новой версии. Если доступно действие «Всё равно открыть», используйте его в разделе «Конфиденциальность и безопасность» системных настроек. Можно также восстановить предыдущую версию.",
            "macOS may ask you to confirm the launch. If Open Anyway is available, use it in Privacy & Security in System Settings. You can also restore the previous version."
        )
    }

    private func message(_ ru: String, _ en: String) -> String {
        update.russian ? ru : en
    }

    private func showRecovery(_ status: String) {
        detail.stringValue = status
        guard window == nil else { return }

        NSApp.setActivationPolicy(.regular)
        let title = NSTextField(labelWithString: message("Установка обновления", "Installing the Update"))
        title.font = .systemFont(ofSize: 17, weight: .semibold)

        let settings = NSButton(
            title: message("Системные настройки…", "System Settings…"),
            target: self,
            action: #selector(openSystemSettings)
        )
        settings.setAccessibilityIdentifier("open-system-settings")
        retryButton.title = message("Повторить запуск", "Retry Launch")
        retryButton.bezelStyle = .rounded
        retryButton.target = self
        retryButton.action = #selector(retry)
        retryButton.isEnabled = !launchInFlight
        retryButton.setAccessibilityIdentifier("retry-update-launch")
        restoreButton.title = message("Восстановить предыдущую версию", "Restore Previous Version")
        restoreButton.bezelStyle = .rounded
        restoreButton.target = self
        restoreButton.action = #selector(restore)
        restoreButton.setAccessibilityIdentifier("restore-previous-version")
        showCopiesButton.title = message("Показать копии в Finder", "Show Copies in Finder")
        showCopiesButton.bezelStyle = .rounded
        showCopiesButton.target = self
        showCopiesButton.action = #selector(revealRecoveryCopies)
        showCopiesButton.isHidden = true
        showCopiesButton.setAccessibilityIdentifier("show-update-recovery-copies")

        let launchActions = NSStackView(views: [settings, retryButton])
        launchActions.spacing = 8
        detail.lineBreakMode = .byWordWrapping
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [title, detail, launchActions, restoreButton, showCopiesButton])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 11
        content.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)

        let recovery = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 450, height: 232),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        recovery.contentMinSize = NSSize(width: 420, height: 215)
        recovery.title = title.stringValue
        recovery.contentView = content
        recovery.isReleasedWhenClosed = false
        recovery.center()
        window = recovery
        recovery.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

@main
private struct CommunityUpdateHandoff {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "move":
            guard arguments.count == 3, arguments[1...2].allSatisfy({ $0.hasPrefix("/") }) else { Darwin.exit(64) }
            let source = URL(filePath: arguments[1]).standardizedFileURL
            let destination = URL(filePath: arguments[2]).standardizedFileURL
            Darwin.exit(exclusiveMove(source, to: destination) ? 0 : 1)
        case "launch":
            guard let update = PendingUpdate(Array(arguments.dropFirst())) else { Darwin.exit(64) }
            let controller = RecoveryController(update: update)
            let application = NSApplication.shared
            application.setActivationPolicy(.prohibited)
            application.delegate = controller
            withExtendedLifetime(controller) { application.run() }
            Darwin.exit(1)
        default:
            Darwin.exit(64)
        }
    }
}

