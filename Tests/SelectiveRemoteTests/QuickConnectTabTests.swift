import Foundation
import Testing
@testable import SelectiveRemote

@Test("Quick Connect keeps the requested tab on a profile change and preserves the previous host")
func quickConnectExplicitTabSurvivesSelection() throws {
    let suite = "QuickConnectTabs-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = UUID(), b = UUID()
    var tabs = ProfileTabHistory()
    tabs.restore(a, type: .ssh, defaults: defaults)
    tabs.select(.terminal, for: b, defaults: defaults)
    // Explicit action, then SwiftUI's profile change, as in the live A/B regression.
    tabs.select(.sftp, for: b, defaults: defaults)
    let firstRequest = tabs.sftpSelectionID
    tabs.restore(b, type: .ssh, defaults: defaults)
    #expect(tabs[b] == .sftp)
    #expect(tabs.sftpSelectionID == firstRequest)
    tabs.select(.sftp, for: b, defaults: defaults)
    #expect(tabs.sftpSelectionID != firstRequest)
    #expect(tabs[a] == .general)
    tabs.select(.terminal, for: a, defaults: defaults)
    tabs.restore(a, type: .ssh, defaults: defaults)
    #expect(tabs[a] == .terminal)
    #expect(tabs[b] == .sftp)
    // Plain selection and a new process both restore per-profile values.
    tabs.restore(b, type: .ssh, defaults: defaults)
    #expect(tabs[b] == .sftp)
    var fresh = ProfileTabHistory()
    fresh.restore(a, type: .ssh, defaults: defaults)
    fresh.restore(b, type: .ssh, defaults: defaults)
    #expect(fresh[a] == .terminal)
    #expect(fresh[b] == .sftp)
    fresh.select(.terminal, for: b, defaults: defaults)
    #expect(fresh[b] == .terminal)
    #expect(defaults.string(forKey: "SelectiveRemote.profile.lastTab.v1.\(b.uuidString)") == "Терминал")
}

@Test("A saved tab must be supported by the destination connection type")
func quickConnectStaleProfileTab() throws {
    let suite = "QuickConnectTabs-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    var tabs = ProfileTabHistory()
    tabs.select(.sftp, for: id, defaults: defaults)
    tabs.restore(id, type: .rdp, defaults: defaults)
    #expect(tabs[id] == .general)
    var reopened = ProfileTabHistory()
    reopened.restore(id, type: .ssh, defaults: defaults)
    #expect(reopened[id] == .general)
    tabs.select(.forwarding, for: id, defaults: defaults)
    tabs.restore(id, type: .serial, defaults: defaults)
    #expect(tabs[id] == .general)
    #expect(QuickConnectAction.terminal.isSupported(by: .serial))
    #expect(!QuickConnectAction.sftp.isSupported(by: .telnet))
    #expect(!QuickConnectAction.connect.isSupported(by: .ssh))
    #expect(!QuickConnectAction.terminal.isSupported(by: .rdp))
    #expect(QuickConnectAction.connect.isSupported(by: .rdp))
}
