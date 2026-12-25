import Dispatch
import Foundation
import Testing
@testable import SelectiveRemote

private func temporarySFTPFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@MainActor
private func waitForSFTPRefresh(_ ready: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(5)
    while !ready(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(15))
    }
    try #require(ready())
}

private func queuedDownload(
    _ file: URL,
    shouldWrite: @escaping @Sendable (_ resume: Bool) throws -> Bool = { _ in true }
) -> SFTPTransferRequest {
    let data = Data("synthetic download".utf8)
    return SFTPTransferRequest(
        item: SFTPTransferItem(
            id: UUID(), direction: .download, name: file.lastPathComponent,
            source: "/fixture.bin", destination: file.path, totalBytes: Int64(data.count),
            createdAt: Date(), phase: .queued, transferredBytes: 0, bytesPerSecond: 0
        ),
        operation: { resume, _ in
            if try shouldWrite(resume) { try data.write(to: file) }
        },
        progressProbe: { nil },
        completion: {}
    )
}

@Test("A completed download immediately appears in the opposite local pane")
@MainActor
func sftpDownloadRefreshesOppositeLocalPane() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }

    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let transfers = tab.right.session.transfers
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    try #require(local.entries.isEmpty && local.errorMessage == nil)
    let file = root.appendingPathComponent("fixture.bin")
    transfers.enqueue(queuedDownload(file))
    try await waitForSFTPRefresh { transfers.completedCount == 1 && !local.isBusy }
    #expect(try Data(contentsOf: file) == Data("synthetic download".utf8))
    #expect(local.entries.map(\.name) == ["fixture.bin"])
}

@Test("Background refresh preserves selection, filter and sorting on the right")
@MainActor
func sftpDownloadRefreshKeepsSelection() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let existing = root.appendingPathComponent("keep.bin")
    try Data([0]).write(to: existing)
    let tab = SFTPWorkspaceTab(leftKind: .remote, rightKind: .local)
    let local = tab.right.session.local
    let transfers = tab.left.session.transfers
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    let selected = try #require(local.entries.first?.id)
    local.filterText = ".bin"
    local.sortDirection = .descending
    local.selectedEntryIDs = [selected]
    transfers.enqueue(queuedDownload(root.appendingPathComponent("fixture.bin")))
    try await waitForSFTPRefresh { transfers.completedCount == 1 && !local.isBusy }
    #expect(local.entries.map(\.name) == ["keep.bin", "fixture.bin"])
    #expect(local.selectedEntryIDs == [selected])
    #expect(local.filterText == ".bin")
    #expect(local.sortDirection == .descending)
}

@Test("A download cannot navigate or refresh a different local folder")
@MainActor
func sftpDownloadRefreshRespectsNavigation() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appendingPathComponent("other", isDirectory: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let transfers = tab.right.session.transfers
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    let file = local.currentDirectory.appendingPathComponent("fixture.bin")
    let release = DispatchSemaphore(value: 0)
    transfers.enqueue(queuedDownload(file) { _ in
        release.wait(timeout: .now() + 5) == .success
    })
    try await waitForSFTPRefresh { transfers.items.first?.phase == .running }
    try Data([0]).write(to: other.appendingPathComponent("keep.bin"))
    local.navigate(to: other)
    try await waitForSFTPRefresh { !local.isBusy }
    local.filterText = ".bin"
    let selected = try #require(local.entries.first?.id)
    local.selectedEntryIDs = [selected]
    // An unrelated new file would appear if the completion refreshed the wrong pane.
    try Data([0]).write(to: other.appendingPathComponent("marker.bin"))
    release.signal()
    try await waitForSFTPRefresh { transfers.completedCount == 1 && !local.isBusy }
    #expect(try Data(contentsOf: file) == Data("synthetic download".utf8))
    #expect(local.currentDirectory == other.standardizedFileURL)
    #expect(local.entries.map(\.name) == ["keep.bin"])
    #expect(local.filterText == ".bin")
    #expect(local.selectedEntryIDs == [selected])
}

@Test("A failed download does not alter the local list until a successful retry")
@MainActor
func sftpDownloadRefreshOnlyAfterSuccess() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([0]).write(to: root.appendingPathComponent("keep.bin"))
    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let transfers = tab.right.session.transfers
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    local.filterText = ".bin"
    let selected = try #require(local.entries.first?.id)
    local.selectedEntryIDs = [selected]
    try Data([0]).write(to: root.appendingPathComponent("marker.bin"))
    let request = queuedDownload(root.appendingPathComponent("fixture.bin")) { resume in
        guard resume else { throw CocoaError(.fileWriteUnknown) }
        return true
    }
    transfers.enqueue(request)
    try await waitForSFTPRefresh { transfers.items.first?.phase == .failed && !local.isBusy }
    #expect(local.entries.map(\.name) == ["keep.bin"])
    #expect(local.selectedEntryIDs == [selected])
    transfers.retry(request.item.id)
    try await waitForSFTPRefresh { transfers.completedCount == 1 && !local.isBusy }
    #expect(local.entries.map(\.name) == ["fixture.bin", "keep.bin", "marker.bin"])
    #expect(local.currentDirectory == root.standardizedFileURL)
    #expect(local.filterText == ".bin")
    #expect(local.selectedEntryIDs == [selected])
}

