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

    static func snapshot(_ url: URL) throws -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw conflict() }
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
        // A bridge creates its private source later. User-selected files must still be the same file.
        sourceAtEnqueue = isDirectory ? nil : localSource.map { url in Result { try LocalFile.snapshot(url) } }
    }

    func send(_ source: URL, retry: Bool, control: SFTPProcessControl,
              run: (String, SFTPProcessControl?) throws -> Void) throws {
        try control.checkCancellation()
        let target = try SFTPService.quotedPath(path)
        if isDirectory {
            // Reserve a new directory exclusively. Never merge into an existing tree,
            // including one left by an interrupted recursive upload.
            let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw conflict() }
            try run("mkdir \(target)", control)
            try control.checkCancellation()
            active.withLock { $0 = path }
            defer { active.withLock { $0 = nil } }
            let contents = try SFTPService.quotedPath(source.path + "/.")
            try run("put -pR \(contents) \(target)", control)
            try control.beginCommit()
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
        try run(SFTPService.uploadCommand(localURL: source, remotePath: staged, isDirectory: false), control)
        try control.beginCommit {
            if !retry, let canReplace, try !canReplace(control) { throw conflict() }
            guard try LocalFile.snapshot(source) == before else { throw sourceChanged() }
        }
        // Only a fresh explicit Replace may overwrite. Plain SFTP rename can overwrite
        // on OpenSSH. Link is exclusive or fails closed if the server lacks hard links.
        if canReplace != nil && !retry {
            try run("rename \(payload) \(target)", nil)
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
