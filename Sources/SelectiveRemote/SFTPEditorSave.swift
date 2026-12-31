import Foundation

extension SFTPRemoteTextDocument {
    typealias Batch = @Sendable (String, SFTPProcessControl?) throws -> String

    func publish(_ draft: String, control: SFTPProcessControl, run: @escaping Batch) throws {
        try control.checkCancellation()
        guard draft.utf8.count <= 5 * 1_024 * 1_024 else { throw SFTPLocalFileError.textFileTooLarge }
        guard try SFTPService.validatedName(name) == name,
              (remotePath as NSString).lastPathComponent.utf8.elementsEqual(name.utf8),
              !original.isDirectory, !original.isSymbolicLink,
              let mode = SFTPPermissionFormatter.octal(fromSymbolic: original.permissions),
              let bits = Int(mode, radix: 8), bits & 0o7000 == 0, bits & 0o600 == 0o600,
              SFTPPermissionFormatter.symbolic(mode: bits, isDirectory: false, isSymbolicLink: false) == original.permissions,
              !["", "?"].contains(original.owner), !["", "?"].contains(original.group)
        else { throw Self.unsafeAttributes }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SelectiveRemote-SFTP-Save-\(UUID().uuidString)", isDirectory: true)
        let source = directory.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(draft.utf8).write(to: source, options: .atomic)
        let destination = SFTPUploadDestination(path: remotePath, isDirectory: false, localSource: source)
        try destination.send(source, retry: false, control: control, editorCheck: { staged, current in
            // Only adjust the private payload. Never chmod/chown the original or follow a listed link.
            _ = try run("chmod \(mode) \(SFTPService.quotedPath(staged))", current)
            let copy = try Self.listedFile(staged, control: current, run: run)
            guard copy.permissions == original.permissions, copy.owner == original.owner,
                  copy.group == original.group, copy.size == Int64(draft.utf8.count)
            else { throw Self.unsafeAttributes }
            guard try Self.listedFile(remotePath, control: current, run: run) == original else { throw Self.changed }
            // A listing can have minute resolution. Check the exact original UTF-8 bytes as well.
            let snapshot = directory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: snapshot) }
            _ = try run(SFTPService.downloadCommand(remotePath: remotePath, localURL: snapshot, isDirectory: false), current)
            guard try Data(contentsOf: snapshot, options: .mappedIfSafe).elementsEqual(text.utf8),
                  try Self.listedFile(remotePath, control: current, run: run) == original
            else { throw Self.changed }
        }) { command, current in
            _ = try run(command, current)
        }
    }

    private static func listedFile(_ path: String, control: SFTPProcessControl, run: Batch) throws -> SFTPRemoteEntry {
        let parent = SFTPService.parentRemotePath(path)
        let leaf = (path as NSString).lastPathComponent
        let output = try run("ls -la \(SFTPService.quotedPath(parent))", control)
        let matches = SFTPService.parseListing(output, directory: parent).filter { $0.name.utf8.elementsEqual(leaf.utf8) }
        guard matches.count == 1, let file = matches.first, !file.isSymbolicLink,
              file.permissions.hasPrefix("-") else { throw changed }
        return file
    }

    private static var changed: SFTPServiceError {
        .commandFailed(UpdateLocalization.text(
            ru: "Файл изменился на сервере. Скопируйте черновик и откройте файл заново, чтобы сравнить изменения.",
            en: "The remote file changed. Copy your draft and reopen the file to compare changes."
        ))
    }

    private static var unsafeAttributes: SFTPServiceError {
        .commandFailed(UpdateLocalization.text(
            ru: "Не удалось подтвердить права, владельца или группу файла. Скопируйте черновик и проверьте файл на сервере.",
            en: "Could not verify file permissions, owner or group. Copy your draft and check the file on the server."
        ))
    }
}
