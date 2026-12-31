import CryptoKit
import Foundation
import Testing
import os
@testable import SelectiveRemote

private let sentinel = Data("original file".utf8)
private let replacement = Data("replacement payload".utf8)

private func verifyFile(_ url: URL, matches expected: Data) throws {
    let actual = try Data(contentsOf: url)
    #expect(actual == expected)
    #expect(SHA256.hash(data: actual) == SHA256.hash(data: expected))
}

func disposableDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

// Both ends are system OpenSSH processes joined by pipes. No account, network or listener.
enum ServerPolicy: String {
    case writable = ""
    case denyRead = " -P read"
    case denyWrite = " -P write"
    case noRename = " -P posix-rename"
    case noHardlink = " -P hardlink"
    case readOnly = " -R"
}

func batch(_ line: String, in root: URL, policy: ServerPolicy = .writable) throws {
    _ = try sftpFixtureOutput(line, in: root, policy: policy)
}

func sftpFixtureOutput(_ line: String, in root: URL, policy: ServerPolicy = .writable) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
    process.currentDirectoryURL = root
    process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    process.arguments = ["-D", "/usr/libexec/sftp-server" + policy.rawValue, "-F", "/dev/null", "-b", "-"]
    let input = Pipe()
    process.standardInput = input
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    try input.fileHandleForWriting.close()
    try process.run()
    let reply = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus != 0 { throw CocoaError(.fileWriteUnknown) }
    return String(decoding: reply, as: UTF8.self)
}

@Test("OpenSSH denies READ, staged PUT or final RENAME without losing the previous bytes",
      arguments: ["read", "put", "rename"])
func sftpIntegrityOpenSSHDenial(step: String) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("target")
    let source = root.appendingPathComponent("source")
    try sentinel.write(to: file)
    try replacement.write(to: source)
    let restriction: ServerPolicy = step == "read" ? .denyRead : .readOnly
    try batch("ls -la .", in: root, policy: restriction)
    var denied = false
    func attempt(_ command: String) throws {
        let restrict = command.hasPrefix((step == "read" ? "get" : step) + " ")
        do {
            try batch(command, in: root, policy: restrict ? restriction : .writable)
        } catch {
            // Cleanup may also report a missing payload after a denied PUT.
            if restrict { denied = true }
            throw error
        }
    }
    #expect(throws: CocoaError.self) {
        if step == "read" {
            let download = SFTPDownloadDestination(url: file, isDirectory: false, replace: true)
            try download.receive(control: SFTPProcessControl()) { output in
                try attempt(SFTPService.downloadCommand(remotePath: "source", localURL: output, isDirectory: false))
            }
        } else {
            let upload = SFTPUploadDestination(path: "target", isDirectory: false, localSource: source) { _ in true }
            try upload.send(source, retry: false, control: SFTPProcessControl()) { cmd, _ in try attempt(cmd) }
        }
    }
    #expect(denied)
    try verifyFile(file, matches: sentinel)
    try verifyFile(source, matches: replacement)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["source", "target"])
}

@Test("Replace keeps the original download through denied reads and cancellation")
func sftpIntegrityDownload() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("existing")
    try sentinel.write(to: file)
    let target = SFTPDownloadDestination(url: file, isDirectory: false, replace: true)
    for cancel in [false, true] {
        let control = SFTPProcessControl()
        #expect(throws: (any Error).self) {
            try target.receive(control: control) { output in
                if !cancel { throw CocoaError(.fileReadNoPermission) }
                try replacement.write(to: output)
                control.cancel()
            }
        }
        try verifyFile(file, matches: sentinel)
    }
    try target.receive(control: SFTPProcessControl()) { output in
        #expect(output != file)
        try replacement.write(to: output)
    }
    try verifyFile(file, matches: replacement)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["existing"])
}

@Test("Independent edits and newly occupied local names survive Retry", arguments: [true, false])
func sftpIntegrityLocalChanges(existing: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("out")
    if existing { try sentinel.write(to: file) }
    let target = SFTPDownloadDestination(url: file, isDirectory: false, replace: existing)
    #expect(throws: (any Error).self) {
        try target.receive(control: SFTPProcessControl()) { output in
            try Data("part".utf8).write(to: output)
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    let independent = Data(repeating: 42, count: sentinel.count)
    try independent.write(to: file, options: .atomic)
    #expect(throws: (any Error).self) {
        try target.receive(control: SFTPProcessControl()) { output in
            try replacement.write(to: output)
        }
    }
    #expect(try Data(contentsOf: file) == independent)
}

