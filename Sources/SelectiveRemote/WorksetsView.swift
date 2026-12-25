import SwiftUI

private typealias Copy = UpdateLocalization

extension WorksetEntry {
    func actionTitle(runningRDP: Set<UUID>) -> String {
        switch kind {
        case .sftp: Copy.text(ru: "Открыть SFTP", en: "Open SFTP")
        case .rdp where runningRDP.contains(profileID): Copy.text(ru: "Показать", en: "Show")
        default: Copy.text(ru: "Подключить", en: "Connect")
        }
    }
}

private struct WorksetDraft: Identifiable {
    let id = UUID()
    let original: Workset?
}

struct WorksetsView: View {
    @ObservedObject var store: WorksetStore
    let profiles: [ConnectionProfile]
    var runningRDP: Set<UUID> = []
    let openHosts: () -> Void
    let openEntry: (WorksetEntry) -> Void

    @State private var editor: WorksetDraft?
    @State private var pendingDelete: Workset?
    @State private var problem: String?

    private var selection: Binding<UUID?> {
        Binding(get: { store.selectedID }, set: { if let id = $0 { store.select(id) } })
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 700
            VStack(spacing: 0) {
                header(compact: compact)
                Divider()
                if store.isReadOnly {
                    ContentUnavailableView(WorksetError.unreadable.localizedDescription, systemImage: "exclamationmark.triangle")
                } else if store.items.isEmpty {
                    emptyView
                } else if compact {
                    Picker(MainArea.worksets.title, selection: selection) {
                        ForEach(store.ordered) { item in
                            Text((item.isFavorite ? "★ " : "") + item.name).tag(Optional(item.id))
                        }
                    }
                    .labelsHidden()
                    .padding(14)
                    .accessibilityIdentifier("worksets.picker")
                    Divider()
                    detail
                } else {
                    HStack(spacing: 0) {
                        List(store.ordered, selection: selection) { item in
                            worksetRow(item).tag(item.id)
                        }
                        .listStyle(.inset)
                        .accessibilityLabel(MainArea.worksets.title)
                        .frame(width: min(290, proxy.size.width * 0.33))
                        Divider()
                        detail
                    }
                }
            }
        }
        .sheet(item: $editor) { draft in
            WorksetEditor(store: store, profiles: profiles, original: draft.original)
        }
        .alert(Copy.text(ru: "Удалить набор?", en: "Delete workset?"), isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { item in
            Button(Copy.text(ru: "Удалить", en: "Delete"), role: .destructive) { store.remove(item.id) }
            Button(Copy.text(ru: "Отмена", en: "Cancel"), role: .cancel) {}
        } message: { item in
            Text(Copy.text(ru: "«\(item.name)» будет удалён. Профили сохранятся.",
                           en: "“\(item.name)” will be deleted. Your profiles will be kept."))
        }
        .alert(problem ?? "", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) { Button("OK") {} }
    }

    private var hasProfiles: Bool {
        profiles.contains { $0.connectionType == .rdp || $0.connectionType == .ssh }
    }

    private var emptyView: some View {
        ContentUnavailableView {
            Label(Copy.text(ru: "Соберите рабочий набор", en: "Build a workset"), systemImage: "square.grid.2x2")
        } description: {
            Text(hasProfiles
                 ? Copy.text(ru: "Объедините профили RDP, SSH и SFTP. Вы сами выбираете, к чему подключиться.",
                             en: "Group RDP, SSH and SFTP profiles. Choose which connection to start.")
                 : Copy.text(ru: "Сначала добавьте в «Хосты» профиль RDP или SSH. Для SFTP нужен профиль SSH.",
                             en: "Add an RDP or SSH profile in Hosts first. SFTP uses an SSH profile."))
        } actions: {
            if hasProfiles {
                newButton
            } else {
                Button(MainArea.hosts.title, action: openHosts)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("worksets.hosts")
            }
        }
    }

