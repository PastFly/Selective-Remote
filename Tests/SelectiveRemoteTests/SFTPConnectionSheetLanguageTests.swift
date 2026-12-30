import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SelectiveRemote

@MainActor
@Test("SFTP, terminal and tunnel sheets keep their actions and help localizable")
func sftpConnectionSheetLanguage() throws {
    let server = TerminalTabConnection.custom(host: "fixture.invalid", username: "tester")
    let sheet = TerminalConnectionEditor(
        profiles: [], initialConnection: server,
        actionTitle: "Подключить SFTP",
        customAuthenticationMessage: "Пароль временного сервера используется только для этой панели и удаляется после подключения.",
        onSave: { _, _, _ in Issue.record("Rendering must not connect") }
    )
    // Text(String) is verbatim. A localized Text must retain the key so the
    // sheet can follow SwiftUI's current locale, including a live change.
    #expect(Text(sheet.actionTitle) == Text("Подключить SFTP"))
    let help = try #require(sheet.customAuthenticationMessage)
    #expect(Text(help) == Text("Пароль временного сервера используется только для этой панели и удаляется после подключения."))

    let terminal = TerminalConnectionEditor(profiles: [], initialConnection: server) { _, _, _ in }
    #expect(Text(terminal.actionTitle) == Text("Подключить"))
    #expect(terminal.customAuthenticationMessage == nil)
    let tunnel = TerminalConnectionEditor(
        profiles: [], initialConnection: server,
        allowsInteractivePassword: false, allowsTemporaryPassword: false,
        actionTitle: "Сохранить",
        customAuthenticationMessage: "Для ручного SSH-сервера пароль можно сохранить в Keychain в инспекторе туннеля.",
        onSave: { _, _, _ in }
    )
    #expect(Text(tunnel.actionTitle) == Text("Сохранить"))
    let tunnelHelp = try #require(tunnel.customAuthenticationMessage)
    #expect(Text(tunnelHelp) == Text("Для ручного SSH-сервера пароль можно сохранить в Keychain в инспекторе туннеля."))

    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let url = root.appendingPathComponent("Resources/en.lproj/Localizable.strings")
    let english = try #require(
        PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String]
    )
    #expect(english["Подключить SFTP"] == "Connect SFTP")
    #expect(english["Подключить"] == "Connect")
    #expect(english["Сохранить"] == "Save")
    #expect(english["Пароль временного сервера используется только для этой панели и удаляется после подключения."]
        == "The temporary server password is used only for this pane and is removed after connection.")
}

#if DEBUG
@MainActor
@Test("Other Server uses the app language even in a differently localized sheet and preserves edits")
func sftpConnectionSheetRuntimeLanguage() throws {
    let suite = "ConnectionSheetFixture-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let language = AppLanguageStore(defaults: defaults)
    language.selection = .russian

    func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    for outer in ["en", "ru"] {
        let editor = TerminalConnectionEditor(
            profiles: [], initialConnection: .custom(host: "fixture.invalid", username: "tester"),
            actionTitle: "Подключить SFTP", heading: "Подключение SFTP", language: language,
            onSave: { _, _, _ in Issue.record("Changing the language must not connect") }
        )
        let host = NSHostingView(rootView: editor.environment(\.locale, Locale(identifier: outer)))
        host.frame = CGRect(x: 0, y: 0, width: 560, height: 640)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        func titleLocale() -> String? {
            descendants(host).compactMap { $0.identifier?.rawValue }.first { $0.hasPrefix("connection.locale.") }
        }
        #expect(titleLocale() == "connection.locale." + language.locale.identifier)
        let field = try #require(descendants(host).compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "fixture.invalid" })
        field.stringValue = "draft.invalid"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        language.selection = outer == "en" ? .english : .russian
        host.layoutSubtreeIfNeeded()
        #expect(titleLocale() == "connection.locale." + language.locale.identifier)
        #expect(descendants(host).contains { ($0 as? NSTextField)?.stringValue == "draft.invalid" })
    }
}
#endif
