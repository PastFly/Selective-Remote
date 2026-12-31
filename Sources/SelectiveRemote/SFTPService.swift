import Darwin
import Foundation

enum SFTPServiceError: LocalizedError, Sendable {
    case executableUnavailable
    case unsupportedPath
    case invalidName
    case invalidPermissions
    case invalidNumericID
    case authenticationRequired
    case hostKeyChanged
    case commandFailed(String)

    static func masterFailure(status: Int32, stderr: String) -> SFTPServiceError {
        if SSHKnownHostsService.isHostKeyMismatch(stderr) { return .hostKeyChanged }
        if status == 255 { return .authenticationRequired }
        return .commandFailed(UpdateLocalization.text(
            ru: "не удалось создать управляющее SSH-соединение (код \(status))",
            en: "could not establish the SSH control connection (code \(status))"
        ))
    }

    // The master has already authenticated. A file or directory can still deny access.
    static func batchFailure(status: Int32, output: String) -> SFTPServiceError {
        let message = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 1, message == "Permission denied" || message.hasSuffix(": Permission denied") {
            return .commandFailed(UpdateLocalization.text(
                ru: "Нет доступа к файлу или папке. Проверьте права на чтение и запись.",
                en: "Access to the file or folder was denied. Check read and write permissions."
            ))
        }
        // A tail alone can lose the command prompt and expose the rest of its arguments.
        // Keep short diagnostics intact for the operation-specific folder messages.
        if message.count > 4_000 {
            return .commandFailed(String(SFTPFolderFailure.visible(message).suffix(4_000)))
        }
        return .commandFailed(message.isEmpty
            ? UpdateLocalization.text(ru: "команда завершилась с кодом \(status)", en: "command exited with code \(status)")
            : message)
    }

    private static func commandDescription(_ message: String) -> String {
        let detail = SFTPFolderFailure.visible(message)
        return UpdateLocalization.text(ru: "Ошибка SFTP: \(detail)", en: "SFTP error: \(detail)")
    }

    var errorDescription: String? {
        switch self {
        case .executableUnavailable:
            UpdateLocalization.text(ru: "Системная команда /usr/bin/sftp недоступна", en: "The system command /usr/bin/sftp is unavailable")
        case .unsupportedPath:
            UpdateLocalization.text(ru: "Путь SFTP содержит недопустимый перенос строки или нулевой символ", en: "The SFTP path contains an invalid newline or null character")
        case .invalidName:
            UpdateLocalization.text(ru: "Имя не должно быть пустым, равно «.» или «..», содержать /, перенос строки или нулевой символ", en: "Name must not be empty, equal to ‘.’ or ‘..’, or contain /, a newline, or a null character")
        case .invalidPermissions:
            UpdateLocalization.text(ru: "Права доступа должны быть записаны тремя или четырьмя восьмеричными цифрами, например 755 или 0644", en: "Permissions must contain three or four octal digits, such as 755 or 0644")
        case .invalidNumericID:
            UpdateLocalization.text(ru: "UID и GID должны быть целыми неотрицательными числами", en: "UID and GID must be nonnegative integers")
        case .authenticationRequired:
            UpdateLocalization.text(
                ru: "SSH-сервер отклонил аутентификацию SFTP. Проверьте логин, пароль или SSH-ключ и повторите подключение.",
                en: "The SSH server rejected SFTP authentication. Check the username, password, or SSH key and reconnect."
            )
        case .hostKeyChanged:
            UpdateLocalization.text(
                ru: "Ключ SSH-сервера изменился. Проверьте его перед повторным подключением.",
                en: "The SSH server key changed. Verify it before reconnecting."
            )
        case let .commandFailed(message):
            Self.commandDescription(message)
        }
    }
}

struct SFTPRemoteEntry: Identifiable, Equatable, Sendable {
    let name: String
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let size: Int64?
    let permissions: String
    let owner: String
    let group: String
    let modifiedText: String
    let modificationDate: Date?

    var id: String { name }

    func sizeText(language: AppLanguage) -> String {
        guard let size else { return "—" }
        return language.sftpByteCount(size)
    }

    var ownerText: String {
        group.isEmpty ? owner : "\(owner):\(group)"
    }

    var modeText: String {
        SFTPPermissionFormatter.octal(fromSymbolic: permissions) ?? "—"
    }
}

enum SFTPFileSortField: String, CaseIterable, Identifiable, Sendable {
    case name
    case size
    case modified
    case owner
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: UpdateLocalization.text(ru: "Имя", en: "Name")
        case .size: UpdateLocalization.text(ru: "Размер", en: "Size")
        case .modified: UpdateLocalization.text(ru: "Изменён", en: "Modified")
        case .owner: UpdateLocalization.text(ru: "Владелец", en: "Owner")
        case .permissions: UpdateLocalization.text(ru: "Доступ", en: "Permissions")
        }
    }
}

enum SFTPSortDirection: String, CaseIterable, Identifiable, Sendable {
    case ascending
    case descending

    var id: String { rawValue }
    var title: String {
        self == .ascending
            ? UpdateLocalization.text(ru: "По возрастанию", en: "Ascending")
            : UpdateLocalization.text(ru: "По убыванию", en: "Descending")
    }
    var systemImage: String {
        self == .ascending ? "arrow.up" : "arrow.down"
    }
}

struct SFTPPathCrumb: Identifiable, Equatable, Sendable {
    let title: String
    let path: String

    var id: String { path }
}

enum SFTPNameFilter {
    static func matches(_ name: String, query: String) -> Bool {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty || name.localizedCaseInsensitiveContains(normalized)
    }
}