@Test("Copy, internal drag and typed drops queue downloads to the resolved local destination")
@MainActor
func sftpDownloadRefreshUsesResolvedDestination() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("fixture.bin")
    try Data([0]).write(to: original)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let entry = SFTPRemoteEntry(
        name: "fixture.bin", isDirectory: false, isSymbolicLink: false, size: 18,
        permissions: "", owner: "", group: "", modifiedText: "", modificationDate: nil
    )
    let payload = SFTPRemoteDragPayload(
        profileID: settings.profileID, remotePath: "/fixture.bin", name: entry.name, isDirectory: false
    )
    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let source = tab.right.session
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    let selected = try #require(local.entries.first?.id)
    local.selectedEntryIDs = [selected]
    // Both Copy and the internal AppKit drag use the entry overload. Inspect the
    // queued path and cancel before yielding MainActor so no transport runs.
    for typedDrop in [false, true] {
        if typedDrop {
            source.remote.download(payload: payload, to: local.currentDirectory, settings: settings)
        } else {
            source.remote.download(entry, to: local.currentDirectory, settings: settings)
        }
        source.transfers.cancelAll()
        let item = try #require(source.transfers.items.last)
        #expect(item.phase == .cancelled)
        #expect(item.direction == .download)
        let target = URL(fileURLWithPath: item.destination)
        #expect(target.lastPathComponent != original.lastPathComponent)
        #expect(target.deletingLastPathComponent().standardizedFileURL.path == local.currentDirectory.path)
        source.transfers.enqueue(queuedDownload(target))
        try await waitForSFTPRefresh { source.transfers.activeCount == 0 && !local.isBusy }
        let visible = local.entries.map { $0.url.standardizedFileURL.path }
        #expect(visible.contains(target.standardizedFileURL.path))
        #expect(try Data(contentsOf: target) == Data("synthetic download".utf8))
        #expect(local.selectedEntryIDs == [selected])
    }
    #expect(try Data(contentsOf: original) == Data([0]))
    #expect(local.entries.count == 3)
}

@Test("Cancelling a download never refreshes the destination or drops its selection")
@MainActor
func sftpDownloadRefreshSkipsCancellation() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appendingPathComponent("other", isDirectory: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
    try Data([0]).write(to: root.appendingPathComponent("keep.bin"))
    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let transfers = tab.right.session.transfers
    local.filterText = ".bin"
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    let selected = try #require(local.entries.first?.id)
    local.selectedEntryIDs = [selected]
    let release = DispatchSemaphore(value: 0)
    let request = queuedDownload(root.appendingPathComponent("fixture.bin")) { _ in
        _ = release.wait(timeout: .now() + 5)
        return false
    }
    transfers.enqueue(request)
    try await waitForSFTPRefresh { transfers.items.first?.phase == .running }
    try Data([0]).write(to: root.appendingPathComponent("marker.bin"))
    transfers.cancel(request.item.id)
    // Let the serial worker drain the cancelled operation before checking the pane.
    transfers.enqueue(queuedDownload(other.appendingPathComponent("done.bin")))
    release.signal()
    try await waitForSFTPRefresh { transfers.activeCount == 0 && !local.isBusy }
    #expect(transfers.items.map(\.phase) == [.cancelled, .completed])
    #expect(local.entries.map(\.name) == ["keep.bin"])
    #expect(local.filterText == ".bin")
    #expect(local.selectedEntryIDs == [selected])
}

@Test("A late result from a cancelled download cannot finish its queued retry", arguments: [false, true])
@MainActor
func sftpDownloadRefreshAfterImmediateRetry(lateError: Bool) async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let transfers = tab.right.session.transfers
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    let file = root.appendingPathComponent("fixture.bin")
    let release = DispatchSemaphore(value: 0)
    let request = queuedDownload(file) { resume in
        if resume { return true }
        guard release.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
        if lateError { throw CancellationError() }
        return false
    }
    transfers.enqueue(request)
    try await waitForSFTPRefresh { transfers.items.first?.phase == .running }
    transfers.cancel(request.item.id)
    transfers.retry(request.item.id)
    #expect(transfers.items.first?.phase == .queued)
    release.signal()
    try await waitForSFTPRefresh { transfers.activeCount == 0 && !local.isBusy }
    #expect(transfers.items.first?.phase == .completed)
    #expect(local.entries.map(\.name) == ["fixture.bin"])
    #expect(try Data(contentsOf: file) == Data("synthetic download".utf8))
}