    private var newButton: some View {
        Button(Copy.text(ru: "Новый набор", en: "New Workset"), systemImage: "plus") {
            editor = WorksetDraft(original: nil)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("worksets.new")
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Text(MainArea.worksets.title)
                .font(.system(size: compact ? 21 : 26, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            if !store.items.isEmpty {
                Menu {
                    Picker(Copy.text(ru: "Сортировка", en: "Sort"), selection: $store.sortOrder) {
                        Text(Copy.text(ru: "Вручную", en: "Manual")).tag(WorksetSort.manual)
                        Text(Copy.text(ru: "По названию", en: "Name")).tag(WorksetSort.name)
                        Text(Copy.text(ru: "Сначала избранные", en: "Favorites First")).tag(WorksetSort.favorites)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(Copy.text(ru: "Сортировка", en: "Sort"), systemImage: "arrow.up.arrow.down")
                }
                .fixedSize()
                .labelStyle(.iconOnly)
                .help(Copy.text(ru: "Сортировка", en: "Sort"))
                .accessibilityIdentifier("worksets.sort")
                if hasProfiles { newButton }
            }
        }
        .padding(.horizontal, compact ? 14 : 22)
        .padding(.vertical, 16)
    }

    private func worksetRow(_ item: Workset) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.name).font(.headline).lineLimit(1)
                Spacer()
                if item.isFavorite {
                    Image(systemName: "star.fill").foregroundStyle(.yellow)
                        .accessibilityLabel(Copy.text(ru: "Избранное", en: "Favorite"))
                }
            }
            HStack(spacing: 10) {
                ForEach(WorksetKind.allCases, id: \.self) { kind in
                    let count = item.entries.filter { $0.kind == kind }.count
                    if count > 0 {
                        Label("\(count)", systemImage: kind.systemImage)
                            .accessibilityLabel("\(kind.title) · \(count)")
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .help(item.name)
        .contextMenu { actions(item) }
    }

    @ViewBuilder
    private var detail: some View {
        if let item = store.selected {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(item.name).font(.title2.bold()).lineLimit(1).help(item.name)
                    Spacer()
                    Button {
                        store.toggleFavorite(item.id)
                    } label: {
                        Label(favoriteTitle(item), systemImage: item.isFavorite ? "star.fill" : "star")
                            .foregroundStyle(item.isFavorite ? Color.orange : Color.secondary)
                            .labelStyle(.iconOnly)
                    }
                    .help(favoriteTitle(item))
                    .accessibilityIdentifier("worksets.favorite")
                    Button(Copy.text(ru: "Изменить", en: "Edit")) {
                        editor = WorksetDraft(original: item)
                    }
                    .accessibilityIdentifier("worksets.edit")
                    Menu { actions(item) } label: {
                        Label(Copy.text(ru: "Действия с набором", en: "Workset actions"), systemImage: "ellipsis")
                    }
                    .labelStyle(.iconOnly).fixedSize()
                    .accessibilityIdentifier("worksets.actions")
                }
                .padding(.horizontal, 18).padding(.top, 18)
                Text(Copy.text(ru: "Только на этом Mac · Выберите подключение",
                               en: "On this Mac only · Choose a connection"))
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.top, 5).padding(.bottom, 14)
                Divider()
                List(item.entries) { entry in
                    entryRow(entry, in: item)
                        .padding(.vertical, 6)
                }
                .listStyle(.inset)
                .accessibilityLabel(item.name)
                .id(item.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func favoriteTitle(_ item: Workset) -> String {
        item.isFavorite ? Copy.text(ru: "Убрать из избранного", en: "Remove from Favorites")
                        : Copy.text(ru: "В избранное", en: "Add to Favorites")
    }

    @ViewBuilder
    private func actions(_ item: Workset) -> some View {
        Button(Copy.text(ru: "Изменить название и состав", en: "Edit Name and Profiles"), systemImage: "pencil") {
            editor = WorksetDraft(original: item)
        }
        Button(Copy.text(ru: "Создать копию", en: "Duplicate"), systemImage: "plus.square.on.square") {
            do { try store.duplicate(item.id) } catch { problem = error.localizedDescription }
        }
        Button(favoriteTitle(item), systemImage: item.isFavorite ? "star.slash" : "star") {
            store.toggleFavorite(item.id)
        }
        if store.sortOrder == .manual && store.items.count > 1 {
            Divider()
            Button(Copy.text(ru: "Выше", en: "Move Up"), systemImage: "arrow.up") {
                store.move(item.id, by: -1)
            }.disabled(store.items.first?.id == item.id)
            Button(Copy.text(ru: "Ниже", en: "Move Down"), systemImage: "arrow.down") {
                store.move(item.id, by: 1)
            }.disabled(store.items.last?.id == item.id)
        }
        Divider()
        Button(Copy.text(ru: "Удалить набор…", en: "Delete Workset…"), systemImage: "trash", role: .destructive) {
            pendingDelete = item
        }
    }

    private func entryRow(_ entry: WorksetEntry, in item: Workset) -> some View {
        let profile = entry.resolve(in: profiles)
        return HStack(spacing: 12) {
            Image(systemName: entry.kind.systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(profile == nil ? Color.secondary : Color.accentColor)
                .frame(width: 38, height: 38)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            if let profile {
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.friendlyName).font(.headline).lineLimit(1).help(profile.friendlyName)
                    Text([entry.kind.title, profile.worksetEndpoint].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                let title = entry.actionTitle(runningRDP: runningRDP)
                Button(title) {
                    guard store.selected?.id == item.id, store.selected?.entries.contains(entry) == true else { return }
                    openEntry(entry)
                }
                .accessibilityLabel("\(title) · \(profile.friendlyName) · \(entry.kind.title) · \(profile.worksetEndpoint)")
                .accessibilityIdentifier("worksets.open.\(entry.kind.rawValue)")
            } else {
                WorksetMissingLabel(entry: entry)
                Spacer()
                Button(Copy.text(ru: "Исправить", en: "Repair")) { editor = WorksetDraft(original: item) }
                    .accessibilityIdentifier("worksets.repair")
            }
        }
    }
}

struct WorksetMissingLabel: View {
    let entry: WorksetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(Copy.text(ru: "Профиль недоступен", en: "Profile unavailable"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text("\(entry.kind.title) · \(entry.profileID.uuidString.prefix(8))")
                .font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }
}
