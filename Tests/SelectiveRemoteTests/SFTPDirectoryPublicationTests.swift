import CryptoKit
import Foundation
import Testing
@testable import SelectiveRemote

// Each batch runs the system sftp-server over local pipes in this test's disposable root.
@Test("New directory uploads restrict access before children and retain the source modes", arguments: [true, false])
func sftpDirectorySafeModes(deny: Bool) throws {
    let manager = FileManager.default
    let root = try disposableDirectory()
    defer { try? manager.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    let nested = source.appendingPathComponent("nested")
    try manager.createDirectory(at: nested, withIntermediateDirectories: true)
    try manager.setAttributes([.posixPermissions: 0o750], ofItemAtPath: source.path)
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nested.path)
    try Data("test".utf8).write(to: nested.appendingPathComponent("note"))
    func mode(_ path: String) throws -> Int? {
        (try manager.attributesOfItem(atPath: root.appendingPathComponent(path).path)[.posixPermissions] as? NSNumber)?.intValue
    }
    var put = false
    var complete = false
    do {
        try SFTPUploadDestination(path: "out", isDirectory: true).send(
            source, retry: false, control: SFTPProcessControl()
        ) { command, _ in
            if command.hasPrefix("put ") {
                put = true
                #expect(try mode("out") == 0o700)
                #expect(try mode("out/nested") == 0o700)
            }
            let reject = deny && command == "chmod 0700 \"out/nested\""
            try batch(command, in: root, policy: reject ? .readOnly : .writable)
        }
        complete = true
    } catch { if !deny { throw error } }
    #expect(put == !deny)
    #expect(complete == !deny)
    if !deny {
        #expect(try mode("out") == 0o750)
        #expect(try mode("out/nested") == 0o700)
    }
}

@Test("Special directory permissions must not silently become ordinary shared access")
func sftpDirectorySafeSpecialMode() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o1777], ofItemAtPath: source.path)
    #expect(throws: SFTPServiceError.self) {
        try SFTPUploadDestination(path: "out", isDirectory: true).send(
            source, retry: false, control: SFTPProcessControl()
        ) { _, _ in Issue.record("Do not publish a folder without its sticky bit") }
    }
}

@Test("A new remote directory is not a reservation of its children",
      arguments: ["file", "folder", "link", "nested", "linkedFolder", "noHardlink", "cancel", "localLink"])
