import Dispatch
import Foundation
import Testing
import os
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
    shouldWrite: @escaping @Sendable (_ retry: Bool) throws -> Bool = { _ in true }
) -> SFTPTransferRequest {
    let data = Data("synthetic download".utf8)
    return SFTPTransferRequest(
        item: SFTPTransferItem(
            id: UUID(), direction: .download, name: file.lastPathComponent,
            source: "/fixture.bin", destination: file.path, totalBytes: Int64(data.count),
            createdAt: Date(), phase: .queued, transferredBytes: 0, bytesPerSecond: 0
        ),
        operation: { retry, _ in
            if try shouldWrite(retry) { try data.write(to: file) }
        },
        progressProbe: { nil },
        completion: {}
    )
}

@Test("A stopping worker still owns its local or remote path", arguments: [true, false], [true, false])
@MainActor
func sftpIntegrityStoppingWorker(remote: Bool, clear: Bool) async throws {
    let queue = SFTPTransferQueue()
    let profile = UUID()
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("fixture.bin")
    let entered = OSAllocatedUnfairLock(initialState: false)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let initial = remote ? queuedRemoteWrite(for: profile) : queuedDownload(url)
    queue.enqueue(SFTPTransferRequest(
        item: initial.item, remoteTarget: initial.remoteTarget,
        operation: { _, _ in
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + 5)
        }, progressProbe: { nil }, completion: {}
    ))
    try await waitForSFTPRefresh { entered.withLock { $0 } }
    queue.cancel(initial.item.id)
    if clear { queue.clearFinished() }
    if remote {
        #expect(queue.pendingRemoteNames(for: profile, in: "/qa").contains("fixture.bin"))
    } else {
        #expect(queue.pendingDownloads(in: root).contains(url))
    }
    let next = queuedDownload(root.appendingPathComponent("next"))
    queue.enqueue(next)
    #expect(queue.items.last?.phase == .queued)
    release.signal()
    try await waitForSFTPRefresh { queue.completedCount == 1 }
    #expect(queue.pendingRemoteNames(for: profile, in: "/qa").isEmpty)
    #expect(!queue.pendingDownloads(in: root).contains(url))
}

@Test("A stalled size lookup cannot hold up a finished transfer or the queue", arguments: [false, true])
@MainActor
func sftpProgressProbeDoesNotBlockCompletion(fail: Bool) async throws {
    let queue = SFTPTransferQueue()
    let probing = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    var completed = 0
    let request = SFTPTransferRequest(
        item: SFTPTransferItem(
            id: UUID(), direction: .upload, name: "first", source: "first",
            destination: "/first", totalBytes: 42, createdAt: Date(),
            phase: .queued, transferredBytes: 0, bytesPerSecond: 0
        ),
        operation: { _, _ in
            guard probing.wait(timeout: .now() + 4) == .success else { throw CancellationError() }
            if fail { throw CocoaError(.fileWriteUnknown) }
        },
        progressProbe: {
            probing.signal()
            _ = release.wait(timeout: .now() + 10)
            return 1
        },
        completion: { completed += 1 }
    )
    queue.enqueue(request)
    let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    queue.enqueue(queuedDownload(second) { _ in false })
    try await waitForSFTPRefresh { queue.activeCount == 0 }
    #expect(queue.items.map(\.phase) == [fail ? .failed : .completed, .completed])
    #expect(completed == (fail ? 0 : 1))
    #expect(queue.items.first?.transferredBytes == (fail ? 0 : 42))
}

