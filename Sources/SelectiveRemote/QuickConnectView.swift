import SwiftUI

enum QuickConnectAction {
    case terminal
    case sftp
    case connect
}

struct QuickConnectView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @ObservedObject var worksets: WorksetStore

    let onOpenProfile: (UUID, QuickConnectAction) -> Void
    let onOpenSSH: (QuickConnectSSHRequest) -> Void

    @State private var query = ""
    @State private var highlightedWorksetID: UUID?
    @FocusState private var searchFocused: Bool
    @State private var configHosts: [SSHConfigHost] = []
    @State private var recentTargets: [QuickConnectRecentTarget] = []
    @State private var authenticationMode: SSHAuthenticationMode = .automatic
    @State private var identityID: UUID?
    @State private var jumpHostProfileID: UUID?
    @State private var password = ""
    @State private var saveAsProfile = false
    @State private var profileName = ""

    private var search: QuickConnectWorksetSearch {
        QuickConnectWorksetSearch(query: query, worksets: worksets.ordered)
    }

    private var sshProfiles: [ConnectionProfile] {
        model.profiles
            .filter { $0.connectionType == .ssh }
            .sorted {
                $0.friendlyName.localizedStandardCompare($1.friendlyName) == .orderedAscending
            }
    }

    private var matchingProfiles: [ConnectionProfile] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = model.profiles.sorted {
            if $0.isFavorite != $1.isFavorite { return $0.isFavorite }
            let left = $0.lastConnectedAt ?? .distantPast
            let right = $1.lastConnectedAt ?? .distantPast
            if left != right { return left > right }
            return $0.friendlyName.localizedStandardCompare($1.friendlyName) == .orderedAscending
        }
        guard !needle.isEmpty else { return Array(source.prefix(12)) }
        return source.filter {
            $0.friendlyName.localizedCaseInsensitiveContains(needle)
                || $0.host.localizedCaseInsensitiveContains(needle)
                || $0.username.localizedCaseInsensitiveContains(needle)
                || $0.group.localizedCaseInsensitiveContains(needle)
        }
    }

    private var matchingConfigHosts: [SSHConfigHost] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let importedAliases = Set(
            model.profiles
                .filter { $0.connectionType == .ssh }
                .map { $0.host.lowercased() }
        )
        let source = configHosts.filter { !importedAliases.contains($0.alias.lowercased()) }
        guard !needle.isEmpty else { return Array(source.prefix(8)) }
        return source.filter {
            $0.alias.localizedCaseInsensitiveContains(needle)
                || $0.hostName.localizedCaseInsensitiveContains(needle)
                || $0.user.localizedCaseInsensitiveContains(needle)
        }
    }

    private var availableIdentityKeys: [SSHKeyRecord] {
        if authenticationMode == .touchIDKey {
            return model.sshKeys.filter { SSHKeyService.isTouchIDCompatible($0) }
        }
        return model.sshKeys
    }

    private var showsIdentityPicker: Bool {
        authenticationMode == .automatic
            || authenticationMode == .key
            || authenticationMode == .touchIDKey
    }

    private var requiresIdentity: Bool {
        authenticationMode == .key || authenticationMode == .touchIDKey
    }

    var body: some View {
        let results = search
        VStack(spacing: 0) {
            searchHeader(results)
            Divider()
            ScrollViewReader { reader in
                resultsList(results)
                    .onChange(of: results.highlightedID(highlightedWorksetID)) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
            }
            footer
        }
        .frame(minWidth: 540, idealWidth: 780, minHeight: 400, idealHeight: 620)
        .onAppear {
            searchFocused = true
            configHosts = NativeCloudWorkspace.current.isLegacy ? SSHConfigService.loadHosts() : []
            recentTargets = QuickConnectRecentStore.load()
        }
        .onChange(of: query) { _, _ in highlightedWorksetID = nil }
        .onChange(of: authenticationMode) { _, mode in
            if mode == .touchIDKey,
               let identityID,
               let key = model.sshKeys.first(where: { $0.id == identityID }),
               !SSHKeyService.isTouchIDCompatible(key) {
                self.identityID = nil
            }
            if mode != .password && mode != .automatic {
                password = ""
            }
        }
        .onChange(of: results.directTarget?.destination) { _, destination in
            if saveAsProfile && profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                profileName = destination ?? ""
            }
        }
    }

    private func resultsList(_ results: QuickConnectWorksetSearch) -> some View {
        let isEmpty = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showRecent = isEmpty && !recentTargets.isEmpty
        let selectedID = results.highlightedID(highlightedWorksetID)
        return List {
            if let target = results.directTarget { directConnectionSection(target) }
            if !results.matches.isEmpty {
                Section {
                    ForEach(results.matches) { item in
                        worksetButton(item, selected: selectedID == item.id)
                    }
                } header: {
                    HStack {
                        Text(UpdateLocalization.text(ru: "Рабочие наборы", en: "Worksets"))
                        Spacer()
                        Text(UpdateLocalization.text(ru: "↑↓ Выбрать · ↩ Открыть", en: "↑↓ Select · ↩ Open"))
                            .font(.caption)
                    }
                }
            }
            if showRecent { recentSection }
            if !matchingProfiles.isEmpty { profilesSection }
            if !matchingConfigHosts.isEmpty { configSection }
            if results.matches.isEmpty, results.directTarget == nil, !showRecent,
               matchingProfiles.isEmpty, matchingConfigHosts.isEmpty {
                ContentUnavailableView(
                    isEmpty
                        ? UpdateLocalization.text(ru: "Нет сохранённых подключений", en: "No saved connections")
                        : UpdateLocalization.text(ru: "Ничего не найдено", en: "No results"),
                    systemImage: "magnifyingglass",
                    description: Text(isEmpty
                        ? UpdateLocalization.text(
                            ru: "Введите адрес SSH, например user@host:2222, или добавьте профили в разделе «Хосты».",
                            en: "Enter an SSH address such as user@host:2222, or add profiles in Hosts."
                        )
                        : UpdateLocalization.text(
                            ru: "Введите название набора, имя профиля или адрес SSH, например user@host:2222.",
                            en: "Enter a workset name, profile name or SSH address such as user@host:2222."
                        ))
                )
                .frame(minHeight: 180)
            }
        }
        .listStyle(.inset)
    }

    private func searchHeader(_ results: QuickConnectWorksetSearch) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.fill")
                .foregroundStyle(Color.accentColor)
            TextField(UpdateLocalization.text(
                ru: "Набор, профиль или user@host:порт", en: "Workset, profile or user@host:port"
            ), text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($searchFocused)
                .accessibilityIdentifier("quickConnect.search")
                .onKeyPress(.downArrow) { moveWorksetSelection(results, by: 1) }
                .onKeyPress(.upArrow) { moveWorksetSelection(results, by: -1) }
                .onSubmit {
                    if let id = results.highlightedID(highlightedWorksetID) { openWorkset(id) }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(UpdateLocalization.text(ru: "Очистить поиск", en: "Clear search"))
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .background(.regularMaterial)
    }

    private func moveWorksetSelection(_ results: QuickConnectWorksetSearch, by offset: Int) -> KeyPress.Result {
        guard let next = results.moving(from: highlightedWorksetID, by: offset) else { return .ignored }
        highlightedWorksetID = next
        return .handled
    }

    private func openWorkset(_ id: UUID) {
        guard search.matches.contains(where: { $0.id == id }) else { return }
        dismiss()
        model.showWorkset(id)
    }

    private func worksetButton(_ item: Workset, selected: Bool) -> some View {
        let counts = Dictionary(grouping: item.entries, by: \.kind).mapValues(\.count)
        return Button { openWorkset(item.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24)
                Text(item.name).fontWeight(.medium).lineLimit(1)
                if item.isFavorite {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.orange)
                        .accessibilityLabel(UpdateLocalization.text(ru: "Избранное", en: "Favorite"))
                }
                Spacer()
                ForEach(WorksetKind.allCases, id: \.self) { kind in
                    if let count = counts[kind] {
                        HStack(spacing: 4) {
                            Image(systemName: kind.systemImage).accessibilityHidden(true)
                            Text("\(kind.title) \(count)")
                        }
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    }
                }
                Image(systemName: selected ? "return" : "chevron.right")
                    .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            }
            .padding(8)
            .background(Color.accentColor.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .id(item.id)
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .accessibilityIdentifier("quickConnect.workset.\(item.id.uuidString)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(UpdateLocalization.text(
            ru: "Показать состав набора без подключения", en: "Preview this workset without connecting"
        ))
    }

    @ViewBuilder
    private func directConnectionSection(_ target: QuickConnectTarget) -> some View {
        Section(UpdateLocalization.text(ru: "Быстрое SSH-подключение", en: "Quick SSH connection")) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "terminal.fill")
                        .font(.title2)
                        .foregroundStyle(.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target.destination)
                            .font(.headline.monospaced())
                        Text(UpdateLocalization.text(
                            ru: "Временное подключение через системный /usr/bin/ssh",
                            en: "Temporary connection using /usr/bin/ssh"
                        ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(UpdateLocalization.text(ru: "Подключиться", en: "Connect")) { connectDirect(target) }
                        .buttonStyle(.borderedProminent)
                        .disabled(requiresIdentity && identityID == nil)
                }

                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                    GridRow {
                        let authLabel = UpdateLocalization.text(ru: "Аутентификация", en: "Authentication")
                        Text(authLabel).foregroundStyle(.secondary)
                        Picker(authLabel, selection: $authenticationMode) {
                            ForEach(SSHAuthenticationMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .modernMenuPicker()
                        .frame(maxWidth: 300)
                    }

                    if showsIdentityPicker {
                        GridRow {
                            Text(authenticationMode == .touchIDKey ? "Touch ID Key" : "SSH ID")
                                .foregroundStyle(.secondary)
                            Picker("SSH ID", selection: $identityID) {
                                Text(authenticationMode == .automatic
                                    ? UpdateLocalization.text(ru: "По умолчанию", en: "Default")
                                    : UpdateLocalization.text(ru: "Не выбран", en: "None"))
                                    .tag(Optional<UUID>.none)
                                ForEach(availableIdentityKeys) { key in
                                    Text(key.name).tag(Optional(key.id))
                                }
                            }
                            .labelsHidden()
                            .modernMenuPicker()
                            .frame(maxWidth: 300)
                        }
                    }

                    if authenticationMode == .password || authenticationMode == .automatic {
                        GridRow {
                            Text(UpdateLocalization.text(ru: "Пароль", en: "Password")).foregroundStyle(.secondary)
                            SecureField(
                                authenticationMode == .automatic
                                    ? UpdateLocalization.text(ru: "Необязательно", en: "Optional")
                                    : UpdateLocalization.text(ru: "Пароль SSH", en: "SSH password"),
                                text: $password
                            )
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 300)
                        }
                    }

                    GridRow {
                        Text("Jump Host").foregroundStyle(.secondary)
                        Picker("Jump Host", selection: $jumpHostProfileID) {
                            Text(UpdateLocalization.text(ru: "Прямое подключение", en: "Direct connection"))
                                .tag(Optional<UUID>.none)
                            ForEach(sshProfiles) { profile in
                                Text(profile.friendlyName).tag(Optional(profile.id))
                            }
                        }
                        .labelsHidden()
                        .modernMenuPicker()
                        .frame(maxWidth: 300)
                    }
                }

                Divider()

                Toggle(UpdateLocalization.text(ru: "Сохранить как SSH-профиль", en: "Save as SSH profile"), isOn: $saveAsProfile)
                if saveAsProfile {
                    TextField(UpdateLocalization.text(ru: "Название профиля", en: "Profile name"), text: $profileName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 420)
                } else {
                    Text(UpdateLocalization.text(
                        ru: "Пароль временного подключения хранится только в macOS Keychain на время SSH-сессии и удаляется после её завершения.",
                        en: "The temporary password stays in macOS Keychain for this SSH session and is removed when it ends."
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if requiresIdentity && identityID == nil {
                    Label(UpdateLocalization.text(
                        ru: "Для выбранного способа входа требуется SSH ID.",
                        en: "This authentication method requires an SSH ID."
                    ), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private var recentSection: some View {
        Section(UpdateLocalization.text(ru: "Недавние адреса", en: "Recent addresses")) {
            ForEach(recentTargets) { recent in
                Button {
                    query = recent.target.destination
                } label: {
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                            .frame(width: 26)
                        Text(recent.target.destination)
                            .font(.body.monospaced())
                        Spacer()
                        Text(recent.lastUsedAt, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var profilesSection: some View {
        Section(UpdateLocalization.text(ru: "Подключения", en: "Connections")) {
            ForEach(matchingProfiles) { profile in
                HStack(spacing: 12) {
                    Image(systemName: profile.connectionType.systemImage)
                        .frame(width: 28, height: 28)
                        .foregroundStyle(profile.connectionType == .rdp ? Color.blue : Color.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(profile.friendlyName.isEmpty ? profile.host : profile.friendlyName)
                                .font(.body.weight(.semibold))
                            if profile.isFavorite {
                                Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption)
                            }
                        }
                        Text(profile.host.isEmpty ? UpdateLocalization.key("hosts.hostname.unset") : profile.host)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if profile.connectionType != .rdp {
                        Button("Terminal") { open(profile.id, .terminal) }
                            .buttonStyle(.bordered)
                        if profile.connectionType == .ssh {
                            Button("SFTP") { open(profile.id, .sftp) }
                                .buttonStyle(.bordered)
                        }
                    } else {
                        Button("RDP") { open(profile.id, .connect) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    open(profile.id, profile.connectionType == .rdp ? .connect : .terminal)
                }
            }
        }
    }

    private var configSection: some View {
        Section("~/.ssh/config") {
            ForEach(matchingConfigHosts) { host in
                HStack(spacing: 12) {
                    Image(systemName: "terminal.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.alias).font(.body.weight(.semibold))
                        Text(host.displayDestination)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        if let proxyJump = host.proxyJump, !proxyJump.isEmpty {
                            Label(
                                UpdateLocalization.text(
                                    ru: "через \(proxyJump)",
                                    en: "via \(proxyJump)"
                                ),
                                systemImage: "arrow.triangle.branch"
                            )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(UpdateLocalization.text(ru: "Импортировать и открыть", en: "Import and open")) {
                        if let id = model.importSSHConfigHost(host) {
                            open(id, .terminal)
                        }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 5)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(UpdateLocalization.text(ru: "⌘K · Быстрое подключение", en: "⌘K · Quick Connect"))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Spacer()
            Text(UpdateLocalization.text(ru: "Пароли не сохраняются в истории", en: "Passwords are excluded from history"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(UpdateLocalization.text(ru: "Закрыть", en: "Close")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(14)
    }

    private func connectDirect(_ target: QuickConnectTarget) {
        guard search.directTarget == target else { return }
        QuickConnectRecentStore.record(target)
        recentTargets = QuickConnectRecentStore.load()
        let request = QuickConnectSSHRequest(
            target: target,
            authenticationMode: authenticationMode,
            identityID: identityID,
            jumpHostProfileID: jumpHostProfileID,
            password: password,
            saveAsProfile: saveAsProfile,
            profileName: profileName
        )
        dismiss()
        onOpenSSH(request)
    }

    private func open(_ id: UUID, _ action: QuickConnectAction) {
        dismiss()
        onOpenProfile(id, action)
    }
}
