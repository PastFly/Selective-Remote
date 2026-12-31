import Foundation

struct TerminalBuiltInCommand: Identifiable, Equatable {
    let command: String
    let description: String
    let category: String
    let keywords: String

    let id: String
}

enum TerminalBuiltInCommandCatalog {
    private static let rows = loadRows()
    private static let russianEntries = localizedEntries(english: false)
    private static let englishEntries = localizedEntries(english: true)

    static var entries: [TerminalBuiltInCommand] {
        entries(english: UpdateLocalization.usesEnglish)
    }

    static func entries(english: Bool) -> [TerminalBuiltInCommand] {
        english ? englishEntries : russianEntries
    }

    private static func localizedEntries(english: Bool) -> [TerminalBuiltInCommand] {
        rows.map { row in
            TerminalBuiltInCommand(
                command: row[0],
                description: english ? row[4] : row[1],
                category: english ? row[5] : row[2],
                keywords: row[3],
                id: "\(row[2])::\(row[0])"
            )
        }
    }

    private static func loadRows() -> [[String]] {
        let sourceDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("TerminalResources", isDirectory: true)
        let bundledDirectory = Bundle.main.resourceURL?
            .appendingPathComponent("TerminalResources", isDirectory: true)

        for directory in [bundledDirectory, Optional(sourceDirectory)].compactMap({ $0 }) {
            let url = directory.appendingPathComponent("terminal-command-catalog.js")
            guard let source = try? String(contentsOf: url, encoding: .utf8),
                  let entries = parse(source),
                  !entries.isEmpty
            else { continue }
            return entries
        }
        return []
    }

    private static func parse(_ source: String) -> [[String]]? {
        guard let opening = source.range(of: "const rows = ["),
              let closing = source.range(
                of: "\n    ];",
                range: opening.upperBound..<source.endIndex
              )
        else { return nil }

        let rowsSource = source[opening.upperBound..<closing.lowerBound]
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        guard let data = ("[" + rowsSource + "\n]").data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String]],
              rows.allSatisfy({ $0.count == 6 })
        else { return nil }

        return rows
    }
}