@Test("Progress from a cancelled attempt cannot change a retry with the same ID")
@MainActor
func sftpProgressProbeIgnoresOldAttempt() async throws {
    let queue = SFTPTransferQueue()
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let probes = OSAllocatedUnfairLock(initialState: 0)
    let releaseProbe = DispatchSemaphore(value: 0)
    let releaseTransfer = DispatchSemaphore(value: 0)
    defer {
        releaseProbe.signal()
        releaseTransfer.signal()
    }
    let id = UUID()
    queue.enqueue(SFTPTransferRequest(
        item: SFTPTransferItem(
            id: id, direction: .upload, name: "retry", source: "retry", destination: "/retry",
            totalBytes: 100, createdAt: Date(), phase: .queued, transferredBytes: 0, bytesPerSecond: 0
        ),
        operation: { _, _ in
            attempts.withLock { $0 += 1 }
            guard releaseTransfer.wait(timeout: .now() + 10) == .success else { throw CancellationError() }
        },
        progressProbe: {
            let first = probes.withLock { $0 += 1; return $0 == 1 }
            if first {
                _ = releaseProbe.wait(timeout: .now() + 10)
                return 90
            }
            return 7
        },
        completion: {}
    ))
    try await waitForSFTPRefresh { probes.withLock { $0 } == 1 }
    queue.cancel(id)
    queue.retry(id)
    releaseTransfer.signal()
    try await waitForSFTPRefresh { attempts.withLock { $0 } == 2 }
    releaseProbe.signal()
    try await waitForSFTPRefresh { queue.items.first?.transferredBytes == 7 }
    releaseTransfer.signal()
    try await waitForSFTPRefresh { queue.completedCount == 1 }
    #expect(queue.items.first?.transferredBytes == 100)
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

@Test("Download refresh keeps the latest selection during transfer and overlapping listings")
@MainActor
func sftpDownloadRefreshTracksSelectionInFlight() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["a.bin", "b.bin", "hidden.txt"] {
        try Data([0]).write(to: root.appendingPathComponent(name))
    }
    let tab = SFTPWorkspaceTab(leftKind: .local, rightKind: .remote)
    let local = tab.left.session.local
    let transfers = tab.right.session.transfers
    local.navigate(to: root)
    try await waitForSFTPRefresh { !local.isBusy }
    let a = try #require(local.entries.first(where: { $0.name == "a.bin" })?.id)
    let b = try #require(local.entries.first(where: { $0.name == "b.bin" })?.id)
    local.selectedEntryIDs = [a]
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let file = root.appendingPathComponent("fixture.bin")
    transfers.enqueue(queuedDownload(file) { _ in
        guard release.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
        return true
    })
    try await waitForSFTPRefresh { transfers.items.first?.phase == .running }
    local.selectedEntryIDs = [b]
    local.filterText = ".bin"
    local.sortDirection = .descending
    release.signal()
    try await waitForSFTPRefresh { transfers.completedCount == 1 && !local.isBusy }
    #expect(local.entries.map(\.name) == ["fixture.bin", "b.bin", "a.bin"])
    #expect(local.selectedEntryIDs == [b])
    #expect(local.filterText == ".bin")
    #expect(local.sortDirection == .descending)

    // Start both reads and change selection on the same actor turn, before either can apply.
    for latest in [Set([a]), Set<String>()] {
        local.reload()
        local.reload(preservingSelection: true)
        try #require(local.isBusy)
        local.selectedEntryIDs = latest
        try await waitForSFTPRefresh { !local.isBusy }
        #expect(local.selectedEntryIDs == latest)
        #expect(local.entries.map(\.name) == ["fixture.bin", "b.bin", "a.bin"])
    }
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

@Test("Keep both reserves names across pending uploads and remote copies")
@MainActor
func sftpRemotePendingNames() throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.bin")
    try Data([0]).write(to: file)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let transfers = SFTPTransferQueue()
    let remote = SFTPBrowserModel(transfers: transfers)
    let payload = SFTPRemoteDragPayload(
        profileID: settings.profileID, remotePath: "/source/fixture.bin", name: "fixture.bin", isDirectory: false
    )
    // Three separate actions target the same directory before any transfer starts.
    remote.upload(localURLs: [file], settings: settings)
    remote.copyRemote(payload: payload, sourceSettings: settings, destinationSettings: settings)
    remote.upload(localURLs: [file], settings: settings)
    remote.upload(localURLs: [file], to: "/other", settings: settings)
    transfers.cancelAll()
    let marker = UpdateLocalization.text(ru: "копия", en: "copy")
    #expect(transfers.items.map(\.destination) == [
        "fixture.bin", "\(settings.host):fixture \(marker).bin", "fixture \(marker) 2.bin", "/other/fixture.bin"
    ])
    remote.upload(localURLs: [file], settings: settings)
    transfers.cancelAll()
    #expect(transfers.items.last?.destination == "fixture.bin")

    transfers.clearFinished()
    transfers.conflictPolicy = .skip
    remote.upload(localURLs: [file, file], settings: settings)
    remote.copyRemote(payload: payload, sourceSettings: settings, destinationSettings: settings)
    remote.upload(localURLs: [file], to: "/other", settings: settings)
    transfers.cancelAll()
    #expect(transfers.items.map(\.destination) == ["fixture.bin", "/other/fixture.bin"])
    let first = try #require(transfers.items.first)
    remote.copyRemote(payload: payload, sourceSettings: settings, destinationSettings: settings)
    defer { transfers.cancelAll() }
    transfers.retry(first.id)
    #expect(transfers.items.first?.phase == .cancelled)
    #expect(transfers.items.first?.errorMessage?.isEmpty == false)
    #expect(transfers.activeCount == 1)
    transfers.retry(transfers.items[1].id) // A different directory is still safe.
    #expect(transfers.items[1].phase == .queued)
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

