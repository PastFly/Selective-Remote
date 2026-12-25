import SwiftUI

extension ConnectionProfile {
    var worksetEndpoint: String {
        guard connectionType == .ssh, !host.isEmpty else { return host }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(address):\(sshPort)"
    }
}

struct WorksetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: WorksetStore
    let profiles: [ConnectionProfile]
    private let originalID: UUID?
    @State private var name: String
    @State private var entries: [WorksetEntry]
    @State private var search = ""
    @State private var problem: String?
    @FocusState private var editingName: Bool

    init(store: WorksetStore, profiles: [ConnectionProfile], original: Workset?) {
        self.store = store
        self.profiles = profiles
        originalID = original?.id
        _name = State(initialValue: original?.name ?? "")
        _entries = State(initialValue: original?.entries ?? [])
    }

    private var available: [ConnectionProfile] {
        let byID = Dictionary(grouping: profiles, by: \.id)
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return profiles.filter {
            ($0.connectionType == .ssh || $0.connectionType == .rdp) && byID[$0.id]?.count == 1
                && (term.isEmpty || $0.friendlyName.localizedStandardContains(term)
                    || $0.host.localizedStandardContains(term) || $0.group.localizedStandardContains(term))
        }.sorted { $0.friendlyName.localizedStandardCompare($1.friendlyName) == .orderedAscending }
    }

    private var unavailable: [WorksetEntry] {
        entries.filter { $0.resolve(in: profiles) == nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(originalID == nil
                 ? UpdateLocalization.text(ru: "Новый набор", en: "New Workset")
                 : UpdateLocalization.text(ru: "Изменить набор", en: "Edit Workset"))
                .font(.title2.bold())
            TextField(UpdateLocalization.text(ru: "Название набора", en: "Workset name"), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($editingName)
                .accessibilityIdentifier("worksets.name")
            Text(UpdateLocalization.text(ru: "Выберите профили и способы подключения. Для SFTP используется профиль SSH.",
                                         en: "Choose profiles and connection types. SFTP uses an SSH profile."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(UpdateLocalization.text(ru: "Найти профиль", en: "Find a profile"), text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("worksets.search")
            List {
                ForEach(unavailable) { entry in
                    HStack {
                        WorksetMissingLabel(entry: entry)
                        Spacer()
                        Button(UpdateLocalization.text(ru: "Убрать из набора", en: "Remove from Workset")) {
                            entries.removeAll { $0 == entry }
                        }
                        .accessibilityIdentifier("worksets.remove-unavailable")
                    }
                    .padding(.vertical, 3)
                }
                if available.isEmpty {
                    Text(UpdateLocalization.text(ru: "Нет подходящих профилей", en: "No matching profiles"))
                        .foregroundStyle(.secondary)
                }
                ForEach(available) { profile in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.friendlyName).lineLimit(1).help(profile.friendlyName)
                            Text([profile.group, profile.worksetEndpoint].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if profile.connectionType == .rdp {
                            option(.rdp, profile)
                        } else {
                            option(.ssh, profile)
                            option(.sftp, profile)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 150, idealHeight: 218)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(UpdateLocalization.text(ru: "Профили", en: "Profiles"))
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
            }
            HStack {
                Text(UpdateLocalization.text(ru: "Выбрано: \(entries.count)", en: "Selected: \(entries.count)"))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(UpdateLocalization.text(ru: "Сохранить", en: "Save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(entries.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("worksets.save")
            }
        }
        .frame(minWidth: 400, idealWidth: 480, maxWidth: 660)
        .padding(22)
        .onAppear { editingName = true }
        .onChange(of: name) { problem = nil }
        .onChange(of: entries) { problem = nil }
    }

    private func option(_ kind: WorksetKind, _ profile: ConnectionProfile) -> some View {
        let entry = WorksetEntry(profileID: profile.id, kind: kind)
        return Toggle(isOn: Binding(
            get: { entries.contains(entry) },
            set: { enabled in
                if enabled && !entries.contains(entry) { entries.append(entry) }
                if !enabled { entries.removeAll { $0 == entry } }
            }
        )) {
            Label(kind.title, systemImage: kind.systemImage)
                .frame(minWidth: 60)
        }
        .toggleStyle(.button)
        .accessibilityLabel("\(profile.friendlyName) · \(kind.title) · \(profile.worksetEndpoint)")
        .accessibilityIdentifier("worksets.choose.\(kind.rawValue)")
    }

    private func save() {
        do {
            try store.save(id: originalID, name: name, entries: entries)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
