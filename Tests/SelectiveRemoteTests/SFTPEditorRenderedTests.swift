import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

@MainActor
@Test("The SFTP editor keeps a visible draft after failure in both languages and appearances")
func sftpEditorRenderedDraft() async throws {
    let name = "notes.txt"
    let contents = "Workset notes\n\nKeep this draft open."
    let entry = SFTPRemoteEntry(
        name: name, isDirectory: false, isSymbolicLink: false, size: Int64(contents.utf8.count),
        permissions: "-rw-------", owner: "test", group: "test", modifiedText: "", modificationDate: nil
    )
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "fixture.invalid"
    profile.username = "test"
    let settings = try SSHConnectionSettings(profile: profile, identity: nil)
    for english in [false, true] {
        let suite = "SFTPEditorFixture-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let language = AppLanguageStore(defaults: defaults)
        language.selection = english ? .english : .russian
        let session = SFTPBrowserSession()
        session.settings = settings
        let model = session.remote
        let document = SFTPRemoteTextDocument(sessionID: session.transfers.sessionID, profileID: profile.id,
                                              remotePath: "/example/\(name)", original: entry, text: contents)
        model.editorDocument = document
        let message = english
            ? "The remote file changed. Copy your draft and reopen the file to compare changes."
            : "Файл изменился на сервере. Скопируйте черновик и откройте файл заново, чтобы сравнить изменения."
        model.save(document, text: contents, settings: settings) { _, _, _, _ in
            throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while model.editorSaveID != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.editorMessage == message && model.editorDocument == document)
        for scheme in [ColorScheme.light, .dark] {
            let view = SFTPRemoteEditorView(document: document, model: model, language: language) { _ in }
                .frame(width: 880, height: 620)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 880, height: 620)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= 880 && bitmap.pixelsHigh >= 620)
            if let folder = ProcessInfo.processInfo.environment["SFTP_EDITOR_FIXTURE_OUTPUT"] {
                let file = "\(english ? "en" : "ru")-\(scheme == .dark ? "dark" : "light").png"
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file), options: .withoutOverwriting)
            }
        }
    }
}
