import Foundation

enum WorksetKind: String, CaseIterable, Codable, Sendable {
    case rdp, ssh, sftp

    var title: String { rawValue.uppercased() }

    var systemImage: String {
        switch self {
        case .rdp: "desktopcomputer"
        case .ssh: "terminal"
        case .sftp: "folder"
        }
    }
}

/// SFTP and SSH can intentionally reference the same profile, but are distinct actions.
struct WorksetEntry: Identifiable, Hashable, Codable, Sendable {
    let profileID: UUID
    let kind: WorksetKind
    var id: Self { self }
}

struct Workset: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var entries: [WorksetEntry]
    var isFavorite: Bool

    init(id: UUID = UUID(), name: String, entries: [WorksetEntry], isFavorite: Bool = false) {
        self.id = id
        self.name = name
        self.entries = entries
        self.isFavorite = isFavorite
    }
}

enum WorksetSort: String, Codable, CaseIterable, Sendable {
    case manual, name, favorites
}

enum WorksetError: Error, Equatable {
    case invalidName, duplicateName, empty, duplicateEntry, notFound, unreadable
}

/// Version 1 is already local to Worksets. It has no 0.31 preference to migrate.
struct WorksetArchive: Codable {
    static let storageKey = "SelectiveRemote.worksets.v1"
    static let maximumNameLength = 80

    var version = 1
    var items: [Workset] = []
    var selectedID: UUID?
    var sortOrder: WorksetSort = .manual

    static func decode(_ value: Any) -> Self? {
        guard let data = value as? Data,
              let archive = try? JSONDecoder().decode(Self.self, from: data),
              archive.version == 1, archive.isValid else { return nil }
        return archive
    }

    /// Codable ignores unknown fields. Never transfer opaque extra data
    /// alongside profile references, or overwrite a newer local record.
    static func canRestore(_ value: Any) -> Bool {
        guard let data = value as? Data, let archive = decode(data),
              let encoded = try? JSONEncoder().encode(archive),
              let original = try? JSONSerialization.jsonObject(with: data) as? NSDictionary,
              let known = try? JSONSerialization.jsonObject(with: encoded) as? NSDictionary
        else { return false }
        return original == known
    }

    static func validate(name: String, entries: [WorksetEntry]) throws {
        guard !name.isEmpty, name.count <= maximumNameLength,
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw WorksetError.invalidName
        }
        guard !entries.isEmpty else { throw WorksetError.empty }
        guard Set(entries).count == entries.count else { throw WorksetError.duplicateEntry }
    }

    private var isValid: Bool {
        var ids = Set<UUID>()
        var names = Set<String>()
        for item in items {
            guard ids.insert(item.id).inserted, names.insert(item.name.lowercased()).inserted,
                  item.name == item.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  (try? Self.validate(name: item.name, entries: item.entries)) != nil else { return false }
        }
        return selectedID.map(ids.contains) ?? ids.isEmpty
    }
}
