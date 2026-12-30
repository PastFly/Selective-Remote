import Darwin
import Foundation
import os

private func conflict() -> SFTPServiceError {
    .commandFailed(UpdateLocalization.text(
        ru: "Путь занят или изменился. Проверьте файл и выберите новое имя. Существующие папки не заменяются.",
        en: "The destination exists or changed. Check the file and choose another name. Existing folders cannot be replaced."
    ))
}

// Snapshot the name when the user selects it, not when an older transfer finally stops.
private struct LocalFile: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanos: Int

    static func snapshot(_ url: URL, directory: Bool = false) throws -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { throw conflict() }
        return Self(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                    seconds: info.st_ctimespec.tv_sec, nanos: info.st_ctimespec.tv_nsec)
    }
}

struct SFTPDownloadDestination: Sendable {
    private let url: URL
    private let isDirectory: Bool
    private let original: Result<LocalFile?, Error>
    private let active = OSAllocatedUnfairLock<URL?>(initialState: nil)
    var progressURL: URL? { active.withLock { $0 } }

    init(url: URL, isDirectory: Bool, replace: Bool) {
        self.url = url
        self.isDirectory = isDirectory
        original = Result {
            let before = try LocalFile.snapshot(url)
            guard before == nil || (replace && !isDirectory) else { throw conflict() }
            return before
        }
    }