@Test("SFTP remote conflict checks include filtered files")
@MainActor
func sftpRemoteConflictsRespectListing() throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.bin")
    try Data([0]).write(to: file)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let transfers = SFTPTransferQueue()
    let remote = SFTPBrowserModel(transfers: transfers)
    let listing = ["fixture.bin", "fixture копия.bin", "fixture copy.bin"].map {
        SFTPRemoteEntry(name: $0, isDirectory: false, isSymbolicLink: false, size: 1,
                        permissions: "", owner: "", group: "", modifiedText: "", modificationDate: nil)
    }
    remote.applyListing(listing, at: "/qa")
    remote.filterText = "fixture.bin"
    #expect(remote.entries.map(\.name) == ["fixture.bin"])
    let source = listing[0]
    let payload = SFTPRemoteDragPayload(
        profileID: settings.profileID, remotePath: "/source/fixture.bin", name: source.name, isDirectory: false
    )
    // Cancel each queued transfer before yielding MainActor. No transport runs.
    for action in [
        { remote.upload(localURLs: [file], settings: settings) },
        { remote.copyRemote([source], from: "/source", sourceSettings: settings, destinationSettings: settings) },
        { remote.copyRemote(payload: payload, sourceSettings: settings, destinationSettings: settings) }
    ] {
        action()
        transfers.cancelAll()
        let item = try #require(transfers.items.first)
        #expect(item.phase == .cancelled)
        #expect(item.destination.hasSuffix(" 2.bin"))
        transfers.clearFinished()
    }
    remote.filterText = "no matches"
    #expect(remote.entries.isEmpty)
    transfers.conflictPolicy = .skip
    remote.upload(localURLs: [file], settings: settings)
    remote.copyRemote([source], from: "/source", sourceSettings: settings, destinationSettings: settings)
    remote.copyRemote(payload: payload, sourceSettings: settings, destinationSettings: settings)
    transfers.cancelAll()
    #expect(transfers.items.isEmpty)
    transfers.clearFinished()
    transfers.conflictPolicy = .replace
    remote.upload(localURLs: [file], settings: settings)
    transfers.cancelAll()
    #expect(transfers.items.map(\.destination) == ["/qa/fixture.bin"])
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

@Test("SFTP Keep both uses the current language for local and remote copies", arguments: [
    ("russian", "копия"), ("english", "copy")
])
@MainActor
func sftpKeepBothCopyNames(language: String, suffix: String) throws {
    LocalizationTestLanguageLock.acquire()
    defer { LocalizationTestLanguageLock.release() }
    let key = "SelectiveRemote.applicationLanguage.v1"
    let previous = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(previous, forKey: key) }

    UserDefaults.standard.set(language, forKey: key)
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let expected = ["fixture.bin", "fixture \(suffix).bin", "fixture \(suffix) 2.bin"]
    let original = root.appendingPathComponent("fixture.bin")
    let otherLanguage = root.appendingPathComponent(language == "english" ? "fixture копия.bin" : "fixture copy.bin")
    try Data([99]).write(to: otherLanguage)
    for (index, name) in expected.enumerated() {
        let target = SFTPLocalBrowserModel.availableDestination(
            directory: root, preferredName: "fixture.bin", isDirectory: false
        )
        #expect(target.lastPathComponent == name)
        try Data([UInt8(index)]).write(to: target, options: .withoutOverwriting)
    }
    #expect(try Data(contentsOf: original) == Data([0]))
    #expect(try Data(contentsOf: otherLanguage) == Data([99]))

    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let transfers = SFTPTransferQueue()
    let remote = SFTPBrowserModel(transfers: transfers)
    // Inspect the reserved remote names before yielding MainActor. No transport runs.
    remote.upload(localURLs: [original, original, original], settings: settings)
    transfers.cancelAll()
    #expect(transfers.items.allSatisfy { $0.phase == .cancelled })
    #expect(transfers.items.map(\.destination) == expected)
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

