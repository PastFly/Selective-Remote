import AppKit
import Darwin
import Foundation

private enum FileIdentity {
    case missing
    case present(stat, CommunityUpdateDirectoryIdentity?)
    case unreadable

    init(at url: URL) {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            let identity = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                ? CommunityUpdateDirectoryIdentity(at: url, matching: info) : nil
            self = .present(info, identity)
        } else {
            self = errno == ENOENT ? .missing : .unreadable
        }
    }

    init(in directory: Int32, named name: String) {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            let identity = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                ? CommunityUpdateDirectoryIdentity(in: directory, named: name, matching: info) : nil
            self = .present(info, identity)
        } else {
            self = errno == ENOENT ? .missing : .unreadable
        }
    }

    var directoryID: String? {
        guard case let .present(_, directory) = self else { return nil }
        return directory?.recordedValue
    }

    func matchesDirectoryID(_ recorded: String) -> Bool {
        guard case let .present(_, directory) = self else { return false }
        return directory?.matches(recorded) == true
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

private func linkRecoveryCommand(_ sourcePath: String, destinationPath: String) -> Int32 {
    guard sourcePath.hasPrefix("/"), destinationPath.hasPrefix("/") else { return 64 }
    let source = URL(filePath: sourcePath).standardizedFileURL
    let destination = URL(filePath: destinationPath).standardizedFileURL
    let work = source.deletingLastPathComponent()
    let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
    guard source.lastPathComponent == "Resume.command",
          destination.lastPathComponent == "Selective Remote Update.command",
          work.lastPathComponent.hasPrefix(".selective-remote-update."),
          work.deletingLastPathComponent().resolvingSymlinksInPath() == parent
    else { return 64 }

    let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parentFD >= 0 else { return 1 }
    defer { close(parentFD) }
    let workFD = openat(parentFD, work.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard workFD >= 0 else { return 1 }
    defer { close(workFD) }

    var stage = stat()
    guard fstat(workFD, &stage) == 0, stage.st_uid == getuid(), stage.st_mode & 0o077 == 0,
          FileIdentity(at: work).matchesDirectoryID("\(stage.st_dev):\(stage.st_ino)"),
          case let .present(command, _) = FileIdentity(in: workFD, named: source.lastPathComponent),
          command.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), command.st_uid == getuid(),
          command.st_mode & 0o077 == 0, command.st_mode & 0o100 != 0, command.st_nlink == 1
    else { return 1 }

    return symlinkat(sourcePath, parentFD, destination.lastPathComponent) == 0 ? 0 : 1
}

private func signatureMatches(_ bundle: URL, requirement: String) -> Bool {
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

private func isLocalAPFS(directory: Int32) -> Bool {
    var filesystem = statfs()
    guard fstatfs(directory, &filesystem) == 0, filesystem.f_flags & UInt32(MNT_LOCAL) != 0 else {
        return false
    }
    let type = withUnsafeBytes(of: filesystem.f_fstypename) {
        String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    // Leave the installed copy in place on volumes whose exchange behavior we have not verified.
    return type == "apfs"
}

private enum RecoveryLockError: Error { case active, unavailable }

private func privateRegularFile(_ info: stat) -> Bool {
    info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) &&
        info.st_uid == getuid() && info.st_mode & 0o077 == 0 && info.st_nlink == 1
}

private func lockRecovery(in work: Int32) throws -> Int32 {
    let name = "Recovery.lock"
    let lock = openat(work, name, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, mode_t(0o600))
    guard lock >= 0 else { throw RecoveryLockError.unavailable }
    var info = stat()
    guard fstat(lock, &info) == 0, privateRegularFile(info),
          case let .present(entry, _) = FileIdentity(in: work, named: name),
          privateRegularFile(entry), entry.st_dev == info.st_dev, entry.st_ino == info.st_ino
    else {
        close(lock)
        throw RecoveryLockError.unavailable
    }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        let code = errno
        close(lock)
        if code == EWOULDBLOCK || code == EAGAIN { throw RecoveryLockError.active }
        throw RecoveryLockError.unavailable
    }
    return lock
}

private struct Publication {
    enum Action: Equatable { case publish, discardUnpublished }

    private let destination: URL
    private let origin: URL
    private let source: URL
    private let oldID: String
    private let newID: String
    private let oldRequirement: String
    private let newRequirement: String

    init?(_ arguments: [String]) {
        guard arguments.count == 7, arguments[0...2].allSatisfy({ $0.hasPrefix("/") }) else { return nil }
        destination = URL(filePath: arguments[0], directoryHint: .isDirectory).standardizedFileURL
        origin = URL(filePath: arguments[1], directoryHint: .isDirectory).standardizedFileURL
        source = URL(filePath: arguments[2], directoryHint: .isDirectory).standardizedFileURL
        oldID = arguments[3]
        newID = arguments[4]
        oldRequirement = arguments[5]
        newRequirement = arguments[6]

        let work = source.deletingLastPathComponent()
        guard destination.lastPathComponent == "Selective Remote.app",
              origin.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              source.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              origin != source, destination != source,
              origin != destination || source.lastPathComponent == "Previous.app",
              work.lastPathComponent.hasPrefix(".selective-remote-update."),
              work.deletingLastPathComponent().resolvingSymlinksInPath() ==
                destination.deletingLastPathComponent().resolvingSymlinksInPath(),
              !oldID.isEmpty, !newID.isEmpty, oldID != newID,
              !oldRequirement.isEmpty, !newRequirement.isEmpty
        else { return nil }
    }

    func perform(_ action: Action) -> Int32 {
        let work = source.deletingLastPathComponent()
        let destinationParent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        let originParent = origin.deletingLastPathComponent().resolvingSymlinksInPath()
        let workFD = open(work.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard workFD >= 0 else { return 70 }
        defer { close(workFD) }
        let destinationFD = open(destinationParent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard destinationFD >= 0 else { return 70 }
        defer { close(destinationFD) }
        let originFD = open(originParent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard originFD >= 0 else { return 70 }
        defer { close(originFD) }

        let swapping = origin == destination
        var workInfo = stat()
        var destinationParentInfo = stat()
        guard fstat(workFD, &workInfo) == 0, workInfo.st_uid == getuid(), workInfo.st_mode & 0o077 == 0,
              fstat(destinationFD, &destinationParentInfo) == 0, workInfo.st_dev == destinationParentInfo.st_dev,
              FileIdentity(in: destinationFD, named: work.lastPathComponent)
                  .matchesDirectoryID("\(workInfo.st_dev):\(workInfo.st_ino)")
        else { return 70 }
        let lock: Int32
        do { lock = try lockRecovery(in: workFD) }
        catch RecoveryLockError.active { return 72 }
        catch { return 71 }
        defer { close(lock) }

        let lease: NativeStorageLease?
        if action == .publish {
            do { lease = try NativeStorageLease() }
            catch { return 70 }
        } else {
            lease = nil
        }
        defer { withExtendedLifetime(lease) {} }

        let installed = FileIdentity(in: destinationFD, named: destination.lastPathComponent)
        if swapping {
            guard installed.matchesDirectoryID(oldID) else { return 70 }
        } else {
            guard case .missing = installed else { return 70 }
        }
        guard FileIdentity(at: origin).matchesDirectoryID(oldID),
              signatureMatches(origin, requirement: oldRequirement),
              FileIdentity(in: originFD, named: origin.lastPathComponent).matchesDirectoryID(oldID)
        else { return 70 }

        if action == .discardUnpublished {
            return discardUnpublished(in: workFD) ? 0 : 70
        }

        guard !swapping || isLocalAPFS(directory: destinationFD),
              FileIdentity(at: source).matchesDirectoryID(newID),
              signatureMatches(source, requirement: newRequirement),
              FileIdentity(in: originFD, named: origin.lastPathComponent).matchesDirectoryID(oldID),
              FileIdentity(in: workFD, named: source.lastPathComponent).matchesDirectoryID(newID),
              !swapping || FileIdentity(in: destinationFD, named: destination.lastPathComponent).matchesDirectoryID(oldID)
        else { return 70 }

        let flags = UInt32((swapping ? RENAME_SWAP : RENAME_EXCL) | RENAME_NOFOLLOW_ANY)
        guard renameatx_np(workFD, source.lastPathComponent, destinationFD, destination.lastPathComponent, flags) == 0,
              FileIdentity(in: destinationFD, named: destination.lastPathComponent).matchesDirectoryID(newID),
              FileIdentity(at: destination).matchesDirectoryID(newID),
              signatureMatches(destination, requirement: newRequirement)
        else { return 71 }
        if swapping {
            guard FileIdentity(in: workFD, named: source.lastPathComponent).matchesDirectoryID(oldID),
                  FileIdentity(at: source).matchesDirectoryID(oldID),
                  signatureMatches(source, requirement: oldRequirement)
            else { return 71 }
        } else {
            guard FileIdentity(in: originFD, named: origin.lastPathComponent).matchesDirectoryID(oldID),
                  FileIdentity(at: origin).matchesDirectoryID(oldID),
                  signatureMatches(origin, requirement: oldRequirement),
                  case .missing = FileIdentity(in: workFD, named: source.lastPathComponent)
            else { return 71 }
        }
        return 0
    }

    private func discardUnpublished(in directory: Int32) -> Bool {
        for name in ["Restoring", "Initializing", "Started"] {
            guard case .missing = FileIdentity(in: directory, named: name) else { return false }
        }
        let discardName = "Failed.app"
        let discarded = source.deletingLastPathComponent().appending(path: discardName, directoryHint: .isDirectory)
        let staged = FileIdentity(in: directory, named: source.lastPathComponent)
        if case .missing = staged {
            // An interrupted discard can leave the signed package here until the shell cleans up.
            return FileIdentity(in: directory, named: discardName).matchesDirectoryID(newID) &&
                FileIdentity(at: discarded).matchesDirectoryID(newID) &&
                signatureMatches(discarded, requirement: newRequirement)
        }
        guard staged.matchesDirectoryID(newID),
              FileIdentity(at: source).matchesDirectoryID(newID),
              signatureMatches(source, requirement: newRequirement),
              FileIdentity(in: directory, named: source.lastPathComponent).matchesDirectoryID(newID),
              renameatx_np(directory, source.lastPathComponent, directory, discardName,
                           UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
        else { return false }
        return FileIdentity(in: directory, named: discardName).matchesDirectoryID(newID) &&
            FileIdentity(at: discarded).matchesDirectoryID(newID)
    }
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
              case let .present(info, _) = FileIdentity(at: work),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == getuid() && info.st_mode & 0o077 == 0
        else { return nil }
        workID = "\(info.st_dev):\(info.st_ino)"

        let previousURL = origin == destination ? work.appending(path: "Previous.app") : origin
        guard let backup = Bundle(url: previousURL),
              let identifier = backup.bundleIdentifier,
              let executable = backup.executableURL,
              signatureMatches(previousURL, requirement: previousRequirement)
        else { return nil }
        bundleIdentifier = identifier
        executableName = executable.lastPathComponent
    }

    private func matchesInstalledCopy() -> Bool {
        FileIdentity(at: destination).matchesDirectoryID(installedID) &&
            signatureMatches(destination, requirement: candidateRequirement)
    }

    func canLaunch() -> Bool {
        guard let fd = openWorkDirectory() else { return false }
        defer { close(fd) }
        guard case .missing = marker("Restoring", in: fd) else { return false }
        return expectedCopyMatches(in: fd) && matchesInstalledCopy()
    }

    func started() -> Bool {
        guard let fd = openWorkDirectory() else { return false }
        defer { close(fd) }
        guard case .missing = marker("Restoring", in: fd),
              case let .present(info, _) = marker("Started", in: fd),
              privateRegularFile(info),
              expectedCopyMatches(in: fd)
        else { return false }
        return matchesInstalledCopy()
    }

    func lockTransaction() throws -> Int32 {
        guard let work = openWorkDirectory() else { throw RecoveryLockError.unavailable }
        defer { close(work) }
        return try lockRecovery(in: work)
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
              signatureMatches(previous, requirement: previousRequirement)
        else { throw RestoreError.previousCopyUnavailable }

        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw RestoreError.installedCopyChanged }
        defer { close(parentFD) }
        guard FileIdentity(in: parentFD, named: work.lastPathComponent).matchesDirectoryID(workID)
        else { throw RestoreError.installedCopyChanged }

        let destinationName = destination.lastPathComponent
        let previousName = previous.lastPathComponent
        switch FileIdentity(in: parentFD, named: destinationName) {
        case .missing:
            // Gatekeeper or the user may have moved the candidate to Trash.
            try recordRestoring(in: fd)
            if origin == destination {
                guard FileIdentity(in: fd, named: previousName).matchesDirectoryID(previousID),
                      renameatx_np(fd, previousName, parentFD, destinationName,
                                   UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
                else { throw RestoreError.moveFailed }
            }
        case .present:
            guard matchesInstalledCopy() else { throw RestoreError.installedCopyChanged }
            if origin == destination {
                guard isLocalAPFS(directory: parentFD) else { throw RestoreError.moveFailed }
                try recordRestoring(in: fd)
                guard FileIdentity(in: fd, named: previousName).matchesDirectoryID(previousID),
                      FileIdentity(in: parentFD, named: destinationName).matchesDirectoryID(installedID),
                      renameatx_np(fd, previousName, parentFD, destinationName,
                                   UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0,
                      FileIdentity(in: fd, named: previousName).matchesDirectoryID(installedID),
                      signatureMatches(previous, requirement: candidateRequirement)
                else { throw RestoreError.moveFailed }
            } else {
                let failedName = "Failed.app"
                try recordRestoring(in: fd)
                guard FileIdentity(at: origin).matchesDirectoryID(previousID),
                      FileIdentity(in: parentFD, named: destinationName).matchesDirectoryID(installedID),
                      renameatx_np(parentFD, destinationName, fd, failedName,
                                   UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
                else { throw RestoreError.moveFailed }
                guard FileIdentity(in: fd, named: failedName).matchesDirectoryID(installedID) else {
                    _ = renameatx_np(fd, failedName, parentFD, destinationName,
                                     UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY))
                    throw RestoreError.installedCopyChanged
                }
            }
        case .unreadable:
            throw RestoreError.installedCopyChanged
        }

        guard FileIdentity(at: origin).matchesDirectoryID(previousID),
              signatureMatches(origin, requirement: previousRequirement)
        else { throw RestoreError.moveFailed }
        return origin
    }

    private func recordRestoring(in directory: Int32) throws {
        let name = "Restoring"
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        var file = openat(directory, name, flags | O_CREAT | O_EXCL, mode_t(0o600))
        if file < 0 && errno == EEXIST {
            // Resume an interrupted restore only after the caller has checked the bundle identities again.
            file = openat(directory, name, flags)
        }
        guard file >= 0 else { throw RestoreError.moveFailed }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, privateRegularFile(info), info.st_size == 0,
              fsync(file) == 0, fsync(directory) == 0,
              case let .present(live, _) = marker(name, in: directory),
              privateRegularFile(live), live.st_size == 0,
              live.st_dev == info.st_dev, live.st_ino == info.st_ino
        else { throw RestoreError.moveFailed }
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
        FileIdentity(in: fd, named: name)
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
              case let .present(current, _) = marker("Expected", in: directory)
        else { return false }
        return privateRegularFile(current) && current.st_ino == info.st_ino && current.st_dev == info.st_dev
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

}

private enum LaunchNotice {
    case waiting, failed, unavailable

    static func resolve(failed: Bool, verified: Bool) -> Self {
        guard verified else { return .unavailable }
        return failed ? .failed : .waiting
    }

    var canReveal: Bool { self != .unavailable }

    func text(russian: Bool) -> String {
        switch self {
        case .waiting:
            return russian
                ? "Запуск обновления пока не подтверждён. Проверьте, нет ли сообщения macOS. Если новая версия не открылась, можно восстановить предыдущую."
                : "The update hasn’t confirmed startup yet. Check for a macOS message. If the new version didn’t open, you can restore the previous version."
        case .failed:
            return russian
                ? "Не удалось запустить обновление. Можно показать установленную копию в папке «Программы» или восстановить предыдущую версию."
                : "The update couldn’t launch. You can show the installed copy in Applications or restore the previous version."
        case .unavailable:
            return russian
                ? "Не удалось проверить обновление в «Программах». Можно попробовать восстановить предыдущую версию."
                : "The update in Applications could not be verified. You can try restoring the previous version."
        }
    }
}

@MainActor
private final class RecoveryController: NSObject, NSApplicationDelegate {
    private let update: PendingUpdate
    private var window: NSWindow?
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let retryButton = NSButton()
    private let restoreButton = NSButton()
    private let showInstalledAppButton = NSButton()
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
            showRecovery(LaunchNotice.unavailable.text(russian: update.russian))
            return
        }
        launchInFlight = true
        retryButton.isEnabled = false
        launchDeadline = Date().addingTimeInterval(12)
        let configuration = exactConfiguration()
        configuration.arguments = ["--selective-remote-update-started", update.work.path]
        NSWorkspace.shared.openApplication(at: update.destination, configuration: configuration) { [weak self] application, error in
            let failed = application == nil || error != nil
            Task { @MainActor in
                guard let self, !self.diskRestored else { return }
                self.launchInFlight = false
                self.retryButton.isEnabled = true
                if failed, !self.update.started() { self.showLaunchNotice(failed: true) }
            }
        }
    }

    private func showLaunchNotice(failed: Bool) {
        let notice = LaunchNotice.resolve(failed: failed, verified: update.canLaunch())
        showRecovery(notice.text(russian: update.russian), canRevealInstalledApp: notice.canReveal)
    }

    private func pollLaunch() {
        guard !diskRestored else { return }
        if update.started() { Darwin.exit(0) }
        if Date() >= launchDeadline {
            launchDeadline = .distantFuture
            showLaunchNotice(failed: false)
        }
    }

    @objc private func retry() {
        if diskRestored {
            openRestoredApp(at: update.origin)
        } else {
            showInstalledAppButton.isHidden = true
            showCopiesButton.isHidden = true
            detail.stringValue = LaunchNotice.waiting.text(russian: update.russian)
            launchCandidate()
        }
    }

    @objc private func openSystemSettings() {
        NSWorkspace.shared.open(URL(filePath: "/System/Applications/System Settings.app"))
    }

    @objc private func revealInstalledApp() {
        guard !diskRestored else { return }
        guard update.canLaunch() else {
            showRecovery(LaunchNotice.unavailable.text(russian: update.russian))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([update.destination])
    }

    @objc private func revealRecoveryCopies() {
        NSWorkspace.shared.activateFileViewerSelecting([update.work])
    }

    @objc private func restore() {
        guard !diskRestored else { return }
        launchDeadline = .distantFuture
        showInstalledAppButton.isHidden = true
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
                showInstalledAppButton.isHidden = !update.canLaunch()
                if case .storageStarted = error { restoreButton.isEnabled = false }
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

    private func message(_ ru: String, _ en: String) -> String {
        update.russian ? ru : en
    }

    private func showRecovery(_ status: String, canRevealInstalledApp: Bool = false) {
        launchDeadline = .distantFuture
        detail.stringValue = status
        showInstalledAppButton.isHidden = !canRevealInstalledApp
        if let window {
            if !window.isVisible { window.makeKeyAndOrderFront(nil) }
            return
        }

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
        showInstalledAppButton.title = message("Показать в «Программах»", "Show in Applications")
        showInstalledAppButton.bezelStyle = .rounded
        showInstalledAppButton.target = self
        showInstalledAppButton.action = #selector(revealInstalledApp)
        showInstalledAppButton.setAccessibilityIdentifier("show-installed-update")
        showCopiesButton.title = message("Показать копии в Finder", "Show Copies in Finder")
        showCopiesButton.bezelStyle = .rounded
        showCopiesButton.target = self
        showCopiesButton.action = #selector(revealRecoveryCopies)
        showCopiesButton.isHidden = true
        showCopiesButton.setAccessibilityIdentifier("show-update-recovery-copies")

        let launchActions = NSStackView(views: [settings, retryButton])
        launchActions.spacing = 8
        detail.maximumNumberOfLines = 0
        detail.preferredMaxLayoutWidth = 376
        detail.lineBreakMode = .byWordWrapping
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [title, detail, launchActions, showInstalledAppButton, restoreButton, showCopiesButton])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 11
        content.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)

        let recovery = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 450, height: 298),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        recovery.contentMinSize = NSSize(width: 420, height: 280)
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
        case "identity":
            guard arguments.count == 2, arguments[1].hasPrefix("/"),
                  let identity = CommunityUpdateDirectoryIdentity(at: URL(filePath: arguments[1]))
            else { Darwin.exit(64) }
            print(identity.recordedValue)
        case "move":
            guard arguments.count == 3, arguments[1...2].allSatisfy({ $0.hasPrefix("/") }) else { Darwin.exit(64) }
            let source = URL(filePath: arguments[1]).standardizedFileURL
            let destination = URL(filePath: arguments[2]).standardizedFileURL
            Darwin.exit(exclusiveMove(source, to: destination) ? 0 : 1)
        case "publish", "discard-unpublished":
            guard let publication = Publication(Array(arguments.dropFirst())) else { Darwin.exit(64) }
            Darwin.exit(publication.perform(arguments.first == "publish" ? .publish : .discardUnpublished))
        case "link":
            guard arguments.count == 3 else { Darwin.exit(64) }
            Darwin.exit(linkRecoveryCommand(arguments[1], destinationPath: arguments[2]))
        case "launch":
            guard let update = PendingUpdate(Array(arguments.dropFirst())) else { Darwin.exit(64) }
            let recoveryLock: Int32
            do { recoveryLock = try update.lockTransaction() }
            catch RecoveryLockError.active { Darwin.exit(72) }
            catch { Darwin.exit(71) }
            defer { close(recoveryLock) }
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