    func receive(control: SFTPProcessControl, write: (URL) throws -> Void) throws {
        try control.checkCancellation()
        let expected = try original.get()
        guard try LocalFile.snapshot(url) == expected else { throw conflict() }
        let root = url.deletingLastPathComponent()
            .appendingPathComponent(".sr-transfer-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(root.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer {
            active.withLock { $0 = nil }
            try? FileManager.default.removeItem(at: root)
        }
        let staged = root.appendingPathComponent("payload", isDirectory: isDirectory)
        active.withLock { $0 = staged }
        try write(staged)
        let values = try staged.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true,
              (isDirectory ? values.isDirectory : values.isRegularFile) == true else { throw conflict() }
        try control.beginCommit()
        guard try LocalFile.snapshot(url) == expected else { throw conflict() }
        // Never delete the previous item. New names must remain exclusive through the rename.
        let flags = expected == nil ? UInt32(RENAME_EXCL) : 0
        guard renamex_np(staged.path, url.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

struct SFTPUploadDestination: Sendable {
    let path: String
    let isDirectory: Bool
    private let sourceAtEnqueue: Result<LocalFile?, Error>?
    private let canReplace: (@Sendable (SFTPProcessControl) throws -> Bool)?
    private let active = OSAllocatedUnfairLock<String?>(initialState: nil)
    var progressPath: String? { active.withLock { $0 } }

    init(path: String, isDirectory: Bool, localSource: URL? = nil,
         canReplace: (@Sendable (SFTPProcessControl) throws -> Bool)? = nil) {
        self.path = path
        self.isDirectory = isDirectory
        self.canReplace = canReplace
        // A bridge creates its private source later. Bind user-selected files and folders at enqueue.
        sourceAtEnqueue = localSource.map { url in Result { try LocalFile.snapshot(url, directory: isDirectory) } }
    }

    func send(_ source: URL, retry: Bool, control: SFTPProcessControl,
              editorCheck: ((_ staged: String, _ control: SFTPProcessControl) throws -> Void)? = nil,
              run: (String, SFTPProcessControl?) throws -> Void) throws {
        try control.checkCancellation()
        if editorCheck != nil && (retry || isDirectory) { throw conflict() }
        let target = try SFTPService.quotedPath(path)
        if isDirectory {
            guard let root = try? LocalFile.snapshot(source, directory: true),
                  sourceAtEnqueue == nil || (try? sourceAtEnqueue?.get()) == root else {
                throw SFTPServiceError.commandFailed(UpdateLocalization.text(
                    ru: "Исходная папка изменилась. Выберите её заново.",
                    en: "The source folder changed. Select it again."
                ))
            }
            // mkdir reserves only the directory itself. A recursive put can truncate a
            // child created by another client after mkdir, including during a retry.
            var ancestors: [(path: String, device: dev_t, inode: ino_t)] = []
            func verifyAncestors() throws {
                // lstat on the leaf alone follows links in intermediate components.
                for folder in ancestors {
                    var info = stat()
                    guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                          info.st_dev == folder.device, info.st_ino == folder.inode else { throw sourceChanged() }
                }
            }
            func publish(_ local: URL, to remote: String, last: Bool) throws {
                try control.waitUntilRunning()
                try verifyAncestors()
                var info = stat()
                guard lstat(local.path, &info) == 0 else { throw sourceChanged() }
                // The worker can pause after validation but before publishing the root.
                if ancestors.isEmpty {
                    guard info.st_mode & S_IFMT == S_IFDIR, info.st_dev == root.device,
                          info.st_ino == root.inode else { throw sourceChanged() }
                }
                guard info.st_mode & 0o7000 == 0 else {
                    throw SFTPServiceError.commandFailed(UpdateLocalization.text(
                        ru: "Передача остановлена. Нельзя безопасно перенести специальные права доступа.",
                        en: "Transfer stopped because special permissions cannot be safely preserved."
                    ))
                }
                if info.st_mode & S_IFMT == S_IFDIR {
                    ancestors.append((local.path, info.st_dev, info.st_ino))
                    defer { ancestors.removeLast() }
                    let entries = try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
                    let quoted = try SFTPService.quotedPath(remote)
                    let mode = String(format: "%04o", Int(info.st_mode & 0o777))
                    let finalDirectory = last && entries.isEmpty
                    if finalDirectory { try control.beginCommit() }
                    try run("mkdir \(quoted)", finalDirectory ? nil : control)
                    // A server's default umask may make a private source tree readable by others.
                    // Restrict access before creating children. Restore the mode only on success.
                    try run("chmod 0700 \(quoted)", nil)
                    for (index, child) in entries.enumerated() {
                        let name = child.lastPathComponent
                        guard try SFTPService.validatedName(name) == name else { throw SFTPServiceError.invalidName }
                        try publish(child, to: SFTPService.joinedRemotePath(remote, name),
                                    last: last && index == entries.count - 1)
                    }
                    try verifyAncestors()
                    if mode != "0700" {
                        if !last { try control.waitUntilRunning() }
                        try run("chmod \(mode) \(quoted)", last ? nil : control)
                    }
                    return
                }
                guard local != source, info.st_mode & S_IFMT == S_IFREG else { throw conflict() }
                let file = SFTPUploadDestination(path: remote, isDirectory: false, localSource: local)
                func verifySource() throws {
                    try verifyAncestors()
                    guard let original = file.sourceAtEnqueue, try original.get() == LocalFile.snapshot(local)
                    else { throw sourceChanged() }
                }
                // Only the last publication seals cancellation of the whole tree.
                // Earlier children still use the parent's process for pause/cancel.
                let boundary = last ? control : SFTPProcessControl()
                try file.send(local, retry: retry, control: boundary) { line, current in
                    if current != nil {
                        try control.waitUntilRunning()
                        if line.hasPrefix("put ") { try verifySource() }
                        try run(line, control)
                    } else {
                        if line.hasPrefix("ln ") {
                            if !last { try control.waitUntilRunning() }
                            try verifySource()
                        }
                        try run(line, nil) // link or cleanup of this child's staging area
                    }
                }
            }
            active.withLock { $0 = path }
            defer { active.withLock { $0 = nil } }
            do {
                try publish(source, to: path, last: true)
            } catch {
                try control.checkCancellation()
                throw SFTPFolderFailure.upload(error, retry: retry)
            }
            return
        }

        guard let before = try LocalFile.snapshot(source) else { throw CocoaError(.fileNoSuchFile) }
        if let sourceAtEnqueue, try sourceAtEnqueue.get() != before { throw sourceChanged() }
        let folder = SFTPService.joinedRemotePath(
            SFTPService.parentRemotePath(path), ".sr-transfer-\(UUID().uuidString)"
        )
        let staged = folder + "/payload"
        let directory = try SFTPService.quotedPath(folder)
        let payload = try SFTPService.quotedPath(staged)
        try run("mkdir \(directory)", control)
        var canHavePayload = false
        defer {
            active.withLock { $0 = nil }
            // Never use the final path or a recursive delete for cleanup.
            if canHavePayload { try? run("rm \(payload)", nil) }
            try? run("rmdir \(directory)", nil)
        }
        try control.checkCancellation()
        try run("chmod 0700 \(directory)", control)
        active.withLock { $0 = staged }
        canHavePayload = true
        let command = try editorCheck == nil
            ? SFTPService.uploadCommand(localURL: source, remotePath: staged, isDirectory: false)
            : SFTPService.uploadFileContentsCommand(localURL: source, remotePath: staged)
        try run(command, control)
        try control.beginCommit {
            try editorCheck?(staged, control)
            if !retry, let canReplace, try !canReplace(control) { throw conflict() }
            guard try LocalFile.snapshot(source) == before else { throw sourceChanged() }
        }
        // Only a fresh explicit Replace may overwrite. Plain SFTP rename can overwrite
        // on OpenSSH. Link is exclusive or fails closed if the server lacks hard links.
        if (canReplace != nil || editorCheck != nil) && !retry {
            do {
                try run("rename \(payload) \(target)", nil)
            } catch SFTPServiceError.commandFailed {
                throw SFTPServiceError.commandFailed(UpdateLocalization.text(
                    ru: "Сервер не подтвердил замену файла. Проверьте результат, права на папку и поддержку переименования перед повтором.",
                    en: "The server did not confirm replacement. Check the file, directory permissions and rename support before retrying."
                ))
            }
            canHavePayload = false
        } else {
            do {
                try run("ln \(payload) \(target)", nil)
            } catch {
                throw SFTPServiceError.commandFailed(UpdateLocalization.text(
                    ru: "Не удалось подтвердить сохранение без замены. Проверьте, не занято ли имя и поддерживает ли сервер жёсткие ссылки.",
                    en: "Could not confirm a save without overwriting. Check for a name conflict and server hard link support."
                ))
            }
        }
    }

    private func sourceChanged() -> SFTPServiceError {
        .commandFailed(UpdateLocalization.text(
            ru: "Исходный файл изменился. Выберите его заново.",
            en: "The source file changed. Select it again."
        ))
    }
}

enum SFTPFolderFailure {
    // Batch output can include internal staging names and echoed commands.
    private static func isInternal(_ text: String) -> Bool {
        text.contains("sftp>") || text.contains(".sr-transfer-") || text.contains("SelectiveRemote-SFTP-")
    }

    static func visible(_ detail: String) -> String {
        guard isInternal(detail) else { return detail }
        return UpdateLocalization.text(
            ru: "Операция SFTP не выполнена. Проверьте путь и права доступа.",
            en: "SFTP operation failed. Check the path and permissions."
        )
    }

    static func creation(_ detail: String) -> SFTPServiceError {
        guard isInternal(detail) else { return .commandFailed(detail) }
        return .commandFailed(UpdateLocalization.text(
            ru: "Не удалось создать папку. Проверьте имя и права доступа.",
            en: "Could not create the folder. Check the name and permissions."
        ))
    }

    static func upload(_ error: Error, retry: Bool) -> SFTPServiceError {
        let warning = retry ? UpdateLocalization.text(
            ru: "Часть файлов могла сохраниться. Существующие папки не заменяются. Проверьте папку на сервере.",
            en: "Some files may have been saved. Existing folders are not replaced. Check the remote folder."
        ) : UpdateLocalization.text(
            ru: "Часть файлов могла сохраниться. Проверьте папку на сервере перед повтором.",
            en: "Some files may have been saved. Check the remote folder before retrying."
        )
        let detail: String
        if let service = error as? SFTPServiceError, case .commandFailed(let message) = service {
            detail = message
        } else {
            detail = error.localizedDescription
        }
        return .commandFailed(detail.isEmpty || isInternal(detail) ? warning : warning + " " + detail)
    }
}