@Test("Pending downloads reserve local destinations until cancellation", arguments: [
    SFTPConflictPolicy.rename, .skip, .replace
])
@MainActor
func sftpLocalPendingDownloads(policy: SFTPConflictPolicy) throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appendingPathComponent("other", isDirectory: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let transfers = SFTPTransferQueue()
    transfers.conflictPolicy = policy
    defer { transfers.cancelAll() }
    let browser = SFTPBrowserModel(transfers: transfers)
    let entry = SFTPRemoteEntry(
        name: "fixture.bin", isDirectory: false, isSymbolicLink: false, size: 1,
        permissions: "", owner: "", group: "", modifiedText: "", modificationDate: nil
    )
    let payload = SFTPRemoteDragPayload(
        profileID: settings.profileID, remotePath: "/other/fixture.bin", name: entry.name, isDirectory: false
    )
    // Keep Copy and drag on one actor turn. No file exists yet and no transport runs.
    browser.download(entry, to: root, settings: settings)
    browser.download(payload: payload, to: root, settings: settings)
    browser.download(entry, to: root, settings: settings)
    browser.download(entry, to: other, settings: settings)
    let marker = UpdateLocalization.text(ru: "копия", en: "copy")
    let names = switch policy {
    case .rename: ["fixture.bin", "fixture \(marker).bin", "fixture \(marker) 2.bin"]
    case .skip: ["fixture.bin"]
    case .replace: ["fixture.bin", "fixture.bin", "fixture.bin"]
    }
    let expected = names.map { root.appendingPathComponent($0).path } + [other.appendingPathComponent(entry.name).path]
    #expect(transfers.items.map(\.destination) == expected)
    transfers.cancelAll()
    browser.download(payload: payload, to: root, settings: settings)
    #expect(transfers.items.filter { !$0.phase.isTerminal }.map(\.destination) == [root.appendingPathComponent(entry.name).path])
    let first = try #require(transfers.items.first)
    transfers.retry(first.id)
    #expect(transfers.items.first?.phase == .cancelled)
    #expect(transfers.items.first?.errorMessage?.isEmpty == false)
    #expect(transfers.activeCount == 1)
    transfers.cancelAll()
    transfers.retry(first.id) // The newer operation may have written a partial file.
    #expect(transfers.items.first?.phase == .cancelled)
    #expect(transfers.activeCount == 0)
}

@Test("Pending download paths respect the destination volume's case sensitivity")
@MainActor
func sftpLocalPendingCase() throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("CaseProbe")
    try Data([0]).write(to: marker)
    let insensitive = FileManager.default.fileExists(atPath: root.appendingPathComponent("caseprobe").path)
    let target = root.appendingPathComponent("case.bin")
    let queue = SFTPTransferQueue()
    defer { queue.cancelAll() }
    queue.enqueue(queuedDownload(target))
    let browser = SFTPBrowserModel(transfers: queue)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let entry = SFTPRemoteEntry(
        name: "CASE.bin", isDirectory: false, isSymbolicLink: false, size: 1,
        permissions: "", owner: "", group: "", modifiedText: "", modificationDate: nil
    )
    queue.conflictPolicy = .skip
    browser.download(entry, to: root, settings: settings)
    #expect(queue.activeCount == (insensitive ? 1 : 2))
    if !insensitive { return }
    queue.conflictPolicy = .rename
    browser.download(entry, to: root, settings: settings)
    #expect(queue.activeCount == 2)
    let last = try #require(queue.items.last)
    #expect(last.destination.lowercased() != target.path.lowercased())
}

@Test("Retry cannot overwrite a completed download that reused the cancelled path")
@MainActor
func sftpRetryPreservesNewerFile() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appendingPathComponent("shared.bin")
    let queue = SFTPTransferQueue()
    let original = queuedDownload(target)
    queue.enqueue(original)
    queue.cancel(original.item.id)
    let replacement = Data("replacement".utf8)
    let newer = queuedDownload(target) { retry in
        // Cancel happened before the first worker turn. This is still a retry,
        // with no authority to resume or replace an item that appeared later.
        guard retry else { throw CocoaError(.fileWriteUnknown) }
        try replacement.write(to: target, options: .withoutOverwriting)
        return false
    }
    queue.enqueue(newer)
    queue.cancel(newer.item.id)
    queue.retry(newer.item.id)
    try await waitForSFTPRefresh { queue.completedCount == 1 }
    queue.retry(original.item.id)
    try await waitForSFTPRefresh { queue.activeCount == 0 }
    #expect(queue.items.map(\.phase) == [.cancelled, .completed])
    #expect(queue.items.first?.errorMessage?.isEmpty == false)
    #expect(try Data(contentsOf: target) == replacement)
}

@Test("Retry after cancelling before start never authorizes remote Replace")
@MainActor
func sftpIntegrityQueuedRetry() async throws {
    let queue = SFTPTransferQueue()
    let request = queuedRemoteWrite(for: UUID())
    let retried = OSAllocatedUnfairLock(initialState: false)
    queue.enqueue(SFTPTransferRequest(
        item: request.item, remoteTarget: request.remoteTarget,
        operation: { retry, _ in retried.withLock { $0 = retry } },
        progressProbe: { nil }, completion: {}
    ))
    queue.cancel(request.item.id)
    queue.retry(request.item.id)
    try await waitForSFTPRefresh { queue.completedCount == 1 }
    #expect(retried.withLock { $0 })
}