@Test("A missing remote file fails closed and OpenSSH get replaces only complete files")
func sftpIntegrityOpenSSHDownload() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = root.appendingPathComponent("existing")
    let remote = root.appendingPathComponent("source")
    try sentinel.write(to: local)
    func download() throws {
        let target = SFTPDownloadDestination(url: local, isDirectory: false, replace: true)
        try target.receive(control: SFTPProcessControl()) { output in
            try batch(SFTPService.downloadCommand(remotePath: "source", localURL: output, isDirectory: false), in: root)
        }
    }
    #expect(throws: (any Error).self) { try download() }
    try verifyFile(local, matches: sentinel)
    for content in [replacement, Data()] {
        try content.write(to: remote)
        try download()
        try verifyFile(local, matches: content)
    }
}

@Test("Remote Replace publishes only after a completed upload",
      arguments: ["deny", "denyRename", "cancel", "cancelAfterMkdir", "cancelListing", "sourceEdit", "staleListing", "success", "empty"])
func sftpIntegrityUpload(outcome: String) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("existing file")
    let local = root.appendingPathComponent("source")
    let content = outcome == "empty" ? Data() : replacement
    try sentinel.write(to: file)
    try content.write(to: local)
    let target = SFTPUploadDestination(path: file.lastPathComponent, isDirectory: false, localSource: local) { control in
        if outcome == "cancelListing" { control.cancel() }
        return outcome != "staleListing"
    }
    let control = SFTPProcessControl()
    var succeeded = false
    do {
        try target.send(local, retry: false, control: control) { command, _ in
            if command.hasPrefix("rename "), outcome == "denyRename" { throw CocoaError(.fileWriteNoPermission) }
            try batch(command, in: root)
            if outcome == "cancelAfterMkdir" {
                if command.hasPrefix("mkdir ") { control.cancel() }
                #expect(command.hasPrefix("mkdir ") || command.hasPrefix("rmdir "))
            }
            if command.hasPrefix("put ") {
                #expect(try Data(contentsOf: file) == sentinel)
                if outcome == "sourceEdit" { try sentinel.write(to: local) }
                if outcome == "deny" { throw CocoaError(.fileWriteNoPermission) }
                if outcome == "cancel" { control.cancel() }
            }
        }
        succeeded = true
    } catch { }
    let shouldPublish = outcome == "success" || outcome == "empty"
    #expect(succeeded == shouldPublish)
    try verifyFile(file, matches: shouldPublish ? content : sentinel)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
}

@Test("Pause and Resume invalidate the outstanding Replace decision")
func sftpIntegrityPauseDuringCheck() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("target")
    let local = root.appendingPathComponent("source")
    try sentinel.write(to: file)
    try replacement.write(to: local)
    let control = SFTPProcessControl()
    let stale = OSAllocatedUnfairLock(initialState: false)
    let target = SFTPUploadDestination(path: "target", isDirectory: false) { checking in
        #expect(checking === control)
        let alreadyPaused = stale.withLock { wasPaused in
            defer { wasPaused = true }
            return wasPaused
        }
        if alreadyPaused { return false }
        #expect(control.pause())
        control.resume()
        return true
    }
    #expect(throws: SFTPServiceError.self) {
        try target.send(local, retry: false, control: control) { cmd, _ in try batch(cmd, in: root) }
    }
    try verifyFile(file, matches: sentinel)
}

@Test("A queued user file replaced independently must be selected again", arguments: [false, true])
func sftpIntegritySourceBinding(retry: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = root.appendingPathComponent("source")
    try sentinel.write(to: local)
    let upload = SFTPUploadDestination(path: "new", isDirectory: false, localSource: local)
    try replacement.write(to: local, options: .atomic)
    #expect(throws: SFTPServiceError.self) {
        try upload.send(local, retry: retry, control: SFTPProcessControl()) { _, _ in
            Issue.record("A changed file must be refused before starting a batch")
        }
    }
}