func sftpDirectorySafeConflict(kind: String) throws {
    let manager = FileManager.default
    let root = try disposableDirectory()
    defer { try? manager.removeItem(at: root) }
    let source = root.appendingPathComponent("src", isDirectory: true)
    let input = source.appendingPathComponent("item")
    let target = root.appendingPathComponent("out/item")
    let other = root.appendingPathComponent("other")
    let old = Data("independent".utf8)
    let fresh = Data("upload".utf8)
    try manager.createDirectory(at: source, withIntermediateDirectories: false)
    try old.write(to: other)
    switch kind {
    case "localLink":
        try manager.createSymbolicLink(at: input, withDestinationURL: other)
    case "nested", "linkedFolder":
        try manager.createDirectory(at: input, withIntermediateDirectories: false)
        try fresh.write(to: input.appendingPathComponent("child"))
    default:
        try fresh.write(to: input)
    }
    let upload = SFTPUploadDestination(path: "out", isDirectory: true)
    let control = SFTPProcessControl()
    var injected = false
    var failed = false
    var reachedLink = false
    do {
        try upload.send(source, retry: false, control: control) { line, _ in
            if line.hasPrefix("ln ") { reachedLink = true }
            try batch(line, in: root, policy: kind == "noHardlink" ? .noHardlink : .writable)
            if line.hasPrefix("put "), kind == "cancel" { #expect(control.cancel()) }
            guard line == "mkdir \"out\"" else { return }
            injected = true
            switch kind {
            case "file": try old.write(to: target)
            case "folder", "nested":
                try manager.createDirectory(at: target, withIntermediateDirectories: false)
                try old.write(to: target.appendingPathComponent("child"))
            case "link": try manager.createSymbolicLink(at: target, withDestinationURL: other)
            case "linkedFolder": try manager.createSymbolicLink(at: target, withDestinationURL: root)
            default: break
            }
        }
    } catch {
        failed = true
        if kind == "noHardlink" {
            let parts = error.localizedDescription.components(separatedBy: "SFTP")
            #expect(parts.count == 2)
            #expect(error.localizedDescription.contains(UpdateLocalization.text(
                ru: "Часть файлов могла сохраниться.", en: "Some files may have been saved."
            )))
        }
    }
    #expect(failed)
    if kind != "localLink" { #expect(injected) }
    if kind == "noHardlink" { #expect(reachedLink) }
    let expected = SHA256.hash(data: old)
    #expect(try SHA256.hash(data: Data(contentsOf: other)) == expected)
    switch kind {
    case "file", "link":
        #expect(try SHA256.hash(data: Data(contentsOf: target)) == expected)
        if kind == "link" { #expect(try manager.destinationOfSymbolicLink(atPath: target.path) == other.path) }
    case "folder", "nested":
        let child = target.appendingPathComponent("child")
        #expect(try SHA256.hash(data: Data(contentsOf: child)) == expected)
    case "linkedFolder":
        #expect(try manager.destinationOfSymbolicLink(atPath: target.path) == root.path)
        #expect(!manager.fileExists(atPath: root.appendingPathComponent("child").path))
    default:
        #expect(!manager.fileExists(atPath: target.path))
    }
}

@Test("Replacing a source directory with a symlink never sends the substitute's child",
      arguments: ["mkdir", "chmod"])
func sftpDirectorySafeSourceSwap(step: String) throws {
    let manager = FileManager.default
    let root = try disposableDirectory()
    defer { try? manager.removeItem(at: root) }
    let source = root.appendingPathComponent("src", isDirectory: true)
    let other = root.appendingPathComponent("other", isDirectory: true)
    for folder in [source, other] {
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(folder.lastPathComponent.utf8).write(to: folder.appendingPathComponent("item"))
    }
    var swapped = false
    let upload = SFTPUploadDestination(path: "out", isDirectory: true)
    #expect(throws: SFTPServiceError.self) {
        try upload.send(source, retry: false, control: SFTPProcessControl()) { line, _ in
            #expect(!line.hasPrefix("put "))
            try batch(line, in: root)
            if !swapped && line.hasPrefix(step + " ") {
                try manager.moveItem(at: source, to: root.appendingPathComponent("previous"))
                try manager.createSymbolicLink(at: source, withDestinationURL: other)
                swapped = true
            }
        }
    }
    #expect(swapped)
    #expect(try manager.contentsOfDirectory(atPath: root.appendingPathComponent("out").path).isEmpty)
}

@Test("Publish a nested tree via separate links and retain only completed children on interruption",
      arguments: [false, true])
func sftpDirectorySafePublish(interrupt: Bool) throws {
    let manager = FileManager.default
    let root = try disposableDirectory()
    defer { try? manager.removeItem(at: root) }
    let source = root.appendingPathComponent("src", isDirectory: true)
    let contents = source.appendingPathComponent("две папки", isDirectory: true)
    try manager.createDirectory(at: contents, withIntermediateDirectories: true)
    let names = [".hidden", "two words"]
    for name in names { try Data(name.utf8).write(to: contents.appendingPathComponent(name)) }
    let control = SFTPProcessControl()
    var links = 0
    var finished = false
    do {
        try SFTPUploadDestination(path: "out", isDirectory: true).send(
            source, retry: false, control: control
        ) { line, _ in
            #expect(!line.hasPrefix("rename ") && !line.hasPrefix("put -pR "))
            try batch(line, in: root)
            if line.hasPrefix("ln ") {
                links += 1
                if interrupt && links == 1 { #expect(control.cancel()) }
                if !interrupt && links == 2 { #expect(!control.cancel()) }
            }
        }
        finished = true
    } catch { if !interrupt { throw error } }
    #expect(finished == !interrupt)
    #expect(links == (interrupt ? 1 : 2))
    let out = root.appendingPathComponent("out/две папки")
    let remaining = try manager.contentsOfDirectory(atPath: out.path)
    #expect(remaining.count == links)
    for name in remaining {
        #expect(names.contains(name))
        let digest = SHA256.hash(data: try Data(contentsOf: out.appendingPathComponent(name)))
        #expect(digest == SHA256.hash(data: Data(name.utf8)))
    }
}

@Test("Interrupted folder uploads lead with the recovery action without exposing batch commands",
      arguments: [false, true])
func sftpInterruptedFolderMessage(retry: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let child = root.appendingPathComponent("note")
    let original = Data("unchanged".utf8)
    try original.write(to: child)
    var count = 0
    do {
        try SFTPUploadDestination(path: "out", isDirectory: true).send(
            root, retry: retry, control: SFTPProcessControl()
        ) { command, _ in
            count += 1
            if retry || command.contains(".sr-transfer-") {
                throw SFTPServiceError.commandFailed("sftp> \(command)\nremote mkdir: Failure")
            }
        }
        Issue.record("The failed folder upload must not complete")
    } catch SFTPServiceError.commandFailed(let message) {
        #expect(count == (retry ? 1 : 3))
        #expect(message.hasPrefix(UpdateLocalization.text(
            ru: "Часть файлов могла сохраниться.", en: "Some files may have been saved."
        )))
        #expect(!message.contains("sftp>"))
        #expect(!message.contains(".sr-transfer-"))
        if retry {
            #expect(message.contains(UpdateLocalization.text(
                ru: "Существующие папки не заменяются.", en: "Existing folders are not replaced."
            )))
        }
    }
    #expect(try Data(contentsOf: child) == original)
}

