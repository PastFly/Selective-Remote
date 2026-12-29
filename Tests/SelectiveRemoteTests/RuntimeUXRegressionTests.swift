import Foundation
import Testing
@testable import SelectiveRemote

@Test("Connection Center поддерживает сортировку колонок и контекстные действия")
func connectionCenterTableKeepsSortingAndContextMenu() throws {
    let projectRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let source = try String(
        contentsOf: projectRoot.appendingPathComponent(
            "Sources/SelectiveRemote/ConnectionCenter.swift"
        ),
        encoding: .utf8
    )

    #expect(source.contains("sortOrder: $sortOrder"))
    #expect(source.contains("TableColumn(\"Профиль\", value: \\.profileName)"))
    #expect(source.contains("items.sorted(using: sortOrder)"))
    #expect(source.contains("connectionContextMenu(item)"))
    #expect(source.contains("Button(\"Copy Diagnostic\""))
}

@Test("Forwarding Manager сохраняет double-click start и контекстное меню")
func forwardingManagerKeepsDoubleClickAndContextMenu() throws {
    let projectRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let source = try String(
        contentsOf: projectRoot.appendingPathComponent(
            "Sources/SelectiveRemote/ForwardingManager.swift"
        ),
        encoding: .utf8
    )

    #expect(source.contains("TapGesture(count: 1).onEnded"))
    #expect(source.contains("selectForAction(item)"))
    #expect(source.contains("TapGesture(count: 2).onEnded"))
    #expect(source.contains("if item.state.canStart"))
    #expect(source.contains("start(item)"))
    #expect(source.contains("forwardingContextMenu(item)"))
    #expect(source.contains("model.stopSSHTunnel(item.source.tunnelID)"))
}

@Test("Ручное отключение Terminal не маркируется ошибкой exit 255")
func manualTerminalStopIsPresentedAsDisconnect() throws {
    #expect(
        TerminalWorkspaceSessionState.resolve(
            phase: .finished(255),
            terminationRequested: true
        ) == .disconnected
    )

    let projectRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let pty = try String(
        contentsOf: projectRoot.appendingPathComponent(
            "Sources/SelectiveRemote/PTYSession.swift"
        ),
        encoding: .utf8
    )
    let appModel = try String(
        contentsOf: projectRoot.appendingPathComponent(
            "Sources/SelectiveRemote/AppModel.swift"
        ),
        encoding: .utf8
    )

    #expect(pty.contains("Сессия отключена пользователем"))
    #expect(appModel.contains("terminationRequested || exitCode == 0"))
}

@Test("Runtime summary cards не обрезают длинные заголовки одной строкой")
func runtimeSummaryCardsAllowTwoLineTitles() throws {
    let projectRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    func titleModifiers(in file: String, title: String) throws -> String {
        let source = try String(
            contentsOf: projectRoot.appendingPathComponent("Sources/SelectiveRemote/\(file).swift"),
            encoding: .utf8
        )
        let start = try #require(source.range(of: "func statCard("))
        let body = source[start.upperBound...]
        let end = try #require(body.range(of: "\n    }"))
        let card = body[..<end.lowerBound]
        let label = try #require(card.range(of: title))
        // Stop at the next view. The detail label has its own fixedSize.
        return card[label.upperBound...].split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .prefix { $0.hasPrefix(".") || $0.hasPrefix("#") }
            .joined()
            .filter { !$0.isWhitespace }
    }

    let center = try titleModifiers(in: "ConnectionCenter", title: "Text(LocalizedStringKey(title))")
    #expect(center.contains(".lineLimit(2)"))
    #expect(center.contains(".minimumScaleFactor(0.82)"))

    let forwarding = try titleModifiers(in: "ForwardingManager", title: "Text(title)")
    #expect(forwarding.contains(".fixedSize(horizontal:false,vertical:true)"))
    #expect(forwarding.range(of: #"\.lineLimit\((?:1?\.\.\.)?1[),]"#, options: .regularExpression) == nil)
}