@Test("A directory conflict never merges or removes existing files")
func sftpIntegrityDirectories() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let existing = root.appendingPathComponent("existing", isDirectory: true)
    let source = root.appendingPathComponent("source", isDirectory: true)
    for folder in [existing, source] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    let oldFile = existing.appendingPathComponent("keep")
    try sentinel.write(to: oldFile)
    try replacement.write(to: source.appendingPathComponent("keep"))
    let upload = SFTPUploadDestination(path: "existing", isDirectory: true, canReplace: { _ in true })
    #expect(throws: (any Error).self) {
        try upload.send(source, retry: false, control: SFTPProcessControl()) { command, _ in try batch(command, in: root) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: existing.path) == ["keep"])
    let download = SFTPDownloadDestination(url: existing, isDirectory: true, replace: true)
    #expect(throws: (any Error).self) {
        try download.receive(control: SFTPProcessControl()) { _ in
            throw CocoaError(.fileReadNoPermission)
        }
    }
    try verifyFile(oldFile, matches: sentinel)
}

@Test("Download retry starts from new bytes and will not reuse the old partial", arguments: [true, false])
func sftpIntegrityDownloadRetry(change: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("file")
    let target = SFTPDownloadDestination(url: file, isDirectory: false, replace: false)
    var first: URL?
    #expect(throws: (any Error).self) {
        try target.receive(control: SFTPProcessControl()) { output in
            first = output
            try sentinel.prefix(4).write(to: output)
            if change { try Data("foreign".utf8).write(to: output) }
            throw CancellationError()
        }
    }
    let old = try #require(first)
    #expect(!FileManager.default.fileExists(atPath: old.path))
    let next = change ? replacement : Data()
    try target.receive(control: SFTPProcessControl()) { output in
        #expect(output != old)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        try next.write(to: output)
    }
    try verifyFile(file, matches: next)
}

@Test("Local destination changes during transfer are not overwritten", arguments: [true, false])
func sftpIntegrityLateLocalName(replace: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("file")
    if replace { try sentinel.write(to: file) }
    let target = SFTPDownloadDestination(url: file, isDirectory: false, replace: replace)
    let other = Data("separate edit".utf8)
    #expect(throws: (any Error).self) {
        try target.receive(control: SFTPProcessControl()) { output in
            try replacement.write(to: output)
            try other.write(to: file)
        }
    }
    #expect(try Data(contentsOf: file) == other)
}

@Test("Retry never overwrites a remote file, even after a source change", arguments: [true, false])
func sftpIntegrityRemoteRetry(occupied: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("target")
    let local = root.appendingPathComponent("source")
    let target = SFTPUploadDestination(path: "target", isDirectory: false, canReplace: { _ in true })
    try sentinel.write(to: local)
    let control = SFTPProcessControl()
    var oldPath: String?
    #expect(throws: (any Error).self) {
        try target.send(local, retry: false, control: control) { command, _ in
            try batch(command, in: root)
            if command.hasPrefix("put ") {
                oldPath = target.progressPath
                control.cancel()
            }
        }
    }
    let staged = try #require(oldPath)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(staged).path))
    if occupied { try sentinel.write(to: file) }
    try replacement.write(to: local)
    var succeeded = false
    do {
        try target.send(local, retry: true, control: SFTPProcessControl()) { command, _ in
            if command.hasPrefix("put ") { #expect(target.progressPath != oldPath) }
            #expect(!command.hasPrefix("rename ") && !command.hasPrefix("reput "))
            try batch(command, in: root)
        }
        succeeded = true
    } catch { }
    #expect(succeeded == !occupied)
    try verifyFile(file, matches: occupied ? sentinel : replacement)
}

@Test("A remote partial left by failed cleanup is never resumed or removed by Retry", arguments: [true, false])
func sftpIntegrityAbandonedPartial(edited: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = root.appendingPathComponent("source")
    try replacement.write(to: local)
    let target = SFTPUploadDestination(path: "fresh", isDirectory: false, localSource: local)
    let partial = Data(replacement.prefix(3))
    var old: URL?
    #expect(throws: (any Error).self) {
        try target.send(local, retry: false, control: SFTPProcessControl()) { cmd, _ in
            if cmd.hasPrefix("put ") {
                let path = try #require(target.progressPath)
                let file = root.appendingPathComponent(path)
                try partial.write(to: file)
                old = file
                throw CocoaError(.fileWriteUnknown)
            }
            if cmd.hasPrefix("rm") { throw CocoaError(.fileWriteNoPermission) }
            try batch(cmd, in: root)
        }
    }
    let abandoned = try #require(old)
    if edited { try sentinel.write(to: abandoned) }
    try target.send(local, retry: true, control: SFTPProcessControl()) { cmd, _ in try batch(cmd, in: root) }
    try verifyFile(root.appendingPathComponent("fresh"), matches: replacement)
    try verifyFile(abandoned, matches: edited ? sentinel : partial)
}

