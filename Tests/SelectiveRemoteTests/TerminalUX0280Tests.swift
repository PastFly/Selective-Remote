import Foundation
import Testing
@testable import SelectiveRemote

@Test("Legacy snippet targets migrate to typed SSH targets")
func legacySnippetTargetsMigrate() throws {
    let profileID = UUID()
    let json = """
    {"id":"\(UUID().uuidString)","profileID":"\(profileID.uuidString)","title":"Legacy","command":"pwd","category":"Ops","groupID":"\(UUID().uuidString)","targetProfileIDs":["\(profileID.uuidString)"],"updatedAt":0}
    """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    let snippet = try decoder.decode(TerminalCommandTemplate.self, from: Data(json.utf8))
    #expect(snippet.targets == [.sshProfile(profileID)])
    #expect(!snippet.includesLocalTerminal)
}

@Test("Typed local terminal target survives persistence")
@MainActor func localTerminalTargetRoundTrip() throws {
    let snippet = TerminalCommandTemplate(
        id: UUID(),
        profileID: TerminalCommandHistoryStore.globalSnippetLibraryID,
        title: "Local",
        command: "pwd",
        category: "",
        groupID: TerminalCommandTemplate.legacyUnassignedGroupID,
        targets: [.localTerminal],
        updatedAt: Date(timeIntervalSince1970: 1)
    )
    let restored = try JSONDecoder().decode(
        TerminalCommandTemplate.self,
        from: JSONEncoder().encode(snippet)
    )
    #expect(restored.targets == [.localTerminal])
    #expect(restored.targetProfileIDs.isEmpty)
}

@Test("New snippets may remain ungrouped and preserve a local target")
@MainActor func ungroupedSnippetPersistence() throws {
    let suite = "TerminalUX0280Tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = TerminalCommandHistoryStore(defaults: defaults)

    #expect(store.saveTemplate(
        id: nil,
        title: "Local",
        command: "pwd",
        category: "",
        groupID: TerminalCommandTemplate.legacyUnassignedGroupID,
        profileID: TerminalCommandHistoryStore.globalSnippetLibraryID,
        targets: [.localTerminal]
    ))
    let saved = try #require(store.templates().first)
    #expect(saved.groupID == TerminalCommandTemplate.legacyUnassignedGroupID)
    #expect(saved.category.isEmpty)
    #expect(saved.targets == [.localTerminal])
}

@Test("The Inspector shows No Group with and without a search or any saved folders")
func inspectorUngroupedSnippet() {
    let profile = UUID()
    let snippet = TerminalCommandTemplate(
        id: UUID(), profileID: profile, title: "Probe", command: "status", category: "",
        targets: [.sshProfile(profile)], isExplicitlyUngrouped: true, updatedAt: Date()
    )
    for query in ["", "probe", "status"] {
        let result = TerminalInspectorSnippetSection.sections(
            groups: [], snippets: [snippet], normalizedQuery: query
        )
        #expect(result.map(\.id) == [TerminalCommandTemplate.legacyUnassignedGroupID])
        #expect(result.flatMap(\.snippets) == [snippet])
    }
}

@Test("The Inspector preserves folder and snippet order, identity, targets and search scope")
func inspectorSnippetSections() {
    let profile = UUID()
    let now = Date()
    let root = TerminalCommandTemplate.legacyUnassignedGroupID
    let ops = TerminalSnippetGroup(id: UUID(), profileID: profile, name: "Ops", createdAt: now)
    let named = TerminalSnippetGroup(id: UUID(), profileID: profile, name: "No Group", createdAt: now)
    func row(_ title: String, _ group: TerminalSnippetGroup? = nil) -> TerminalCommandTemplate {
        TerminalCommandTemplate(
            id: UUID(), profileID: profile, title: title, command: "status", category: group?.name ?? "",
            groupID: group?.id, targets: [.localTerminal, .sshProfile(profile)],
            isExplicitlyUngrouped: group == nil, updatedAt: now
        )
    }
    let first = row("One")
    let second = row("Two")
    let folder = row("First", ops)
    let other = row("One", named)
    func sections(_ query: String) -> [TerminalInspectorSnippetSection] {
        TerminalInspectorSnippetSection.sections(
            groups: [ops, named, ops], snippets: [first, other, second, folder, first], normalizedQuery: query
        )
    }
    #expect(sections("").map(\.id) == [ops.id, named.id, root])
    #expect(sections("").flatMap(\.snippets) == [folder, other, first, second])
    #expect(sections("one").flatMap(\.snippets) == [other, first])
    #expect(sections("ops").flatMap(\.snippets) == [folder])
    #expect(sections("nothing").isEmpty)
}

@Test("Snippet navigation uses group identity and both toolbars share one container")
func snippetGroupAndToolbarSourceRegression() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let snippets = try String(contentsOf: root.appendingPathComponent("Sources/SelectiveRemote/TerminalSnippetsLibraryView.swift"))
    let content = try String(contentsOf: root.appendingPathComponent("Sources/SelectiveRemote/ContentView.swift"))
    let local = try String(contentsOf: root.appendingPathComponent("Sources/SelectiveRemote/LocalTerminalView.swift"))
    let ssh = try String(contentsOf: root.appendingPathComponent("Sources/SelectiveRemote/EmbeddedTerminalView.swift"))
    let toolbar = try String(contentsOf: root.appendingPathComponent("Sources/SelectiveRemote/TerminalToolbarStyle.swift"))

    #expect(snippets.contains("preferredGroupID: selectedGroupID"))
    #expect(snippets.contains("Text(\"Без группы\")"))
    #expect(!snippets.contains("groups.first(where: { $0.name == preferredGroup })"))
    #expect(content.contains("case .snippets: \"curlybraces\""))
    #expect(local.contains(".terminalToolbarContainer()"))
    #expect(ssh.contains(".terminalToolbarContainer()"))
    #expect(!toolbar.contains(".controlSize("))
    #expect(local.contains("Image(systemName: \"curlybraces\")"))
    #expect(ssh.contains("Image(systemName: \"curlybraces\")"))
    #expect(local.contains("Button(\"Развернуть терминал\""))
    #expect(local.contains("Button(\"Вернуть интерфейс\""))
    #expect(local.contains("Image(systemName: \"ellipsis.circle\")"))
    #expect(local.contains("Button(\"Общее оформление терминала\""))
    #expect(!local.contains(".help(\"Общее оформление терминала\")"))
}
