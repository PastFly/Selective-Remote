import Foundation
import Testing
@testable import SelectiveRemote

@Test("OpenSSH reports failed file operations even when the SSH transport succeeds")
func sftpBatchRejectsUnwrittenCopy() throws {
    // -D connects the system binaries over pipes. No host, credentials or listener.
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("upload.bin")
    let copy = directory.appendingPathComponent("upload copy.bin")
    let content = Data("synthetic".utf8)
    try content.write(to: source)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "fixture.invalid"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let arguments = SFTPService.connectionArguments(settings: settings, controlPath: SSHService.newSFTPControlPath())
    try #require(arguments.last == settings.host)

    func run(_ command: String, readOnly: Bool = true) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
        process.currentDirectoryURL = directory
        process.environment = ["HOME": directory.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        let server = "/usr/libexec/sftp-server" + (readOnly ? " -R" : "")
        process.arguments = ["-D", server, "-F", "/dev/null"] + arguments.dropLast()
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
        try input.fileHandleForWriting.close()
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    let upload = try SFTPService.uploadCommand(
        localURL: source, remotePath: copy.lastPathComponent, isDirectory: false
    )
    let save = try SFTPService.uploadFileContentsCommand(localURL: source, remotePath: copy.lastPathComponent)
    try #require(run("ls -la .") == 0)
    #expect(try run(upload) != 0)
    #expect(try run(save) != 0)
    #expect(try run("get absent.bin result.bin") != 0)
    #expect(try run("ls -ln absent.bin") != 0)
    #expect(try run("rmdir absent-directory") != 0)
    #expect(try run("chmod 600 absent.bin\nmkdir unexpected", readOnly: false) != 0)
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("unexpected").path))
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    #expect(try run(upload, readOnly: false) == 0)
    #expect(try Data(contentsOf: copy) == content)
    #expect(try run("get \"upload copy.bin\" result.bin") == 0)
    #expect(try Data(contentsOf: directory.appendingPathComponent("result.bin")) == content)
}

@Test("File permission errors after authentication do not ask for a new password")
func sftpBatchFailurePreservesAuthentication() {
    let denied = SFTPServiceError.batchFailure(status: 1, output: "remote open: Permission denied")
    guard case let .commandFailed(message) = denied else {
        Issue.record("A denied file operation must remain an operation failure")
        return
    }
    #expect(!message.isEmpty)
    #expect(message != "remote open: Permission denied")
    let listing = SFTPServiceError.batchFailure(status: 1, output: "sftp> ls -la hidden-directory\nFailure")
    #expect(!listing.localizedDescription.contains("hidden-directory"))
    #expect(!listing.localizedDescription.contains("sftp>"))
    let other = SFTPServiceError.batchFailure(status: 1, output: "Permission denied.txt: No such file\n")
    guard case .commandFailed("Permission denied.txt: No such file") = other else {
        Issue.record("Other diagnostics must survive")
        return
    }
}