enum SFTPPermissionFormatter {
    static func symbolic(
        mode: Int,
        isDirectory: Bool,
        isSymbolicLink: Bool
    ) -> String {
        let type = isDirectory ? "d" : isSymbolicLink ? "l" : "-"
        let masks = [
            0o400, 0o200, 0o100,
            0o040, 0o020, 0o010,
            0o004, 0o002, 0o001
        ]
        let characters = Array("rwxrwxrwx")
        var result = type
        for (index, mask) in masks.enumerated() {
            var value = mode & mask == 0 ? "-" : String(characters[index])
            if index == 2, mode & 0o4000 != 0 {
                value = mode & mask == 0 ? "S" : "s"
            } else if index == 5, mode & 0o2000 != 0 {
                value = mode & mask == 0 ? "S" : "s"
            } else if index == 8, mode & 0o1000 != 0 {
                value = mode & mask == 0 ? "T" : "t"
            }
            result += value
        }
        return result
    }

    static func octal(fromSymbolic permissions: String) -> String? {
        let core = Array(permissions.prefix(10))
        guard core.count == 10 else { return nil }
        var mode = 0
        let masks = [
            0o400, 0o200, 0o100,
            0o040, 0o020, 0o010,
            0o004, 0o002, 0o001
        ]
        for index in 0..<9 {
            let character = core[index + 1]
            if index % 3 == 2 {
                if character == "x" || character == "s" || character == "t" {
                    mode |= masks[index]
                }
            } else if character != "-" {
                mode |= masks[index]
            }
        }
        if core[3] == "s" || core[3] == "S" { mode |= 0o4000 }
        if core[6] == "s" || core[6] == "S" { mode |= 0o2000 }
        if core[9] == "t" || core[9] == "T" { mode |= 0o1000 }
        return String(format: "%04o", mode)
    }

    static func normalizedMode(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...4).contains(trimmed.count),
              trimmed.allSatisfy({ $0 >= "0" && $0 <= "7" })
        else {
            throw SFTPServiceError.invalidPermissions
        }
        return trimmed.count == 3 ? "0\(trimmed)" : trimmed
    }
}

enum SFTPRemoteEntrySorter {
    static func sorted(
        _ entries: [SFTPRemoteEntry],
        by field: SFTPFileSortField,
        direction: SFTPSortDirection
    ) -> [SFTPRemoteEntry] {
        entries.sorted { left, right in
            if left.isDirectory != right.isDirectory {
                return left.isDirectory
            }
            let comparison: ComparisonResult
            switch field {
            case .name:
                comparison = left.name.localizedCaseInsensitiveCompare(right.name)
            case .size:
                comparison = compare(left.size ?? -1, right.size ?? -1)
            case .modified:
                comparison = compare(
                    left.modificationDate ?? .distantPast,
                    right.modificationDate ?? .distantPast
                )
            case .owner:
                comparison = left.ownerText.localizedCaseInsensitiveCompare(right.ownerText)
            case .permissions:
                comparison = left.permissions.compare(right.permissions)
            }
            if comparison == .orderedSame {
                return left.name.localizedCaseInsensitiveCompare(right.name)
                    == .orderedAscending
            }
            return direction == .ascending
                ? comparison == .orderedAscending
                : comparison == .orderedDescending
        }
    }

    private static func compare<T: Comparable>(
        _ left: T,
        _ right: T
    ) -> ComparisonResult {
        if left < right { return .orderedAscending }
        if left > right { return .orderedDescending }
        return .orderedSame
    }
}

private final class SFTPMasterErrorCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    func append(_ chunk: Data) {
        lock.withLock {
            if bytes.count < 16_384 {
                bytes.append(chunk.prefix(16_384 - bytes.count))
            }
        }
    }

    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
}

private final class SFTPMasterConnectionManager: @unchecked Sendable {
    let owner = SFTPProcessOwner()

