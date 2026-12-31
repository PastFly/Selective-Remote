import CryptoKit
import Foundation
import Testing
import os
@testable import SelectiveRemote

private let original = "original file"
private let draft = "replacement payload"

private func opened(_ root: URL, mode: Int = 0o750, sessionID: UUID = UUID(),
                    profileID: UUID = UUID()) throws -> SFTPRemoteTextDocument {
    let name = "existing file"
    let file = root.appendingPathComponent(name)
    try Data(original.utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    let listing = try sftpFixtureOutput("ls -la .", in: root)
    let entry = try #require(SFTPService.parseListing(listing, directory: ".").first { $0.name == name })
    return SFTPRemoteTextDocument(sessionID: sessionID, profileID: profileID, remotePath: name,
                                  original: entry, text: original)
}

@Test("SFTP editor keeps the original until publication and preserves its POSIX mode",
      arguments: ["write", "rename", "cancel", "concurrent", "normal", "empty", "readonly"])
func sftpEditorSaveIntegrity(scenario: String) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let mode = scenario == "readonly" ? 0o444 : 0o750
    let document = try opened(root, mode: mode)
    let file = root.appendingPathComponent(document.name)
    let control = SFTPProcessControl()
    let invoked = OSAllocatedUnfairLock(initialState: [String]())
    let edited = "ORIGINAL FILE"
    let content = scenario == "empty" ? "" : draft
    var success = false
    do {
        try document.publish(content, control: control) { command, _ in
            let verb = String(command.prefix { $0 != " " })
            invoked.withLock { $0.append(verb) }
            let policy: ServerPolicy = switch (scenario, verb) {
            case ("write", "put"): .denyWrite
            case ("rename", "rename"): .noRename
            default: .writable
            }
            let reply = try sftpFixtureOutput(command, in: root, policy: policy)
            if verb == "put" {
                if scenario == "cancel" { control.cancel() }
                if scenario == "concurrent" { try Data(edited.utf8).write(to: file) }
            }
            return reply
        }
        success = true
    } catch { }
    let shouldSave = scenario == "normal" || scenario == "empty"
    let expected = shouldSave ? content : (scenario == "concurrent" ? edited : original)
    #expect(success == shouldSave)
    let bytes = try Data(contentsOf: file)
    #expect(bytes == Data(expected.utf8))
    #expect(SHA256.hash(data: bytes) == SHA256.hash(data: Data(expected.utf8)))
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == mode)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [document.name])
    let verbs = invoked.withLock { $0 }
    #expect(verbs.contains("rename") == (scenario == "rename" || shouldSave))
    #expect(verbs.contains("put") == (scenario != "readonly"))
}

@Test("A missing hardlink extension never authorizes replacement, including on retry",
      arguments: [true, false])
func sftpEditorNoHardlinks(occupied: Bool) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("target")
    let source = root.appendingPathComponent("source")
    try Data(draft.utf8).write(to: source)
    let upload = SFTPUploadDestination(path: "target", isDirectory: false, localSource: source)
    for retry in [false, true] {
        var linked = false
        #expect(throws: SFTPServiceError.self) {
            try upload.send(source, retry: retry, control: SFTPProcessControl()) { cmd, _ in
                if cmd.hasPrefix("ln ") {
                    linked = true
                    if occupied && !retry { try Data(original.utf8).write(to: file) }
                }
                #expect(!cmd.hasPrefix("rename "))
                try batch(cmd, in: root, policy: .noHardlink)
            }
        }
        #expect(linked)
        if occupied {
            #expect(try Data(contentsOf: file) == Data(original.utf8))
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }
}

@Test("Saving from the editor uses a fresh draft after failure and refuses a changed connection")
@MainActor
func sftpEditorSession() async throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "editor.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let session = SFTPBrowserSession()
    session.settings = settings
    let remote = session.remote
    let queue = session.transfers
    let doc = try opened(root, sessionID: queue.sessionID, profileID: profile.id)
    remote.editorDocument = doc
    let attempts = OSAllocatedUnfairLock(initialState: [String]())
    @Sendable func write(_ settings: SSHConnectionSettings, _ document: SFTPRemoteTextDocument,
                         _ draft: String, _ control: SFTPProcessControl) throws {
        attempts.withLock { $0.append(draft) }
        throw SFTPServiceError.commandFailed("synthetic denial")
    }
    remote.save(doc, text: "cancelled", settings: settings, write: write)
    let cancelled = try #require(remote.editorSaveID)
    remote.cancelEditorSave()
    #expect(remote.editorMessage != nil && remote.editorDocument == doc)
    queue.retry(cancelled)
    for attempt in ["first", "new draft"] {
        remote.save(doc, text: attempt, settings: settings, write: write)
        remote.save(doc, text: "double submission", settings: settings, write: write)
        let deadline = ContinuousClock.now + .seconds(3)
        while remote.editorSaveID != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(remote.editorSaveID == nil)
        #expect(remote.editorMessage?.contains("synthetic denial") == true)
        #expect(remote.editorDocument == doc)
        queue.retry(try #require(queue.items.last?.id))
    }
    #expect(queue.items.map(\.phase) == [.cancelled, .failed, .failed])
    profile.host = "other.example.invalid"
    let next = try SSHConnectionSettings(profile: profile, identity: nil)
    session.settings = next
    remote.save(doc, text: "stale", settings: next, write: write)
    #expect(remote.editorSaveID == nil && remote.editorMessage != nil)
    #expect(queue.items.count == 3)
    #expect(attempts.withLock { $0 } == ["first", "new draft"])
}

