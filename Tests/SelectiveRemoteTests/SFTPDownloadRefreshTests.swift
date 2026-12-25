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

private func queuedDownload(_ file: URL) -> SFTPTransferRequest {
    let data = Data("synthetic download".utf8)
    return SFTPTransferRequest(
        item: SFTPTransferItem(
            id: UUID(), direction: .download, name: file.lastPathComponent,
            source: "/fixture.bin", destination: file.path, totalBytes: Int64(data.count),
            createdAt: Date(), phase: .queued, transferredBytes: 0, bytesPerSecond: 0
        ),
        operation: { _, _ in try data.write(to: file) },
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
    let download = queuedDownload(local.currentDirectory.appendingPathComponent("fixture.bin"))
    local.navigate(to: other)
    try await waitForSFTPRefresh { !local.isBusy }
    // An unrelated new file would appear if the completion refreshed the wrong pane.
    try Data([0]).write(to: other.appendingPathComponent("marker"))
    transfers.enqueue(download)
    try await waitForSFTPRefresh { transfers.completedCount == 1 && !local.isBusy }
    #expect(local.currentDirectory == other.standardizedFileURL)
    #expect(local.entries.isEmpty)
}

@Test("A failed download does not alter the local list until a successful retry")
@MainActor
func sftpDownloadRefreshOnlyAfterSuccess() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let transfers = tab.right.session.transfers
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    try Data([0]).write(to: root.appendingPathComponent("marker"))
    let request = queuedDownload(root.appendingPathComponent("fixture.bin"))
    transfers.enqueue(SFTPTransferRequest(
        item: request.item,
        operation: { resume, control in
            guard resume else { throw CocoaError(.fileWriteUnknown) }
            try request.operation(resume, control)
        },
        progressProbe: request.progressProbe,
        completion: request.completion
    ))
    try await waitForSFTPRefresh { transfers.items.first?.phase == .failed && !local.isBusy }
    #expect(local.entries.isEmpty)
    transfers.retry(request.item.id)
    try await waitForSFTPRefresh { transfers.completedCount == 1 && !local.isBusy }
    #expect(local.entries.map(\.name) == ["fixture.bin", "marker"])
}
