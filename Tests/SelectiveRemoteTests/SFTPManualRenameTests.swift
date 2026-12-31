import Foundation
import Testing
@testable import SelectiveRemote

@Test("Manual Rename must not replace a concurrent file or move an independently changed source",
      arguments: ["destination", "source", "unchanged"])
func sftpManualRenameStaleListing(_ change: String) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("a")
    let destination = root.appendingPathComponent("b")
    let original = Data("original".utf8)
    let newer = Data("independent version".utf8)
    try original.write(to: source)
    let listing = try sftpFixtureOutput("ls -la .", in: root)
    let entry = try #require(SFTPService.parseListing(listing, directory: ".").first { $0.name == "a" })
    if change == "destination" { try newer.write(to: destination) }
    if change == "source" { try newer.write(to: source) }
    var sentRename = false
    var success = false
    do {
        try SFTPService.rename(entry, in: ".", to: "b", control: SFTPProcessControl()) { command, _ in
            if command.hasPrefix("rename ") { sentRename = true }
            return try sftpFixtureOutput(command, in: root)
        }
        success = true
    } catch { }
    #expect(success == (change == "unchanged"))
    #expect(sentRename == (change == "unchanged"))
    let left = try? Data(contentsOf: source)
    let right = try? Data(contentsOf: destination)
    #expect(left == (change == "unchanged" ? nil : change == "source" ? newer : original))
    #expect(right == (change == "source" ? nil : change == "destination" ? newer : original))
}

@Test("Rename verifies a nested listing and stops on cancellation or an ambiguous target",
      arguments: ["cancel", "unreadable", "symbolicLink", "allowed"])
func sftpManualRenameBoundaries(_ scenario: String) throws {
    let root = try disposableDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("project files")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let source = folder.appendingPathComponent("original")
    let name = "new -> file"
    let target = folder.appendingPathComponent(name)
    let original = Data("example".utf8)
    try original.write(to: source)
    let listing = try sftpFixtureOutput("ls -la \"project files\"", in: root)
    let entry = try #require(SFTPService.parseListing(listing, directory: "project files").first { $0.name == "original" })
    if scenario == "symbolicLink" {
        try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: "original")
    }
    let control = SFTPProcessControl()
    var sentRename = false
    do {
        try SFTPService.rename(entry, in: "project files", to: name, control: control) { command, _ in
            if command.hasPrefix("rename ") { sentRename = true }
            let output = try sftpFixtureOutput(command, in: root)
            if scenario == "cancel" { control.cancel() }
            if scenario == "unreadable" { return output + "\nunknown result" }
            return output
        }
    } catch {
        #expect(scenario != "allowed")
    }
    #expect(sentRename == (scenario == "allowed"))
    let remaining = try? Data(contentsOf: scenario == "allowed" ? target : source)
    #expect(remaining == original)
    if scenario == "symbolicLink" {
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: target.path) == "original")
    }
}

@Test("Rename holds both paths across tabs, cancellation and stale refresh even for Replace")
@MainActor
func sftpManualRenameReservation() throws {
    let profile = UUID()
    let a = SFTPTransferQueue()
    let b = SFTPTransferQueue()
    a.remoteProfileID = profile
    b.remoteProfileID = profile
    b.conflictPolicy = .replace
    let peer = SFTPBrowserModel(transfers: b)
    let stale = peer.unlistedNames(for: profile, in: "/qa")
    func writer(_ name: String) -> SFTPTransferRequest {
        SFTPTransferRequest(
            item: SFTPTransferItem(
                id: UUID(), direction: .upload, name: name, source: "local",
                destination: "/qa/" + name, totalBytes: 1, createdAt: Date(),
                phase: .queued, transferredBytes: 0, bytesPerSecond: 0
            ),
            remoteTarget: (profile, "/./qa//", name),
            operation: { _, _ in Issue.record("A competing upload ran") },
            progressProbe: { nil }, completion: {}
        )
    }
    let first = try #require(a.reserveRename(for: profile, in: "/qa", from: "a", to: "b"))
    #expect(b.reserveRename(for: profile, in: "/qa/.", from: "c", to: "a") == nil)
    b.enqueue(writer("b"))
    a.endSession()
    #expect(throws: CancellationError.self) { try first.beginCommit() }
    b.enqueue(writer("a"))
    #expect(b.items.map(\.phase) == [.failed, .failed])
    a.finishRename(first, succeeded: false)
    #expect(peer.unlistedNames(for: profile, in: "/qa").isEmpty)
    let second = try #require(a.reserveRename(for: profile, in: "/qa/", from: "a", to: "b"))
    a.finishRename(second, succeeded: true)
    peer.applyListing([], at: "/qa", after: stale)
    #expect(Set(peer.unlistedNames(for: profile, in: "/qa").values) == ["a", "b"])
    b.enqueue(writer("b"))
    #expect(a.reserveRename(for: profile, in: "/qa", from: "a", to: "b") == nil)
    b.cancelAll()
}
