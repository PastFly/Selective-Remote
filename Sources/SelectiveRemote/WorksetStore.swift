import Combine
import Foundation

extension WorksetEntry {
    func resolve(in profiles: [ConnectionProfile]) -> ConnectionProfile? {
        let matches = profiles.lazy.filter { $0.id == profileID }
        guard let profile = matches.first, matches.dropFirst().isEmpty,
              profile.connectionType == (kind == .rdp ? .rdp : .ssh) else { return nil }
        return profile
    }
}

extension WorksetError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidName:
            UpdateLocalization.text(ru: "Введите название длиной до 80 символов.", en: "Enter a name of up to 80 characters.")
        case .duplicateName:
            UpdateLocalization.text(ru: "Набор с таким названием уже есть.", en: "A workset with this name already exists.")
        case .empty:
            UpdateLocalization.text(ru: "Добавьте хотя бы один профиль.", en: "Add at least one profile.")
        case .duplicateEntry:
            UpdateLocalization.text(ru: "Это подключение уже есть в наборе.", en: "This connection is already in the workset.")
        case .notFound:
            UpdateLocalization.text(ru: "Набор больше не существует.", en: "This workset no longer exists.")
        case .unreadable:
            UpdateLocalization.text(
                ru: "Не удалось прочитать рабочие наборы. Сохранённые данные не изменены.",
                en: "Unable to read worksets. Saved data was left untouched."
            )
        }
    }
}

@MainActor
final class WorksetStore: ObservableObject {
    static let storageKey = WorksetArchive.storageKey
    static let maximumNameLength = WorksetArchive.maximumNameLength

    private let defaults: UserDefaults
    @Published private var state = WorksetArchive()
    @Published private(set) var isReadOnly = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        guard let saved = defaults.object(forKey: Self.storageKey) else { return }
        guard let archive = WorksetArchive.decode(saved) else {
            isReadOnly = true
            return
        }
        state = archive
    }

    var items: [Workset] { state.items }
    var selectedID: UUID? { state.selectedID }
    var selected: Workset? { items.first { $0.id == selectedID } }

    var sortOrder: WorksetSort {
        get { state.sortOrder }
        set {
            guard newValue != sortOrder else { return }
            update { $0.sortOrder = newValue }
        }
    }

    var ordered: [Workset] {
        guard sortOrder != .manual else { return items }
        return items.sorted {
            if sortOrder == .favorites && $0.isFavorite != $1.isFavorite { return $0.isFavorite }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func select(_ id: UUID) {
        guard id != selectedID, items.contains(where: { $0.id == id }) else { return }
        update { $0.selectedID = id }
    }

    @discardableResult
    func save(id: UUID?, name: String, entries: [WorksetEntry]) throws -> UUID {
        guard !isReadOnly else { throw WorksetError.unreadable }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try WorksetArchive.validate(name: name, entries: entries)
        guard !items.contains(where: { $0.id != id && $0.name.lowercased() == name.lowercased() }) else {
            throw WorksetError.duplicateName
        }
        let index = items.firstIndex { $0.id == id }
        if id != nil && index == nil { throw WorksetError.notFound }
        let savedID = id ?? UUID()
        update { archive in
            if let index {
                archive.items[index].name = name
                archive.items[index].entries = entries
            } else {
                archive.items.append(Workset(id: savedID, name: name, entries: entries))
            }
            archive.selectedID = savedID
        }
        return savedID
    }

    @discardableResult
    func duplicate(_ id: UUID) throws -> UUID {
        guard let source = items.first(where: { $0.id == id }) else { throw WorksetError.notFound }
        let names = Set(items.map { $0.name.lowercased() })
        var number = 2
        var name: String
        repeat {
            let suffix = " (\(number))"
            name = source.name.prefix(Self.maximumNameLength - suffix.count) + suffix
            number += 1
        } while names.contains(name.lowercased())
        return try save(id: nil, name: name, entries: source.entries)
    }

    func remove(_ id: UUID) {
        guard let index = ordered.firstIndex(where: { $0.id == id }) else { return }
        let remaining = ordered.filter { $0.id != id }
        update { archive in
            archive.items.removeAll { $0.id == id }
            if archive.selectedID == id {
                archive.selectedID = remaining.indices.contains(index) ? remaining[index].id : remaining.last?.id
            }
        }
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        update { $0.items[index].isFavorite.toggle() }
    }

    func move(_ id: UUID, by offset: Int) {
        guard sortOrder == .manual, let from = items.firstIndex(where: { $0.id == id }),
              let to = items.index(from, offsetBy: offset, limitedBy: offset < 0 ? 0 : items.endIndex),
              items.indices.contains(to), from != to else { return }
        update { archive in
            let item = archive.items.remove(at: from)
            archive.items.insert(item, at: to)
        }
    }

    private func update(_ change: (inout WorksetArchive) -> Void) {
        guard !isReadOnly else { return }
        var next = state
        change(&next)
        guard let data = try? JSONEncoder().encode(next) else {
            isReadOnly = true
            return
        }
        defaults.set(data, forKey: Self.storageKey)
        state = next
    }
}