@Test("After a denied write the editor can save its revised draft without hardlink support")
@MainActor
func sftpEditorRetryWithOpenSSH() async throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("working")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "fixture.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let session = SFTPBrowserSession()
    session.settings = settings
    let remote = session.remote
    let openedFile = try opened(folder, mode: 0o600, sessionID: session.transfers.sessionID, profileID: profile.id)
    // The pane has navigated away. Completion must not load the original directory over it.
    let doc = SFTPRemoteTextDocument(sessionID: openedFile.sessionID, profileID: profile.id,
                                     remotePath: "working/" + openedFile.name,
                                     original: openedFile.original, text: openedFile.text)
    remote.editorDocument = doc
    let target = folder.appendingPathComponent(doc.name)
    for denied in [true, false] {
        remote.save(doc, text: denied ? "failed draft" : draft, settings: settings) { _, document, text, control in
            try document.publish(text, control: control) { command, _ in
                let policy: ServerPolicy = denied && command.hasPrefix("put ") ? .denyWrite : .noHardlink
                return try sftpFixtureOutput(command, in: root, policy: policy)
            }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while remote.editorSaveID != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(remote.editorSaveID == nil)
        #expect((remote.editorDocument != nil) == denied)
        #expect((remote.editorMessage != nil) == denied)
        #expect(session.transfers.items.last?.phase == (denied ? .failed : .completed))
        let expected = Data((denied ? original : draft).utf8)
        let actual = try Data(contentsOf: target)
        #expect(actual == expected)
        #expect(SHA256.hash(data: actual) == SHA256.hash(data: expected))
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [doc.name])
        #expect(remote.currentPath == "." && !remote.isBusy)
    }
}

@Test("Rebinding during commit releases the sheet and cannot refresh the old connection")
@MainActor
func sftpEditorCommitRebind() async throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "first.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let session = SFTPBrowserSession()
    session.settings = settings
    let remote = session.remote
    let doc = try opened(root, sessionID: session.transfers.sessionID, profileID: profile.id)
    remote.editorDocument = doc
    let committing = OSAllocatedUnfairLock(initialState: false)
    let finish = DispatchSemaphore(value: 0)
    defer { finish.signal() }
    remote.save(doc, text: draft, settings: settings) { _, _, _, control in
        try control.beginCommit()
        committing.withLock { $0 = true }
        _ = finish.wait(timeout: .now() + 5)
    }
    let deadline = ContinuousClock.now + .seconds(4)
    while !committing.withLock({ $0 }), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(committing.withLock { $0 })
    profile.host = "other.example.invalid"
    session.settings = try SSHConnectionSettings(profile: profile, identity: nil)
    finish.signal()
    while session.transfers.activeCount != 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.transfers.activeCount == 0)
    #expect(remote.editorDocument == doc)
    #expect(remote.editorSaveID == nil)
    #expect(remote.editorMessage != nil)
    #expect(!remote.isBusy)
}

@Test("An editor recheck catches a same-size change with the original timestamp")
func sftpEditorExternalConflict() throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let document = try opened(root, mode: 0o600)
    let file = root.appendingPathComponent(document.name)
    let time = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
    let other = Data(original.uppercased().utf8)
    try other.write(to: file)
    try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
    let seen = OSAllocatedUnfairLock(initialState: false)
    #expect(throws: SFTPServiceError.self) {
        try document.publish(draft, control: SFTPProcessControl()) { cmd, _ in
            if cmd.hasPrefix("get ") { seen.withLock { $0 = true } }
            return try sftpFixtureOutput(cmd, in: root)
        }
    }
    #expect(seen.withLock { $0 })
    #expect(try Data(contentsOf: file) == other)
}

@Test("Editor and queue retain the draft and hide failed batch commands and staging paths")
@MainActor
func sftpEditorFailurePresentation() async throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "editor.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let session = SFTPBrowserSession()
    session.settings = settings
    let remote = session.remote
    let queue = session.transfers
    let doc = try opened(root, sessionID: queue.sessionID, profileID: profile.id)
    remote.editorDocument = doc
    for output in [
        "sftp> put draft .sr-transfer-fixture/item\nFailure",
        "stat SelectiveRemote-SFTP-Save-fixture/draft: Failure",
        "sftp> put " + String(repeating: "x", count: 4_050) + " hidden-destination\nFailure"
    ] {
        remote.save(doc, text: draft, settings: settings) { _, _, _, _ in
            throw SFTPServiceError.batchFailure(status: 1, output: output)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while remote.editorSaveID != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(remote.editorSaveID == nil)
        let message = try #require(remote.editorMessage)
        #expect(!message.isEmpty)
        #expect(queue.items.last?.phase == .failed)
        #expect(queue.items.last?.errorMessage == message)
        #expect(remote.editorDocument == doc)
        for marker in ["sftp>", ".sr-transfer-", "SelectiveRemote-SFTP-", "hidden-destination"] {
            #expect(!message.contains(marker))
        }
    }
}
