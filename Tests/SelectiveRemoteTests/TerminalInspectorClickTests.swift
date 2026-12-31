import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

@MainActor
@Test("An inspector double-click executes once without leaving a command for the next Return")
func terminalInspectorClickActions() throws {
    let domain = "InspectorClicks-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = TerminalCommandHistoryStore(defaults: defaults)
    let profile = UUID()
    store.isEnabled = true
    try #require(store.record(command: "status", profileID: profile))
    try #require(store.saveTemplate(
        id: nil, title: "Status", command: "status", category: "Test",
        profileID: TerminalCommandHistoryStore.globalSnippetLibraryID, targetProfileIDs: []
    ))
    var actions = [String]()
    func inspector(
        _ mode: TerminalWorkspaceInspectorMode, running: Bool, pane: UUID? = nil,
        owner: UUID? = nil, language: String = "en", activity: ControlActiveState = .key
    ) -> some View {
        TerminalWorkspaceInspector(
            store: store, mode: mode, profileID: owner ?? profile, paneID: pane ?? profile, terminalTitle: "Test",
            sessionIsRunning: running, remoteContext: .empty, selectMode: { _ in },
            refreshRemoteContext: {}, close: {},
            insert: { actions.append("insert \($0)") },
            runHere: { actions.append("run \($0)") },
            runOnTargets: { _ in actions.append("unexpected"); return .noTargets },
            openSnippetLibrary: {}
        )
        .frame(width: 380, height: 550)
        .environment(\.locale, Locale(identifier: language))
        .environment(\.controlActiveState, activity)
    }
    let host = NSHostingView(rootView: inspector(.snippets, running: true))
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 380, height: 550),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    // Only the test window receives these events. There is no running shell.
    func click(_ count: Int, y: CGFloat, beforeRecognition: () -> Void = {}) throws {
        actions.removeAll()
        for click in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: .init(x: 60, y: 550 - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: click, clickCount: click, pressure: 1
                ))
                window.sendEvent(event)
            }
        }
        beforeRecognition()
        RunLoop.current.run(until: Date().addingTimeInterval(NSEvent.doubleClickInterval + 0.12))
    }
    for mode in [TerminalWorkspaceInspectorMode.snippets, .history] {
        host.rootView = inspector(mode, running: true)
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let y: CGFloat = mode == .snippets ? 205 : 215
        try click(1, y: y)
        #expect(actions == ["insert status"])
        try click(2, y: y)
        #expect(actions == ["run status"])
        try click(1, y: y) {
            // Switching panes should cancel the unresolved click, even on the same profile.
            host.rootView = inspector(mode, running: true, pane: UUID())
            window.layoutIfNeeded()
        }
        #expect(actions.isEmpty)
        host.rootView = inspector(mode, running: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        try click(2, y: y)
        #expect(actions.isEmpty)
    }
    // Keep the same snippet ID and pane. Only its recipient or UI context changes.
    for change in ["profile", "language", "window", "disconnect"] {
        host.rootView = inspector(.snippets, running: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        try click(1, y: 205) {
            host.rootView = inspector(
                .snippets, running: change != "disconnect",
                owner: change == "profile" ? UUID() : nil,
                language: change == "language" ? "ru" : "en",
                activity: change == "window" ? .inactive : .key
            )
            window.layoutIfNeeded()
        }
        #expect(actions.isEmpty, "Pending click survived \(change)")
    }
    // A line break sent to a PTY can submit the preceding line even without a final Return.
    let script = "status\nstatus"
    let template = try #require(store.templates().first)
    try #require(store.saveTemplate(
        id: template.id, title: "Status", command: script, category: "Test",
        profileID: TerminalCommandHistoryStore.globalSnippetLibraryID, targetProfileIDs: []
    ))
    host.rootView = inspector(.snippets, running: true)
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    try click(1, y: 205)
    #expect(actions.isEmpty)
    try click(2, y: 205)
    #expect(actions == ["run \(script)"])

    // Match the default New Snippet form when the only snippet has no group.
    try #require(store.saveTemplate(
        id: template.id, title: "Probe", command: "status", category: "",
        groupID: TerminalCommandTemplate.legacyUnassignedGroupID,
        profileID: TerminalCommandHistoryStore.globalSnippetLibraryID, targets: [.sshProfile(profile)]
    ))
    for language in ["en", "ru"] {
        host.rootView = inspector(.snippets, running: true, language: language)
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        try click(1, y: 205)
        #expect(actions == ["insert status"])
        try click(2, y: 205)
        #expect(actions == ["run status"])
    }
}