    func ensureMaster(
        settings: SSHConnectionSettings,
        executable: String
    ) throws -> SFTPProcessOwner.Session {
        let session = try owner.session(for: settings)
        let controlPath = session.controlPath
        return try session.bootstrap.withLock(controlPath) {
            if let master = session.master, master.isRunning {
                guard controlSocketIsAlive(session: session, executable: executable) else {
                    throw SFTPServiceError.commandFailed(
                        UpdateLocalization.text(ru: "Сеанс SFTP недоступен. Переподключитесь.", en: "SFTP session unavailable. Reconnect.")
                    )
                }
                return session
            }
            // Do not adopt, remove or send -O exit to a socket we did not open.
            guard !FileManager.default.fileExists(atPath: controlPath) else {
                throw SFTPServiceError.commandFailed(
                    UpdateLocalization.text(ru: "Сокет SFTP занят. Переподключитесь.", en: "SFTP socket is busy. Reconnect.")
                )
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = SFTPService.persistentMasterArguments(settings: settings, controlPath: controlPath)
            let passwordCredential: KeychainCredentialReference? =
                (settings.authenticationMode == .automatic || settings.authenticationMode == .password)
                ? KeychainService.credentialReference(profileID: settings.profileID, kind: .ssh)
                : nil
            var environment = try SSHKeyService.backgroundAuthenticationEnvironment(
                settings: settings,
                passwordCredential: passwordCredential,
                proxyPasswordCredential: settings.proxyMode == .none ? nil : KeychainService.credentialReference(
                    profileID: settings.profileID,
                    kind: .proxy
                ),
                jumpHostPasswordCredential: settings.jumpHostProfileID.map {
                    KeychainService.credentialReference(profileID: $0, kind: .ssh)
                }
            )
            environment["SELECTIVEREMOTE_SFTP_OWNED_MASTER"] = "1"
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            let errorPipe = Pipe()
            let errorCapture = SFTPMasterErrorCapture()
            let errorReadDone = DispatchSemaphore(value: 0)
            process.standardError = errorPipe

            do {
                try owner.launch(process, for: session, bootstrap: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SSHServiceError.launchFailed(error.localizedDescription)
            }
            let errorReader = errorPipe.fileHandleForReading
            DispatchQueue.global(qos: .utility).async {
                while let chunk = try? errorReader.read(upToCount: 4_096), !chunk.isEmpty {
                    errorCapture.append(chunk)
                }
                errorReadDone.signal()
            }
            // -N stays in the foreground. Only this Process may own the socket.
            let deadline = ContinuousClock.now + .seconds(60)
            while process.isRunning {
                if ContinuousClock.now >= deadline {
                    if process.isRunning { process.terminate() }
                    throw SFTPServiceError.commandFailed(UpdateLocalization.text(
                        ru: "Время подключения SFTP истекло. Переподключитесь.",
                        en: "SFTP connection timed out. Reconnect."
                    ))
                }
                if controlSocketIsAlive(session: session, executable: executable) {
                    session.master = process
                    return session
                }
                Thread.sleep(forTimeInterval: 0.05)
            }

            try? errorPipe.fileHandleForWriting.close()
            _ = errorReadDone.wait(timeout: .now() + 1)
            throw SFTPServiceError.masterFailure(
                status: process.terminationStatus,
                stderr: errorCapture.text
            )
        }
    }

    private func controlSocketIsAlive(
        session: SFTPProcessOwner.Session,
        executable: String
    ) -> Bool {
        let settings = session.settings
        let controlPath = session.controlPath
        guard FileManager.default.fileExists(atPath: controlPath) else {
            return false
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        var arguments = SSHService.workspaceOpenSSHArguments() + [
            "-S", controlPath,
            "-O", "check",
            "-o", "ForkAfterAuthentication=no",
            "-p", String(settings.port)
        ]
        if !settings.username.isEmpty {
            arguments += ["-o", "User=\(settings.username)"]
        }
        arguments.append(settings.host)
        process.arguments = arguments
        process.environment = SSHKeyService.processEnvironment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try owner.launch(process, for: session)
            return SFTPProcessOwner.checkResult(process, timeout: .seconds(2))
        } catch {
            return false
        }
    }
}

enum SFTPService {
    private static let executable = "/usr/bin/sftp"
    private static let sshExecutable = "/usr/bin/ssh"
    private static let masterManager = SFTPMasterConnectionManager()

    static func retainMasterConnection(settings: SSHConnectionSettings) {
        try? masterManager.owner.retain(settings)
    }

    static func releaseMasterConnection(settings: SSHConnectionSettings) {
        masterManager.owner.release(settings)
    }

    static func shutdown() -> Bool {
        masterManager.owner.shutdown()
    }

    static func list(
        settings: SSHConnectionSettings,
        directory: String,
        control: SFTPProcessControl? = nil
    ) throws -> [SFTPRemoteEntry] {
        let output = try runBatch(
            settings: settings,
            commands: ["ls -la \(try quotedPath(directory))"],
            control: control
        )
        let entries = parseListing(output, directory: directory)
        if entries.isEmpty, listingContainsUnparsedEntries(output) {
            let sample = listingDiagnosticSample(output)
            throw SFTPServiceError.commandFailed(
                UpdateLocalization.text(
                    ru: "сервер вернул список файлов в неизвестном формате. Фрагмент ответа: \(sample)",
                    en: "the server returned a file list in an unknown format. Response excerpt: \(sample)"
                )
            )
        }
        return entries
    }

    static func remoteSize(
        settings: SSHConnectionSettings,
        remotePath: String
    ) throws -> Int64? {
        let output = try runBatch(
            settings: settings,
            commands: ["ls -ln \(try quotedPath(remotePath))"]
        )
        return parseListing(output).first?.size
    }

    static func download(
        settings: SSHConnectionSettings,
        remotePath: String,
        localURL: URL,
        isDirectory: Bool = false,
        control: SFTPProcessControl? = nil
    ) throws {
        _ = try runBatch(
            settings: settings,
            commands: [
                try downloadCommand(
                    remotePath: remotePath,
                    localURL: localURL,
                    isDirectory: isDirectory
                )
            ],
            control: control
        )
    }

    static func upload(
        settings: SSHConnectionSettings,
        localURL: URL,
        destination: SFTPUploadDestination,
        retry: Bool,
        control: SFTPProcessControl
    ) throws {
        // Keep the existing lease until staged publication or cleanup has finished.
        try control.checkCancellation()
        try masterManager.owner.withPublication(for: settings) {
            try destination.send(localURL, retry: retry, control: control) { command, current in
                _ = try runBatch(settings: settings, commands: [command], control: current)
            }
        }
    }

    static func uploadFileContents(
        settings: SSHConnectionSettings,
        document: SFTPRemoteTextDocument,
        text: String,
        control: SFTPProcessControl
    ) throws {
        try control.checkCancellation()
        try masterManager.owner.withPublication(for: settings) {
            try document.publish(text, control: control) { command, current in
                try runBatch(settings: settings, commands: [command], control: current)
            }
        }
    }

    static func createDirectory(
        settings: SSHConnectionSettings,
        remotePath: String
    ) throws {
        _ = try runBatch(
            settings: settings,
            commands: ["mkdir \(try quotedPath(remotePath))"]
        )
    }

    static func rename(
        settings: SSHConnectionSettings, entry: SFTPRemoteEntry, in directory: String,
        to name: String, control: SFTPProcessControl
    ) throws {
        try masterManager.owner.withSession(for: settings) {
            try rename(entry, in: directory, to: name, control: control) { line, current in
                try runBatch(settings: settings, commands: [line], control: current)
            }
        }
    }

    static var renameConflict: SFTPServiceError {
        .commandFailed(UpdateLocalization.text(
            ru: "Не удалось проверить имена или файл изменился. Обновите список и выберите объект заново.",
            en: "Could not verify the names or the file changed. Refresh the list and select the item again."
        ))
    }

    static func rename(
        _ entry: SFTPRemoteEntry, in directory: String, to name: String,
        control: SFTPProcessControl, run: (String, SFTPProcessControl?) throws -> String
    ) throws {
        guard try validatedName(entry.name) == entry.name, try validatedName(name) == name,
              !directory.isEmpty else { throw SFTPServiceError.invalidName }
        // Keep relative names literal even when they start with '-' or '~'.
        let path = directory.hasPrefix("/") || directory == "." ? directory : "./" + directory
        let from = path == "." ? "./" + entry.name : joinedRemotePath(path, entry.name)
        let to = path == "." ? "./" + name : joinedRemotePath(path, name)
        let command = try renameCommand(from: from, to: to)
        let listing = "ls -la \(try quotedPath(path))"
        // OpenSSH rename can overwrite. Never rely on the displayed listing. SFTP
        // has no CAS against external changes between this check and the rename.
        try control.beginCommit {
            let output = try run(listing, control)
            var found = false
            for line in output.components(separatedBy: .newlines) {
                if line.isEmpty || line == "sftp> " + listing { continue }
                guard let row = parseListingLine(line, directory: path, stripLinkTarget: false) else {
                    let tokens = listingTokens(in: line)
                    guard let first = tokens.first, isPermissionToken(first.value),
                          let last = tokens.last, isCurrentOrParentDirectory(last.value) else {
                        throw renameConflict
                    }
                    continue
                }
                guard !row.name.contains("/") else { throw renameConflict }
                // OpenSSH can print " -> " as part of a literal link name.
                // Reject ambiguous prefixes as well as exact name collisions.
                if row.isSymbolicLink {
                    for candidate in [entry.name, name] where row.name.range(
                        of: candidate + " -> ", options: [.anchored, .caseInsensitive]
                    ) != nil { throw renameConflict }
                }
                guard row.name.caseInsensitiveCompare(name) != .orderedSame else {
                    throw SFTPLocalFileError.targetExists(name)
                }
                if row.name == entry.name {
                    // Folder sizes can be enriched after the directory was listed.
                    guard !found, row.name.utf8.elementsEqual(entry.name.utf8),
                          row.permissions == entry.permissions, row.owner == entry.owner,
                          row.group == entry.group, row.modifiedText == entry.modifiedText,
                          row.isDirectory == entry.isDirectory, row.isDirectory || row.size == entry.size
                    else { throw renameConflict }
                    found = true
                }
            }
            guard found else { throw renameConflict }
        }
        _ = try run(command, nil)
    }

    static func remove(
        settings: SSHConnectionSettings,
        remotePath: String,
        isDirectory: Bool
    ) throws {
        try removeMany(
            settings: settings,
            items: [(path: remotePath, isDirectory: isDirectory)]
        )
    }

    static func removeMany(
        settings: SSHConnectionSettings,
        items: [(path: String, isDirectory: Bool)]
    ) throws {
        guard !items.isEmpty else { return }
        try masterManager.owner.withSession(for: settings) {
            try removeMany(items: items, shell: { command in
                try runRemoteShellCommand(settings: settings, command: command)
            }, sftp: { path, isDirectory in
                if isDirectory {
                    try removeDirectoryRecursively(settings: settings, remotePath: path)
                } else {
                    _ = try runBatch(
                        settings: settings,
                        commands: [try removeCommand(remotePath: path, isDirectory: false)]
                    )
                }
            })
        }
    }

    static func removeMany(
        items: [(path: String, isDirectory: Bool)],
        shell: (String) throws -> String,
        sftp: (String, Bool) throws -> Void
    ) throws {
        guard !items.isEmpty else { return }
        var files: [String] = []
        var directories: [String] = []
        for item in items {
            try validateRemovalTarget(item.path)
            let path = try shellQuoted(item.path)
            if item.isDirectory { directories.append(path) } else { files.append(path) }
        }

        // Choose the transport before deleting anything. An error after rm may
        // mean the server deleted all or part of the selection and lost the reply.
        let supportsRemove: Bool
        do {
            supportsRemove = try shell("command -v rm >/dev/null && printf '%s' sr-rm-ready") == "sr-rm-ready"
        } catch SFTPServiceError.commandFailed {
            supportsRemove = false // internal-sftp can refuse remote commands
        }
        try Task.checkCancellation()
        if supportsRemove {
            // If the selected file has since become a directory, refuse to
            // descend into the replacement. Only explicit folders recurse.
            if !files.isEmpty { _ = try shell("rm -f -- \(files.joined(separator: " "))") }
            try Task.checkCancellation()
            if !directories.isEmpty { _ = try shell("rm -rf -- \(directories.joined(separator: " "))") }
        } else {
            for item in items {
                try Task.checkCancellation()
                try sftp(item.path, item.isDirectory)
            }
        }
    }

    /// OpenSSH sftp's `rmdir` only removes empty directories and `rm` has no
    /// portable recursive flag. Walk the tree through SFTP, remove children
    /// first, then remove the directory itself. Symlinks are listed as files,
    /// so they are unlinked rather than followed.
    private static func removeDirectoryRecursively(
        settings: SSHConnectionSettings,
        remotePath: String
    ) throws {
        let children = try list(settings: settings, directory: remotePath)
        for child in children {
            try Task.checkCancellation()
            guard child.name != ".", child.name != ".." else { continue }
            let childPath = joinedRemotePath(remotePath, child.name)
            if child.isDirectory {
                try removeDirectoryRecursively(settings: settings, remotePath: childPath)
            } else {
                _ = try runBatch(
                    settings: settings,
                    commands: [try removeCommand(remotePath: childPath, isDirectory: false)]
                )
            }
        }
        _ = try runBatch(
            settings: settings,
            commands: [try removeCommand(remotePath: remotePath, isDirectory: true)]
        )
    }


    private static func validateRemovalTarget(_ path: String) throws {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/", trimmed != ".", trimmed != "~" else {
            throw SFTPServiceError.unsupportedPath
        }
    }

    private static func shellQuoted(_ path: String) throws -> String {
        guard !path.contains("\0"), !path.contains(where: \.isNewline) else {
            throw SFTPServiceError.unsupportedPath
        }
        return "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    @discardableResult
    private static func runRemoteShellCommand(
        settings: SSHConnectionSettings,
        command: String,
        directorySizeTimeout: Duration? = nil
    ) throws -> String {
        guard FileManager.default.isExecutableFile(atPath: sshExecutable) else {
            throw SFTPServiceError.executableUnavailable
        }
        let session = try masterManager.ensureMaster(settings: settings, executable: sshExecutable)
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: sshExecutable)
        var arguments = SSHService.workspaceOpenSSHArguments() + [
            "-p", String(settings.port),
            "-o", "BatchMode=yes",
            "-o", "ControlPath=\(session.controlPath)",
            "-o", "ClearAllForwardings=yes",
            "-o", "ControlMaster=no",
            "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no",
            "-o", "ProxyCommand=/usr/bin/false"
        ]
        if !settings.username.isEmpty { arguments += ["-o", "User=\(settings.username)"] }
        arguments += [settings.host, command]
        process.arguments = arguments
        process.environment = SSHKeyService.processEnvironment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try masterManager.owner.launch(process, for: session)
        return try shellResult(process, output: output, directorySizeTimeout: directorySizeTimeout)
    }

    static func shellResult(_ process: Process, output: Pipe, directorySizeTimeout: Duration?) throws -> String {
        let data: Data
        if let timeout = directorySizeTimeout {
            data = try readDirectoryProbe(process, output: output, timeout: timeout)
        } else {
            data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw SFTPServiceError.commandFailed(
                text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? UpdateLocalization.text(ru: "удалённая команда завершилась с кодом \(process.terminationStatus)", en: "remote command exited with code \(process.terminationStatus)")
                    : String(text.suffix(4_000))
            )
        }
        return text
    }

    /// A listing hint must not occupy a worker indefinitely. Wait for both EOF
    /// and exit: an SSH mux peer can retain a pipe even after the client exits.
    private static func readDirectoryProbe(_ process: Process, output: Pipe, timeout: Duration) throws -> Data {
        let deadline = ContinuousClock.now + timeout
        let reader = output.fileHandleForReading
        let fd = reader.fileDescriptor
        defer {
            if process.isRunning { process.terminate() }
            try? reader.close()
        }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var bytes = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        var truncated = false
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                bytes.append(chunk, count: count)
                if bytes.count > 65_536 {
                    // Retain the diagnostic tail, never parse a shifted list of sizes.
                    bytes.removeFirst(bytes.count - 65_536)
                    truncated = true
                }
                continue
            }
            if count == 0, !process.isRunning {
                if truncated && process.terminationStatus == 0 { throw POSIXError(.EOVERFLOW) }
                return bytes
            }
            if count < 0 && errno != EAGAIN && errno != EINTR {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if !process.isRunning && process.terminationStatus != 0 { return bytes }
        throw POSIXError(.ETIMEDOUT)
    }

    /// Returns the current byte size of a remote file. Prefer one lightweight
    /// shell `wc` over parsing `sftp ls` output; accounts restricted to
    /// internal-sftp automatically fall back to the portable SFTP probe.
    static func transferFileSize(
        settings: SSHConnectionSettings,
        remotePath: String
    ) -> Int64? {
        if let expression = try? shellPathExpression(remotePath),
           let output = try? runRemoteShellCommand(
               settings: settings,
               command: "wc -c < \(expression)"
           ),
           let first = output.split(whereSeparator: { $0.isWhitespace }).first,
           let bytes = Int64(first) {
            return bytes
        }
        return try? remoteSize(settings: settings, remotePath: remotePath)
    }

    typealias DirectorySizeProbe = (SSHConnectionSettings, String, Duration?) throws -> String

    /// Returns the current transferred byte count for either a file or a
    /// directory. Directory progress uses one lightweight `du` over the
    /// existing SSH master connection; restricted SFTP-only accounts simply
    /// return nil and keep the UI's indeterminate linear progress bar.
    static func transferItemSize(
        settings: SSHConnectionSettings,
        remotePath: String,
        isDirectory: Bool,
        directoryProbe: DirectorySizeProbe = runRemoteShellCommand
    ) -> Int64? {
        guard isDirectory else {
            return transferFileSize(settings: settings, remotePath: remotePath)
        }
        // "." preserves the complete, unmodified path, including "~/" and absolute paths.
        return directorySizes(
            settings: settings, directory: ".", names: [remotePath], directoryProbe: directoryProbe
        )[remotePath]
    }

    /// Calculates recursive sizes of the listed child directories in one SSH
    /// process. Each output line corresponds to one requested name; failures
    /// stay nil and do not prevent the rest of the list from updating.
    static func directorySizes(
        settings: SSHConnectionSettings,
        directory: String,
        names: [String],
        directoryProbe: DirectorySizeProbe = runRemoteShellCommand
    ) -> [String: Int64] {
        let safeNames = names.filter { !$0.contains("\0") && !$0.contains(where: \.isNewline) }
        guard !safeNames.isEmpty else { return [:] }
        var expressions: [String] = []
        for name in safeNames {
            let path = joinedRemotePath(directory, name)
            guard let expression = try? shellPathExpression(path) else { continue }
            expressions.append(expression)
        }
        guard expressions.count == safeNames.count else { return [:] }
        let joined = expressions.joined(separator: " ")
        let command = "for p in \(joined); do "
            + "s=$(du -sk -- \"$p\" 2>/dev/null) || s=''; "
            + "printf '%s\\n' \"$s\" | awk 'NR==1 {print $1}'; done"
        guard let output = try? directoryProbe(settings, command, .seconds(2)) else { return [:] }
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        var result: [String: Int64] = [:]
        guard lines.count == safeNames.count + 1, lines.last == "" else { return [:] }
        for (index, name) in safeNames.enumerated() {
            let value = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if let kib = Int64(value), kib >= 0, kib <= Int64.max / 1024 { result[name] = kib * 1024 }
        }
        return result
    }

    private static func shellPathExpression(_ path: String) throws -> String {
        if path == "~" { return "$HOME" }
        if path.hasPrefix("~/") {
            return "$HOME/" + (try shellQuoted(String(path.dropFirst(2))))
        }
        return try shellQuoted(path)
    }

    static func updateAttributes(
        settings: SSHConnectionSettings,
        remotePath: String,
        mode: String?,
        ownerID: Int?,
        groupID: Int?
    ) throws {
        let commands = try attributeCommands(
            remotePath: remotePath,
            mode: mode,
            ownerID: ownerID,
            groupID: groupID
        )
        guard !commands.isEmpty else { return }
        _ = try runBatch(settings: settings, commands: commands)
    }

    static func parseListing(
        _ output: String,
        directory: String? = nil
    ) -> [SFTPRemoteEntry] {
        output.components(separatedBy: .newlines)
            .compactMap { parseListingLine($0, directory: directory) }
        .sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private struct ListingToken {
        let value: String
        let range: Range<String.Index>
    }

    /// OpenSSH does not guarantee one textual representation for `ls -l`.
    /// Depending on the client/server versions it may use a numeric or unknown
    /// link count, localized months, an ISO date and ACL suffixes. Parse the
    /// stable fields around the date instead of requiring one rigid regex.
    private static func parseListingLine(
        _ rawLine: String,
        directory: String?,
        stripLinkTarget: Bool = true
    ) -> SFTPRemoteEntry? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = listingTokens(in: line)
        guard let permissionIndex = tokens.firstIndex(where: {
            isPermissionToken($0.value)
        }) else {
            return nil
        }

        let permissions = tokens[permissionIndex].value
        let firstMetadataIndex = permissionIndex + 1
        guard firstMetadataIndex < tokens.count else { return nil }

        var dateMatch: (start: Int, length: Int)?
        for index in firstMetadataIndex..<tokens.count {
            guard index > firstMetadataIndex,
                  parseListingSize(tokens[index - 1].value) != nil,
                  let length = listingDateLength(tokens: tokens, at: index),
                  index + length < tokens.count
            else {
                continue
            }
            dateMatch = (index, length)
            break
        }
        guard let dateMatch,
              let size = parseListingSize(tokens[dateMatch.start - 1].value)
        else {
            return nil
        }

        var identityFields = tokens[firstMetadataIndex..<(dateMatch.start - 1)]
            .map(\.value)
        if identityFields.count >= 3,
           (identityFields[0] == "?" || Int(identityFields[0]) != nil) {
            identityFields.removeFirst()
        }
        let owner = identityFields.first ?? ""
        let group = identityFields.dropFirst().first ?? ""

        let nameIndex = dateMatch.start + dateMatch.length
        let nameStart = tokens[nameIndex].range.lowerBound
        var name = String(line[nameStart...])
        if stripLinkTarget, permissions.hasPrefix("l"),
           let arrow = name.range(of: " -> ") {
            name = String(name[..<arrow.lowerBound])
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = relativeListingName(name, directory: directory)
        guard !isCurrentOrParentDirectory(name), !name.isEmpty else { return nil }

        let modifiedText = tokens[
            dateMatch.start..<(dateMatch.start + dateMatch.length)
        ]
        .map(\.value)
        .joined(separator: " ")

        return SFTPRemoteEntry(
            name: name,
            isDirectory: permissions.hasPrefix("d"),
            isSymbolicLink: permissions.hasPrefix("l"),
            size: permissions.hasPrefix("d") ? nil : size,
            permissions: permissions,
            owner: owner,
            group: group,
            modifiedText: modifiedText,
            modificationDate: parseModificationDate(modifiedText)
        )
    }

    private static func listingTokens(in line: String) -> [ListingToken] {
        var result: [ListingToken] = []
        var index = line.startIndex
        while index < line.endIndex {
            while index < line.endIndex, line[index].isWhitespace {
                index = line.index(after: index)
            }
            guard index < line.endIndex else { break }
            let start = index
            while index < line.endIndex, !line[index].isWhitespace {
                index = line.index(after: index)
            }
            let range = start..<index
            result.append(ListingToken(value: String(line[range]), range: range))
        }
        return result
    }

    private static func isPermissionToken(_ value: String) -> Bool {
        let characters = Array(value)
        guard (10...13).contains(characters.count),
              "bcdlps-D?".contains(characters[0])
        else {
            return false
        }
        let permissionCharacters = Set("rwxstST-?")
        guard characters[1...9].allSatisfy({
            permissionCharacters.contains($0)
        }) else {
            return false
        }
        return characters.dropFirst(10).allSatisfy({ "+@.".contains($0) })
    }

    private static func isPotentialPermissionToken(_ value: String) -> Bool {
        let characters = Array(value)
        return characters.count >= 10 && "bcdlps-D?".contains(characters[0])
    }

    private static func parseListingSize(_ value: String) -> Int64? {
        Int64(value.replacingOccurrences(of: ",", with: ""))
    }

    private static func listingDateLength(
        tokens: [ListingToken],
        at index: Int
    ) -> Int? {
        guard index < tokens.count else { return nil }
        let first = tokens[index].value

        if isISODate(first) {
            if index + 1 < tokens.count, isClock(tokens[index + 1].value) {
                return 2
            }
            return 1
        }

        guard index + 2 < tokens.count else { return nil }
        let second = tokens[index + 1].value
        let third = tokens[index + 2].value
        let monthDay = isMonth(first) && isDay(second)
        let dayMonth = isDay(first) && isMonth(second)
        guard (monthDay || dayMonth), isClock(third) || isYear(third) else {
            return nil
        }
        return 3
    }

    private static func isMonth(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        return !value.isEmpty
            && value.count <= 16
            && scalars.contains(where: CharacterSet.letters.contains)
    }

    private static func isDay(_ value: String) -> Bool {
        guard let day = Int(value.trimmingCharacters(in: CharacterSet(charactersIn: ",")))
        else {
            return false
        }
        return (1...31).contains(day)
    }

    private static func isClock(_ value: String) -> Bool {
        let components = value.split(separator: ":")
        guard components.count == 2 || components.count == 3,
              let hour = Int(components[0]),
              let minute = Int(components[1]),
              (0...23).contains(hour),
              (0...59).contains(minute)
        else {
            return false
        }
        if components.count == 3 {
            guard let second = Int(components[2]), (0...60).contains(second) else {
                return false
            }
        }
        return true
    }

    private static func isYear(_ value: String) -> Bool {
        guard value.count == 4, let year = Int(value) else { return false }
        return (1_900...3_000).contains(year)
    }

    private static func isISODate(_ value: String) -> Bool {
        let normalized = value.replacingOccurrences(of: "/", with: "-")
        let components = normalized.split(separator: "-")
        guard components.count == 3,
              components[0].count == 4,
              let year = Int(components[0]),
              let month = Int(components[1]),
              let day = Int(components[2])
        else {
            return false
        }
        return (1_900...3_000).contains(year)
            && (1...12).contains(month)
            && (1...31).contains(day)
    }

    private static func isCurrentOrParentDirectory(_ name: String) -> Bool {
        name == "."
            || name == ".."
            || name.hasSuffix("/.")
            || name.hasSuffix("/..")
    }

    private static func relativeListingName(
        _ name: String,
        directory: String?
    ) -> String {
        guard var directory else { return name }
        directory = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        while directory.count > 1, directory.hasSuffix("/") {
            directory.removeLast()
        }

        let prefix: String
        switch directory {
        case "/":
            prefix = "/"
        case ".":
            prefix = "./"
        default:
            prefix = "\(directory)/"
        }
        guard name.hasPrefix(prefix) else { return name }
        return String(name.dropFirst(prefix.count))
    }

    private static func listingContainsUnparsedEntries(_ output: String) -> Bool {
        output.components(separatedBy: .newlines)
            .map { listingTokens(in: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .contains { tokens in
                guard tokens.contains(where: {
                    isPotentialPermissionToken($0.value)
                }), let name = tokens.last?.value
                else {
                    return false
                }
                return !isCurrentOrParentDirectory(name)
            }
    }

    private static func listingDiagnosticSample(_ output: String) -> String {
        let lines = output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty
                    && !line.hasPrefix("Connected to ")
                    && !line.hasPrefix("sftp>")
            }
        let sample = lines.prefix(3).joined(separator: " | ")
        return String(sample.prefix(700))
    }

    static func joinedRemotePath(_ directory: String, _ name: String) -> String {
        if directory == "/" { return "/\(name)" }
        if directory == "." { return name }
        if directory.hasSuffix("/") { return directory + name }
        return directory + "/" + name
    }

    // For reservations only. Preserve relative roots and "..": the server may traverse a symlink.
    static func remoteDirectoryKey(_ directory: String) -> String {
        let prefix = joinedRemotePath(directory, "")
        let path = prefix.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
        if prefix.hasPrefix("/") { return "/" + path }
        return path.isEmpty ? "." : path
    }

    static func parentRemotePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "/", trimmed != "~" else {
            return trimmed == "/" ? "/" : "."
        }
        let value = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        guard let slash = value.lastIndex(of: "/") else { return "." }
        let parent = String(value[..<slash])
        if parent.isEmpty { return "/" }
        return parent
    }

    static func breadcrumbs(for path: String) -> [SFTPPathCrumb] {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "." else {
            return [SFTPPathCrumb(title: "~", path: ".")]
        }
        if trimmed == "/" {
            return [SFTPPathCrumb(title: "/", path: "/")]
        }
        if trimmed == "~" {
            return [SFTPPathCrumb(title: "~", path: "~")]
        }

        let absolute = trimmed.hasPrefix("/")
        let tilde = trimmed == "~" || trimmed.hasPrefix("~/")
        let components = trimmed.split(separator: "/").map(String.init)
        var crumbs: [SFTPPathCrumb] = []
        var accumulated = absolute ? "/" : tilde ? "~" : ""

        if absolute {
            crumbs.append(SFTPPathCrumb(title: "/", path: "/"))
        } else {
            crumbs.append(
                SFTPPathCrumb(
                    title: "~",
                    path: tilde ? "~" : "."
                )
            )
        }

        for component in components where component != "~" && component != "." {
            if accumulated.isEmpty || accumulated == "." {
                accumulated = component
            } else if accumulated == "/" {
                accumulated += component
            } else {
                accumulated += "/\(component)"
            }
            crumbs.append(SFTPPathCrumb(title: component, path: accumulated))
        }
        return crumbs
    }

    static func connectionArguments(settings: SSHConnectionSettings, controlPath: String) -> [String] {
        // Every file operation is a non-interactive slave of the persistent
        // master created before the first operation. If that master disappears,
        // the child fails instead of asking for the password again.
        var arguments = SSHService.workspaceOpenSSHArguments() + [
            "-P", String(settings.port),
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=\(settings.hostKeyPolicy.openSSHValue)",
            "-o", "ControlPath=\(controlPath)",
            "-o", "ControlMaster=no",
            "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no",
            "-o", "ProxyCommand=/usr/bin/false"
        ]
        if !settings.username.isEmpty {
            arguments += ["-o", "User=\(settings.username)"]
        }
        // Authentication, routing and compression belong to the master. The
        // child must fail closed if multiplexing fails during a disconnect.
        // SSH BatchMode only suppresses prompts. SFTP needs its own batch mode
        // to fail the process when a command read from stdin fails.
        arguments += ["-b", "-", settings.host]
        return arguments
    }

    static func persistentMasterArguments(settings: SSHConnectionSettings, controlPath: String) -> [String] {
        var arguments = SSHService.workspaceOpenSSHArguments() + [
            "-p", String(settings.port),
            "-o", "BatchMode=no",
            "-o", "NumberOfPasswordPrompts=1",
            "-o", "StrictHostKeyChecking=\(settings.hostKeyPolicy.openSSHValue)",
            "-o", "ControlPath=\(controlPath)",
            "-o", "ControlMaster=yes",
            "-o", "ClearAllForwardings=yes",
            "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no",
            "-o", "ConnectTimeout=15"
        ]
        if !settings.username.isEmpty {
            arguments += ["-o", "User=\(settings.username)"]
        }
        arguments += SSHService.authenticationArguments(settings: settings)
        arguments += SSHService.proxyArguments(settings: settings)
        if let identity = settings.identity, settings.authenticationMode != .password, settings.authenticationMode != .agent {
            arguments += ["-i", identity.privateKeyPath]
            if settings.authenticationMode == .automatic {
                arguments += ["-o", "IdentitiesOnly=yes"]
            }
        }
        if settings.compression {
            arguments.append("-C")
        }
        if settings.keepAliveSeconds > 0 {
            arguments += [
                "-o", "ServerAliveInterval=\(settings.keepAliveSeconds)",
                "-o", "ServerAliveCountMax=3"
            ]
        }
        arguments += ["-N", settings.host]
        return arguments
    }

    static func downloadCommand(
        remotePath: String,
        localURL: URL,
        isDirectory: Bool
    ) throws -> String {
        let flags = isDirectory ? "-pR" : "-p"
        return "get \(flags) \(try quotedPath(remotePath)) \(try quotedPath(localURL.path))"
    }

    static func uploadCommand(
        localURL: URL,
        remotePath: String,
        isDirectory: Bool
    ) throws -> String {
        let flags = isDirectory ? "-pR" : "-p"
        return "put \(flags) \(try quotedPath(localURL.path)) \(try quotedPath(remotePath))"
    }

    static func uploadFileContentsCommand(
        localURL: URL,
        remotePath: String
    ) throws -> String {
        "put \(try quotedPath(localURL.path)) \(try quotedPath(remotePath))"
    }

    static func renameCommand(from sourcePath: String, to destinationPath: String) throws -> String {
        "rename \(try quotedPath(sourcePath)) \(try quotedPath(destinationPath))"
    }

    static func removeCommand(remotePath: String, isDirectory: Bool) throws -> String {
        "\(isDirectory ? "rmdir" : "rm") \(try quotedPath(remotePath))"
    }

    static func attributeCommands(
        remotePath: String,
        mode: String?,
        ownerID: Int?,
        groupID: Int?
    ) throws -> [String] {
        if let ownerID, ownerID < 0 { throw SFTPServiceError.invalidNumericID }
        if let groupID, groupID < 0 { throw SFTPServiceError.invalidNumericID }
        let path = try quotedPath(remotePath)
        var commands: [String] = []
        if let mode {
            commands.append("chmod \(try SFTPPermissionFormatter.normalizedMode(mode)) \(path)")
        }
        if let ownerID {
            commands.append("chown \(ownerID) \(path)")
        }
        if let groupID {
            commands.append("chgrp \(groupID) \(path)")
        }
        return commands
    }

    static func validatedName(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\0"),
              !name.contains(where: \.isNewline)
        else {
            throw SFTPServiceError.invalidName
        }
        return name
    }

    private static func runBatch(
        settings: SSHConnectionSettings,
        commands: [String],
        control: SFTPProcessControl? = nil
    ) throws -> String {
        try control?.checkCancellation()
        guard FileManager.default.isExecutableFile(atPath: executable),
              FileManager.default.isExecutableFile(atPath: sshExecutable)
        else {
            throw SFTPServiceError.executableUnavailable
        }

        let session = try masterManager.ensureMaster(
            settings: settings,
            executable: sshExecutable
        )

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = connectionArguments(settings: settings, controlPath: session.controlPath)
        // The persistent master has already authenticated above. Do not unlock
        // Keychain again for every short SFTP batch; the control socket carries
        // the authenticated SSH session.
        process.environment = try SSHKeyService.backgroundAuthenticationEnvironment()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output

        try control?.checkCancellation()
        do {
            try masterManager.owner.launch(process, for: session)
            control?.attach(process)
            try input.fileHandleForWriting.write(
                contentsOf: Data((commands.joined(separator: "\n") + "\n").utf8)
            )
            try input.fileHandleForWriting.close()
        } catch {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            control?.detach(process)
            try control?.checkCancellation()
            if error is CancellationError { throw error }
            throw SSHServiceError.launchFailed(error.localizedDescription)
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        control?.detach(process)
        let text = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            try control?.checkCancellation()
            throw SFTPServiceError.batchFailure(status: process.terminationStatus, output: text)
        }
        return text
    }

    static func quotedPath(_ path: String) throws -> String {
        guard !path.contains("\0"),
              !path.contains(where: \.isNewline)
        else {
            throw SFTPServiceError.unsupportedPath
        }
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func parseModificationDate(_ text: String) -> Date? {
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: Date())
        let candidates = [
            ("MMM d HH:mm yyyy", "\(text) \(year)"),
            ("MMM d yyyy", text),
            ("d MMM HH:mm yyyy", "\(text) \(year)"),
            ("d MMM yyyy", text),
            ("yyyy-MM-dd HH:mm", text),
            ("yyyy-MM-dd HH:mm:ss", text),
            ("yyyy/MM/dd HH:mm", text),
            ("yyyy/MM/dd HH:mm:ss", text),
            ("yyyy-MM-dd", text),
            ("yyyy/MM/dd", text)
        ]
        let locales = [
            Locale(identifier: "en_US_POSIX"),
            Locale.current
        ]
        for locale in locales {
            for (format, value) in candidates {
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.calendar = calendar
                formatter.isLenient = false
                formatter.dateFormat = format
                if let date = formatter.date(from: value) {
                    return date
                }
            }
        }
        return nil
    }
}
