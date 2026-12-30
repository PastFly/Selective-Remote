import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

@Test("SFTP file rows and transfers follow the app language, including empty files")
func sftpTransferLocalizedSizes() {
    let local = SFTPLocalEntry(
        url: URL(fileURLWithPath: "/fixture.bin"), isDirectory: false, isSymbolicLink: false, size: 0,
        permissions: "-rw-------", mode: 0o600, owner: "test", group: "test",
        ownerID: nil, groupID: nil, modificationDate: nil
    )
    let remote = SFTPRemoteEntry(
        name: "fixture.bin", isDirectory: false, isSymbolicLink: false, size: 0,
        permissions: "-rw-------", owner: "test", group: "test", modifiedText: "", modificationDate: nil
    )
    let transfer = SFTPTransferItem(
        id: UUID(), direction: .download, name: remote.name, source: remote.name,
        destination: local.url.path, totalBytes: 999, createdAt: Date(), phase: .running,
        transferredBytes: 0, bytesPerSecond: 2, errorMessage: nil
    )
    for language in [AppLanguage.english, .russian, .english] {
        let zero = language == .english ? "0 bytes" : "0 байт"
        #expect(local.sizeText(language: language) == zero)
        #expect(remote.sizeText(language: language) == zero)
        let expectedProgress = language == .english ? "0 bytes of 999 bytes" : "0 байт из 999 байт"
        #expect(transfer.progressText(language: language) == expectedProgress)
        #expect(transfer.speedText(language: language) == (language == .english ? "2 bytes/s" : "2 байта/с"))
    }
}

@Test("SFTP conflict policies have a distinct action in each language")
func sftpTransferLocalizedPolicies() {
    let policies = SFTPConflictPolicy.allCases
    #expect(policies.map { $0.title(language: .english) } == ["Keep both", "Replace", "Skip"])
    #expect(policies.map { $0.title(language: .russian) } == ["Сохранить оба", "Заменять", "Пропускать"])
}

@MainActor
@Test("The visible SFTP conflict picker updates in place without changing its selection")
func sftpTransferLocalizedPicker() async throws {
    let suite = "SFTPPickerFixture-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let language = AppLanguageStore(defaults: defaults)
    let queue = SFTPTransferQueue()
    for scheme in [ColorScheme.light, .dark] {
        language.selection = .english
        let view = SFTPConflictPolicyPicker(language: language, selection: Binding(
            get: { queue.conflictPolicy },
            set: { queue.conflictPolicy = $0 }
        ))
        .frame(width: 200, height: 52)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 52)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        var snapshots = [Data]()
        for selection in [AppLanguage.english, .russian] {
            language.selection = selection
            await Task.yield()
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            snapshots.append(png)
            #expect(queue.conflictPolicy == .rename)
            if let folder = ProcessInfo.processInfo.environment["SFTP_PICKER_FIXTURE_OUTPUT"] {
                let file = "\(selection.usesEnglish ? "en" : "ru")-\(scheme == .dark ? "dark" : "light").png"
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file), options: .withoutOverwriting)
            }
        }
        #expect(snapshots[0] != snapshots[1])
    }
}

@Test("SFTP progress ignores counts, speeds and remaining times outside their display range")
func sftpProgressRange() {
    let largest = Int64.max / 1024 * 1024
    #expect(SFTPTransferItem.combinedBytes(1023, largest) == Int64.max)
    #expect(SFTPTransferItem.combinedBytes(1024, largest) == nil)
    #expect(SFTPTransferItem.combinedBytes(42, -1) == nil)
    #expect(SFTPTransferItem.combinedBytes(42, 58) == 100)
    var transfer = SFTPTransferItem(
        id: UUID(), direction: .serverToServer, name: "folder", source: "a",
        destination: "b", totalBytes: Int64.max - 1, createdAt: Date(), phase: .running,
        transferredBytes: 1, bytesPerSecond: 0.5, errorMessage: nil
    )
    #expect(transfer.etaText == nil)
    transfer.bytesPerSecond = Double(largest) / 0.5
    #expect(transfer.speedText(language: .english) == nil)
    transfer.bytesPerSecond = 2048
    #expect(transfer.speedText(language: .english) != nil)
    #expect(transfer.etaText != nil)
}