@Test("No-clobber refuses unsupported links and never falls back to replacement")
func sftpIntegrityUnsupportedPublication() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("target")
    let local = root.appendingPathComponent("source")
    try replacement.write(to: local)
    let target = SFTPUploadDestination(path: "target", isDirectory: false)
    #expect(throws: (any Error).self) {
        try target.send(local, retry: false, control: SFTPProcessControl()) { command, _ in
            if command.hasPrefix("ln ") {
                try sentinel.write(to: file)
                throw CocoaError(.fileWriteUnsupportedScheme)
            }
            try batch(command, in: root)
        }
    }
    #expect(try Data(contentsOf: file) == sentinel)
}

@Test("Directory get publishes only a complete tree and never replaces an existing folder")
func sftpIntegrityDirectoryDownload() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    try replacement.write(to: source.appendingPathComponent("inside"))
    let destination = root.appendingPathComponent("out", isDirectory: true)
    let target = SFTPDownloadDestination(url: destination, isDirectory: true, replace: true)
    func download(cancel: Bool) throws {
        let control = SFTPProcessControl()
        try target.receive(control: control) { output in
            try batch(SFTPService.downloadCommand(remotePath: "source", localURL: output, isDirectory: true), in: root)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            if cancel { control.cancel() }
        }
    }
    #expect(throws: CancellationError.self) { try download(cancel: true) }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    try download(cancel: false)
    try verifyFile(destination.appendingPathComponent("inside"), matches: replacement)
    #expect(throws: SFTPServiceError.self) { try download(cancel: false) }
    try verifyFile(destination.appendingPathComponent("inside"), matches: replacement)
}

@Test("Retry never merges into a partially uploaded tree", arguments: [true, false])
func sftpIntegrityInterruptedTree(cancel: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    try replacement.write(to: source.appendingPathComponent("inside"))
    let file = root.appendingPathComponent("out/inside")
    let target = SFTPUploadDestination(path: "out", isDirectory: true)
    let control = SFTPProcessControl()
    #expect(throws: (any Error).self) {
        try target.send(source, retry: false, control: control) { cmd, _ in
            if cmd.hasPrefix("put ") {
                try sentinel.write(to: file)
                if cancel { control.cancel(); return }
                throw CocoaError(.fileWriteNoPermission)
            }
            try batch(cmd, in: root)
        }
    }
    try verifyFile(file, matches: sentinel)
    #expect(throws: (any Error).self) {
        try target.send(source, retry: true, control: SFTPProcessControl()) { cmd, _ in
            #expect(!cmd.hasPrefix("put "))
            try batch(cmd, in: root)
        }
    }
    try verifyFile(file, matches: sentinel)
}

@Test("Directory upload only writes to an exclusively created tree")
func sftpIntegrityDirectoryRetry() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let src = root.appendingPathComponent("source", isDirectory: true)
    try FileManager.default.createDirectory(at: src, withIntermediateDirectories: false)
    try sentinel.write(to: src.appendingPathComponent("keep"))
    let target = SFTPUploadDestination(path: "fresh", isDirectory: true, canReplace: { _ in true })
    try target.send(src, retry: false, control: SFTPProcessControl()) { cmd, _ in try batch(cmd, in: root) }
    let file = root.appendingPathComponent("fresh/keep")
    #expect(try Data(contentsOf: file) == sentinel)
    try replacement.write(to: src.appendingPathComponent("keep"))
    #expect(throws: (any Error).self) {
        try target.send(src, retry: true, control: SFTPProcessControl()) { cmd, _ in try batch(cmd, in: root) }
    }
    #expect(try Data(contentsOf: file) == sentinel)
}

@Test("A late cancellation cannot claim that publication was prevented")
func sftpIntegrityCommitBoundary() throws {
    let before = SFTPProcessControl()
    #expect(before.cancel())
    #expect(throws: CancellationError.self) { try before.beginCommit() }
    let after = SFTPProcessControl()
    try after.beginCommit()
    #expect(!after.cancel())
    #expect(!after.pause())
}
