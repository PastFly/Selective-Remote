import Foundation
import Testing
@testable import SelectiveRemote

@Test("A queued folder must not send an unrelated replacement under the same local name",
      arguments: ["directory", "file", "unchanged"])
func sftpQueuedFolderIdentity(_ replacement: String) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = root.appendingPathComponent("selected", isDirectory: false)
    let manager = FileManager.default
    try manager.createDirectory(at: local, withIntermediateDirectories: false)
    let target = SFTPUploadDestination(path: "out", isDirectory: true, localSource: local)
    if replacement != "unchanged" {
        try manager.moveItem(at: local, to: root.appendingPathComponent("original"))
        if replacement == "directory" {
            try manager.createDirectory(at: local, withIntermediateDirectories: false)
            try Data("unrelated".utf8).write(to: local.appendingPathComponent("other"))
        } else {
            try Data("unrelated".utf8).write(to: local)
        }
    }
    var actions: [String] = []
    var succeeded = false
    do {
        try target.send(local, retry: false, control: SFTPProcessControl()) { command, _ in
            actions.append(command)
        }
        succeeded = true
    } catch { }
    #expect(succeeded == (replacement == "unchanged"))
    #expect(actions.isEmpty == (replacement != "unchanged"))
}