@Test("Two uploads in the same queue cannot both replace the same listed file")
@MainActor
func sftpIntegritySamePanel() async throws {
    let queue = SFTPTransferQueue()
    let profile = UUID()
    queue.conflictPolicy = .replace
    queue.enqueue(queuedRemoteWrite(for: profile))
    queue.enqueue(queuedRemoteWrite(for: profile, in: "/qa/./"))
    try await waitForSFTPRefresh { queue.activeCount == 0 }
    #expect(queue.items.map(\.phase) == [.completed, .failed])
    #expect(queue.items.last?.errorMessage?.isEmpty == false)
}

@Test("Retry cannot send data using settings from a disconnected or rebound panel", arguments: [true, false])
@MainActor
func sftpIntegrityRetiredSession(disconnect: Bool) async throws {
    let session = SFTPBrowserSession()
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "first.example.invalid"
    profile.username = "test"
    session.settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let unit = queuedRemoteWrite(for: profile.id)
    let queue = session.transfers
    queue.enqueue(unit)
    queue.cancel(unit.item.id)
    if disconnect { session.disconnect() }
    profile.host = "second.example.invalid"
    session.settings = try SSHConnectionSettings(profile: profile, identity: nil)
    queue.retry(unit.item.id)
    try await waitForSFTPRefresh { queue.activeCount == 0 }
    #expect(queue.items.first?.phase == .cancelled)
    #expect(queue.items.first?.errorMessage?.isEmpty == false)
}

@Test("A delayed drop is discarded when either pane reconnects", arguments: [true, false])
@MainActor
func sftpIntegrityDelayedDrop(changeSource: Bool) throws {
    let source = SFTPBrowserSession()
    let destination = SFTPBrowserSession()
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "drop.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    source.settings = settings
    destination.settings = settings
    let deliveries = OSAllocatedUnfairLock(initialState: [String]())
    let handler = SFTPMainActorValueHandler<String>(session: destination, source: source) { value in
        deliveries.withLock { $0.append(value) }
    }
    handler.call("before")
    let changed = changeSource ? source : destination
    changed.disconnect()
    changed.settings = settings
    handler.call("late")
    #expect(deliveries.withLock { $0 } == ["before"])
}

@Test("Ending the source session retires its bridge but not unrelated transfers")
@MainActor
func sftpIntegrityRetiredBridge() async throws {
    let source = SFTPTransferQueue()
    let target = SFTPTransferQueue()
    var bridge = queuedRemoteWrite(for: UUID())
    bridge.sourceSessionID = source.sessionID
    target.enqueue(bridge)
    target.enqueue(queuedRemoteWrite(for: UUID()))
    source.endSession()
    target.retry(bridge.item.id)
    try await waitForSFTPRefresh { target.activeCount == 0 }
    #expect(target.items.map(\.phase) == [.cancelled, .completed])
    #expect(target.items.first?.errorMessage?.isEmpty == false)
}

@Test("A completed remote write keeps its name until the refreshed listing arrives")
@MainActor
func sftpCompletedRemoteBeforeListing() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.bin")
    try Data([1]).write(to: file)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let queue = SFTPTransferQueue()
    let remote = SFTPBrowserModel(transfers: queue)
    remote.applyListing([], at: "/qa")
    let stale = remote.unlistedNames(for: settings.profileID, in: "/qa")
    // Finish the first transfer on the real worker, withholding the new listing.
    queue.enqueue(SFTPTransferRequest(
        item: SFTPTransferItem(
            id: UUID(), direction: .upload, name: "fixture.bin",
            source: "/a/fixture.bin", destination: "/qa/fixture.bin", totalBytes: 1,
            createdAt: Date(), phase: .queued, transferredBytes: 0, bytesPerSecond: 0
        ),
        remoteTarget: (settings.profileID, "/qa", "fixture.bin"),
        operation: { _, _ in }, progressProbe: { nil }, completion: {}
    ))
    try await waitForSFTPRefresh { queue.completedCount == 1 }
    // Enqueue B through the same model as Copy, cancelling before any transport starts.
    defer { queue.cancelAll() }
    queue.conflictPolicy = .skip
    remote.upload(localURLs: [file], settings: settings)
    #expect(queue.activeCount == 0)
    queue.cancelAll()
    queue.clearFinished()
    queue.conflictPolicy = .rename
    remote.upload(localURLs: [file], settings: settings)
    let marker = UpdateLocalization.text(ru: "копия", en: "copy")
    #expect(queue.items.map(\.destination) == ["/qa/fixture \(marker).bin"])
    queue.cancelAll()
    queue.clearFinished()

    // A response started before the write cannot release its reservation.
    remote.applyListing([], at: "/qa", after: stale)
    queue.conflictPolicy = .skip
    let payload = SFTPRemoteDragPayload(
        profileID: settings.profileID, remotePath: "/from/fixture.bin", name: "fixture.bin", isDirectory: false
    )
    remote.copyRemote(payload: payload, sourceSettings: settings, destinationSettings: settings)
    #expect(queue.items.isEmpty)
    #expect(remote.unlistedNames(for: UUID(), in: "/qa").isEmpty)
    #expect(remote.unlistedNames(for: settings.profileID, in: "/other").isEmpty)
    queue.conflictPolicy = .replace
    remote.upload(localURLs: [file], settings: settings)
    #expect(queue.items.map(\.destination) == ["/qa/fixture.bin"])
    queue.cancelAll()
    queue.clearFinished()

    // A fresh listing after deletion makes the exact name available once more.
    let recent = remote.unlistedNames(for: settings.profileID, in: "/qa")
    #expect(recent.count == 1)
    remote.applyListing([], at: "/qa", after: recent)
    queue.conflictPolicy = .skip
    remote.upload(localURLs: [file], settings: settings)
    #expect(queue.items.map(\.destination) == ["/qa/fixture.bin"])
}

