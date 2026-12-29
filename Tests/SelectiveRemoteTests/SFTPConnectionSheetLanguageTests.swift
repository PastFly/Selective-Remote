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
