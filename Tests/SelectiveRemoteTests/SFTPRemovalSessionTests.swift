import Foundation
import Testing
@testable import SelectiveRemote

@Test("A selected file that becomes a directory must never be removed recursively")
func sftpRemovalSessionChangedType() throws {
    var commands: [String] = []
    try SFTPService.removeMany(items: [("file", false), ("folder", true)], shell: { command in
        guard command.hasPrefix("rm ") else { return "sr-rm-ready" }
        commands.append(command)
        return ""
    }, sftp: { _, _ in Issue.record("Unexpected retry") })
    #expect(commands == ["rm -f -- 'file'", "rm -rf -- 'folder'"])
}

@Test("A lost or cancelled rm reply never deletes a replacement via SFTP",
      arguments: ["lost", "cancel", "confirmed"])
func sftpRemovalSessionAmbiguousReply(_ outcome: String) {
    var commands: [String] = []
    var contents = "original"
    var completed = false
    do {
        try SFTPService.removeMany(items: [("folder", true)], shell: { command in
            commands.append(command)
            guard command.hasPrefix("rm ") else { return "sr-rm-ready" }
            contents = "replacement"
            if outcome == "lost" { throw SFTPServiceError.commandFailed("missing reply") }
            if outcome == "cancel" { throw CancellationError() }
            return ""
        }, sftp: { _, _ in contents = "deleted twice" })
        completed = true
    } catch { }
    #expect(completed == (outcome == "confirmed"))
    #expect(commands.filter { $0.hasPrefix("rm ") }.count == 1)
    #expect(contents == "replacement")
}

@Test("Only a read-only capability check can select internal-sftp",
      arguments: ["restricted", "banner", "cancel"])
func sftpRemovalSessionRestricted(_ result: String) {
    var removed: [String] = []
    var cancelled = false
    do {
        try SFTPService.removeMany(items: [("file", false), ("folder", true)], shell: { command in
            #expect(!command.hasPrefix("rm "))
            if result == "cancel" { throw CancellationError() }
            if result == "banner" { return "SFTP only" }
            throw SFTPServiceError.commandFailed("SFTP only")
        }, sftp: { path, directory in
            removed.append(path + (directory ? "/" : ""))
        })
    } catch is CancellationError {
        cancelled = true
    } catch {
        Issue.record("Unexpected probe failure")
    }
    #expect(cancelled == (result == "cancel"))
    #expect(removed == (cancelled ? [] : ["file", "folder/"]))
}

@Test("A reconnect between the read-only check and removal cannot redirect the request")
func sftpRemovalSessionReopen() throws {
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "test.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let owner = SFTPProcessOwner()
    try owner.retain(settings)
    defer { _ = owner.shutdown() }
    var removed = false
    #expect(throws: CancellationError.self) {
        try owner.withSession(for: settings) {
            try SFTPService.removeMany(items: [("file", false)], shell: { _ in
                owner.release(settings)
                try owner.retain(settings)
                throw SFTPServiceError.commandFailed("disconnected")
            }, sftp: { _, _ in
                _ = try owner.session(for: settings)
                removed = true
            })
        }
    }
    #expect(!removed)
    _ = try owner.session(for: settings)
}