private func queuedRemoteWrite(for profileID: UUID, in directory: String = "/qa") -> SFTPTransferRequest {
    SFTPTransferRequest(
        item: SFTPTransferItem(
            id: UUID(), direction: .upload, name: "fixture.bin",
            source: "/a/fixture.bin", destination: SFTPService.joinedRemotePath(directory, "fixture.bin"), totalBytes: 1,
            createdAt: Date(), phase: .queued, transferredBytes: 0, bytesPerSecond: 0
        ),
        remoteTarget: (profileID, directory, "fixture.bin"),
        operation: { _, _ in }, progressProbe: { nil }, completion: {}
    )
}

@Test("Closing a pane during commit still invalidates peer listings without completing in the old pane")
@MainActor
func sftpTwoQueuesRemoteClosingDuringCommit() async throws {
    let profile = UUID()
    let queue = SFTPTransferQueue()
    queue.remoteProfileID = profile
    let peer = SFTPBrowserSession()
    peer.transfers.remoteProfileID = profile
    let request = queuedRemoteWrite(for: profile)
    let committing = OSAllocatedUnfairLock(initialState: false)
    let finish = DispatchSemaphore(value: 0)
    defer { finish.signal() }
    queue.enqueue(SFTPTransferRequest(
        item: request.item, remoteTarget: request.remoteTarget,
        operation: { _, control in
            try control.beginCommit()
            committing.withLock { $0 = true }
            guard finish.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
        }, progressProbe: { nil }, completion: { Issue.record("Retired pane received a completion") }
    ))
    try await waitForSFTPRefresh { committing.withLock { $0 } }
    queue.endSession()
    queue.remoteProfileID = nil
    finish.signal()
    try await waitForSFTPRefresh { queue.completedCount == 1 }
    let writes = peer.remote.unlistedNames(for: profile, in: "/qa")
    #expect(writes[request.item.id] == "fixture.bin")
    peer.remote.applyListing([], at: "/qa", after: writes)
    #expect(peer.remote.unlistedNames(for: profile, in: "/qa").isEmpty)
}

@Test("Two tabs keep remote names reserved until each pane refreshes")
@MainActor
func sftpTwoQueuesRemote() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.bin")
    try Data([1]).write(to: file)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let workspace = SFTPWorkspaceModel()
    let a = workspace.selectedTab.right
    let b = try #require(workspace.addTab()).right
    for pane in [a,b] {
        pane.beginRemote(connection: .savedProfile(profile.id), title: "QA")
        pane.session.settings = settings
        pane.session.remote.applyListing([], at: "/qa")
    }
    let first = a.session.transfers
    let second = b.session.transfers
    try #require(first !== second)
    defer { first.cancelAll(); second.cancelAll() }
    let marker = UpdateLocalization.text(ru: "копия", en: "copy")
    func checkConflict() {
        second.conflictPolicy = .skip
        b.session.remote.upload(localURLs: [file], settings: settings)
        #expect(second.activeCount == 0)
        second.cancelAll()
        second.clearFinished()
        second.conflictPolicy = .rename
        b.session.remote.upload(localURLs: [file], settings: settings)
        #expect(second.items.map(\.destination) == ["/qa/fixture \(marker).bin"])
        second.cancelAll()
        second.clearFinished()
    }
    first.enqueue(queuedRemoteWrite(for: profile.id))
    checkConflict()
    try await waitForSFTPRefresh { first.completedCount == 1 }
    first.clearFinished()
    let writes = a.session.remote.unlistedNames(for: profile.id, in: "/qa")
    a.session.remote.applyListing([], at: "/qa", after: writes)
    checkConflict()
    let peerWrites = b.session.remote.unlistedNames(for: profile.id, in: "/qa")
    b.session.remote.applyListing([], at: "/qa", after: peerWrites)
    second.conflictPolicy = .skip
    b.session.remote.upload(localURLs: [file], settings: settings)
    #expect(second.items.map(\.destination) == ["/qa/fixture.bin"])
}