@Test("A failed manual mkdir retains permission guidance but hides command echoes")
func sftpFolderCreationMessage() {
    let raw = "sftp> mkdir \"blocked\"\nremote mkdir: Failure"
    let message = SFTPFolderFailure.creation(raw).localizedDescription
    #expect(!message.contains("sftp>"))
    #expect(message.contains(UpdateLocalization.text(ru: "Не удалось создать папку.", en: "Could not create the folder.")))
    #expect(SFTPFolderFailure.creation("denied").localizedDescription == SFTPServiceError.commandFailed("denied").localizedDescription)
}

@Test("Transfer callbacks and timer refreshes do not hide a rejected mkdir")
@MainActor
func sftpFolderFailureSurvivesAdjacentWrites() async throws {
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let model = SFTPBrowserModel(transfers: SFTPTransferQueue())
    var reloads = 0
    model.createDirectory(named: "blocked", settings: settings) { _, _ in
        throw SFTPServiceError.commandFailed("sftp> mkdir blocked")
    }
    // The main actor cannot deliver the completion until this task first yields.
    #expect(model.isBusy)
    model.refreshAfterWrite { reloads += 1 }
    let deadline = ContinuousClock.now + .seconds(5)
    while model.isBusy && ContinuousClock.now < deadline { await Task.yield() }
    let failed = try #require(model.errorMessage)
    model.refreshAfterWrite { reloads += 1 }
    model.clearRecoveredListingError()
    #expect(model.errorMessage == failed)
    model.createDirectory(named: "..", settings: settings) { _, _ in Issue.record("Invalid mkdir dispatched") }
    model.refreshAfterWrite { reloads += 1 }
    model.clearRecoveredListingError()
    #expect(model.errorMessage == SFTPServiceError.invalidName.localizedDescription)
    #expect(reloads == 0)
    model.reset()
    model.refreshAfterWrite { reloads += 1 }
    #expect(reloads == 1)
    #expect(model.errorMessage == nil)
}

@Test("Raw staging details are not attached to SFTP error labels")
func sftpFolderFailureSafeDisplay() {
    for source in ["sftp> mkdir blocked", "remote mkdir .sr-transfer-example: Failure"] {
        let message = SFTPFolderFailure.visible(source)
        #expect(!message.contains("sftp>"))
        #expect(!message.contains(".sr-transfer-"))
    }
    #expect(SFTPFolderFailure.visible("Access denied") == "Access denied")
}