@Test("Retry cannot reuse a remote path completed and cleared by a second queue")
@MainActor
func sftpTwoQueuesRemoteRetry() async throws {
    let first = SFTPTransferQueue()
    let second = SFTPTransferQueue()
    defer { first.cancelAll(); second.cancelAll() }
    let profileID = UUID()
    let original = queuedRemoteWrite(for: profileID)
    first.enqueue(original)
    first.cancel(original.item.id)
    second.enqueue(queuedRemoteWrite(for: profileID))
    try await waitForSFTPRefresh { second.completedCount == 1 }
    second.clearFinished()
    first.retry(original.item.id)
    #expect(first.items.first?.phase == .cancelled)
    #expect(first.items.first?.errorMessage?.isEmpty == false)
}

@Test("Two queues reserve local paths and reject a stale retry after clearing the replacement")
@MainActor
func sftpTwoQueuesLocal() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let first = SFTPTransferQueue()
    let second = SFTPTransferQueue()
    defer { first.cancelAll(); second.cancelAll() }
    let target = root.appendingPathComponent("fixture.bin")
    let original = queuedDownload(target)
    first.enqueue(original)
    let remote = SFTPBrowserModel(transfers: second)
    let payload = SFTPRemoteDragPayload(
        profileID: profile.id, remotePath: "/other/fixture.bin", name: "fixture.bin", isDirectory: false
    )
    second.conflictPolicy = .skip
    remote.download(payload: payload, to: root, settings: settings)
    #expect(second.activeCount == 0)
    second.cancelAll()
    second.clearFinished()
    second.conflictPolicy = .rename
    remote.download(payload: payload, to: root, settings: settings)
    #expect(second.items.first?.destination != target.path)
    second.cancelAll()
    second.clearFinished()
    first.cancel(original.item.id)
    let replacement = Data("new".utf8)
    second.enqueue(queuedDownload(target) { _ in
        try replacement.write(to: target, options: .withoutOverwriting)
        return false
    })
    try await waitForSFTPRefresh { second.completedCount == 1 }
    second.clearFinished()
    first.retry(original.item.id)
    try await waitForSFTPRefresh { first.activeCount == 0 }
    #expect(first.items.first?.phase == .cancelled)
    #expect(try Data(contentsOf: target) == replacement)
}

@Test("Replace in a second tab cannot race an already queued retry")
@MainActor
func sftpTwoQueuesReplaceDuringRetry() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("retry.bin")
    let first = SFTPTransferQueue()
    let second = SFTPTransferQueue()
    defer { first.cancelAll(); second.cancelAll() }
    second.conflictPolicy = .replace
    let profileID = UUID()
    let original = queuedDownload(path)
    let upload = queuedRemoteWrite(for: profileID)
    for request in [original, upload] {
        first.enqueue(request)
        first.cancel(request.item.id)
        first.retry(request.item.id)
    }
    try #require(first.activeCount == 2)
    let blocked = queuedDownload(path)
    second.enqueue(blocked)
    second.enqueue(queuedRemoteWrite(for: profileID))
    #expect(second.activeCount == 0)
    #expect(second.items.count == 2)
    #expect(second.items.allSatisfy { $0.phase == .failed && $0.errorMessage != nil })
    try await waitForSFTPRefresh { first.completedCount == 2 }
    second.retry(blocked.item.id)
    #expect(second.activeCount == 0)
    second.clearFinished()
    // A deliberate new Replace is still allowed once the original writer has stopped.
    second.enqueue(queuedDownload(path))
    second.enqueue(queuedRemoteWrite(for: profileID))
    try await waitForSFTPRefresh { second.completedCount == 2 }
}

@Test("SFTP aliases protect pending and completed uploads without changing transfer paths")
@MainActor
func sftpRemoteDirectoryAliases() async throws {
    let root = try temporarySFTPFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.bin")
    try Data([1]).write(to: file)
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "sftp.example.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    let a = SFTPBrowserSession()
    let b = SFTPBrowserSession()
    a.settings = settings
    b.settings = settings
    a.remote.applyListing([], at: "/qa")
    b.remote.applyListing([], at: "/qa/")
    let queue = b.transfers
    defer { a.transfers.cancelAll(); queue.cancelAll() }
    let marker = UpdateLocalization.text(ru: "копия", en: "copy")
    // Cancel each real request on this actor before yielding. Only the fake writer runs.
    func checkConflicts() {
        queue.conflictPolicy = .skip
        b.remote.upload(localURLs: [file], settings: settings)
        #expect(queue.items.isEmpty)
        queue.cancelAll()
        queue.clearFinished()
        queue.conflictPolicy = .rename
        b.remote.upload(localURLs: [file], to: "/./qa//", settings: settings)
        #expect(queue.items.map(\.destination) == ["/./qa//fixture \(marker).bin"])
        queue.cancelAll()
        queue.clearFinished()
    }
    let stale = b.remote.unlistedNames(for: profile.id, in: "/qa/")
    a.transfers.enqueue(queuedRemoteWrite(for: profile.id))
    checkConflicts()
    try await waitForSFTPRefresh { a.transfers.completedCount == 1 }
    a.transfers.clearFinished()
    b.remote.applyListing([], at: "/qa/", after: stale)
    checkConflicts()
    let writes = b.remote.unlistedNames(for: profile.id, in: "/qa/./")
    #expect(writes.count == 1)
    b.remote.applyListing([], at: "/other", after: b.remote.unlistedNames(for: profile.id, in: "/other"))
    #expect(b.remote.unlistedNames(for: profile.id, in: "/qa").count == 1)
    b.remote.applyListing([], at: "/qa/./", after: writes)
    queue.conflictPolicy = .skip
    b.remote.upload(localURLs: [file], settings: settings)
    #expect(queue.items.map(\.destination) == ["/qa/./fixture.bin"])
    queue.cancelAll()
    queue.clearFinished()
    let entry = SFTPRemoteEntry(
        name: "fixture.bin", isDirectory: false, isSymbolicLink: false, size: 1,
        permissions: "", owner: "", group: "", modifiedText: "", modificationDate: nil
    )
    b.remote.applyListing([entry], at: "/qa/./")
    b.remote.filterText = "hidden"
    b.remote.copyRemote([entry], from: "/source", sourceSettings: settings, destinationSettings: settings, to: "/qa")
    #expect(queue.items.isEmpty)
    #expect(b.remote.currentPath == "/qa/./")
}

@Test("A conflicting upload in an equivalent directory blocks Replace and stale Retry")
@MainActor
func sftpRemoteDirectoryRetry() async throws {
    let first = SFTPTransferQueue()
    let second = SFTPTransferQueue()
    defer { first.cancelAll(); second.cancelAll() }
    let profile = UUID()
    let original = queuedRemoteWrite(for: profile, in: "/qa/")
    first.enqueue(original)
    second.conflictPolicy = .replace
    second.enqueue(queuedRemoteWrite(for: profile))
    #expect(second.items.first?.phase == .failed)
    second.cancelAll()
    second.clearFinished()
    first.cancel(original.item.id)
    second.enqueue(queuedRemoteWrite(for: profile, in: "/qa//."))
    try await waitForSFTPRefresh { second.completedCount == 1 }
    second.clearFinished()
    first.retry(original.item.id)
    #expect(first.items.first?.phase == .cancelled)
    #expect(first.items.first?.errorMessage?.isEmpty == false)
}

@Test("Remote name reservations retain profile, case, root and parent boundaries")
@MainActor
func sftpRemoteDirectoryBoundaries() {
    let queue = SFTPTransferQueue()
    defer { queue.cancelAll() }
    let id = UUID()
    queue.enqueue(queuedRemoteWrite(for: id, in: "/qa"))
    #expect(queue.pendingRemoteNames(for: id, in: "/./qa//") == ["fixture.bin"])
    #expect(queue.pendingRemoteNames(for: UUID(), in: "/qa/").isEmpty)
    for different in ["qa", "./qa/", "/QA", "/qa ", "/link/../qa", "/qa/child"] {
        #expect(queue.pendingRemoteNames(for: id, in: different).isEmpty)
    }
    queue.enqueue(queuedRemoteWrite(for: id, in: "."))
    #expect(queue.pendingRemoteNames(for: id, in: ".//./") == ["fixture.bin"])
    #expect(queue.pendingRemoteNames(for: id, in: "/").isEmpty)
    queue.enqueue(queuedRemoteWrite(for: id, in: "/"))
    #expect(queue.pendingRemoteNames(for: id, in: "/./") == ["fixture.bin"])
}
