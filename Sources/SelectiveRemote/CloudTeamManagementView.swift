import AppKit
import SwiftUI

enum SelectiveRemoteCloudTeamStatus: Equatable {
    case teamCreated
    case usernameInvited
    case linkCreated
    case emailInvited
    case invitationAccepted
    case invitationRevoked
    case vaultCreated
    case synchronized(received: Int, uploaded: Int, granted: Int)
    case vaultRenamed

    func message(english: Bool = UpdateLocalization.usesEnglish) -> String {
        switch self {
        case .teamCreated:
            english ? "Team created." : "Команда создана."
        case .usernameInvited:
            english ? "The @username invitation is active for 48 hours." : "Приглашение по @username создано на 48 часов."
        case .linkCreated:
            english ? "A 48-hour single-use link was created." : "Одноразовая ссылка создана на 48 часов."
        case .emailInvited:
            english ? "The email invitation was sent and is active for 48 hours." : "Приглашение отправлено по email и действует 48 часов."
        case .invitationAccepted:
            english ? "Invitation accepted." : "Приглашение принято."
        case .invitationRevoked:
            english ? "Invitation revoked." : "Приглашение отозвано."
        case .vaultCreated:
            english ? "Shared Vault created." : "Shared Vault создан."
        case let .synchronized(received, uploaded, granted):
            english
                ? "Team Vaults synchronized: \(received) received, \(uploaded) uploaded, \(granted) access grants."
                : "Team Vaults синхронизированы: получено \(received), отправлено \(uploaded), предоставлено доступов \(granted)."
        case .vaultRenamed:
            english ? "The Team Vault was renamed." : "Team Vault переименован."
        }
    }
}

@MainActor
enum CloudManagementActionQueue {
    static func enqueue(whileActive isActive: @escaping @MainActor () -> Bool,
                        perform action: @escaping @MainActor () async -> Void) {
        guard isActive() else { return }
        Task { @MainActor in
            guard isActive() else { return }
            await action()
        }
    }
}

struct SelectiveRemoteCloudTeamManagementView: View {
    let endpoint: URL
    let client: SelectiveRemoteCloudAPIClient
    let onInventoryChanged: () -> Void
    let onOpenHosts: (SelectiveRemoteTeamHostsRoute) -> Void

    private enum Tab: Hashable {
        case hosts, members, vaults
    }

    @State private var tab = Tab.hosts
    @State private var isLoadingTeams = true
    @State private var teamListError: String?
    @State private var teamListRequestID = UUID()
    @State private var detailTeamID: UUID?
    @State private var detailRequestID = UUID()
    @State private var hostDirectory = SelectiveRemoteTeamHostDirectory.loading
    @State private var isCreatingTeam = false
    @State private var showsInvitations = false
    @AppStorage("SelectiveRemote.team-management.selected-team.v1", store: NativeCloudWorkspace.current.defaults)
    private var rememberedTeamID = ""
    @State private var teams: [SelectiveRemoteCloudTeam] = []
    @State private var selectedTeamID: UUID?
    @State private var teamSearch = ""
    @State private var members: [SelectiveRemoteCloudTeamMember] = []
    @State private var memberSearch = ""
    @State private var memberRoleFilter = ""
    @State private var memberNextCursor: UUID?
    @State private var memberTotal = 0
    @State private var isLoadingMembers = false
    @State private var memberRequestID = UUID()
    @State private var vaults: [SelectiveRemoteCloudSharedVault] = []
    @State private var accessVaults: [CloudAccessVault] = []
    @State private var accessVaultCursor: UUID?
    @State private var accessVaultRequestID = UUID()
    @State private var accessVaultLoading = false
    @State private var accessVaultError: String?
    @State private var invitations: [SelectiveRemoteCloudTeamInvitation] = []
    @State private var pendingInvitations: [SelectiveRemoteCloudTeamInvitation] = []
    @State private var newTeamName = ""
    @State private var invitationUsername = ""
    @State private var invitationEmail = ""
    @State private var invitationRole = SelectiveRemoteCloudTeamRole.viewer
    @State private var latestInvitationURL: String?
    @State private var newVaultName = ""
    @State private var isBusy = false
    @State private var statusMessage: SelectiveRemoteCloudTeamStatus?
    @State private var errorMessage: String?
    @State private var synchronizingVaultID: UUID?
    @State private var renamingVaultID: UUID?
    @State private var vaultNameDraft = ""
    @State private var accessReference: SelectiveRemoteCloudAccessReference?
    @State private var sessionActive = true
    @AppStorage("SelectiveRemote.cloud.device-id.v1", store: NativeCloudWorkspace.current.defaults) private var storedDeviceID = ""

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField(UpdateLocalization.text(ru: "Найти команду", en: "Search Teams"), text: $teamSearch)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("team-management-team-search")
                    Button {
                        newTeamName = ""
                        isCreatingTeam = true
                    } label: {
                        Label(UpdateLocalization.text(ru: "Создать команду", en: "Create Team"), systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .help(UpdateLocalization.text(ru: "Создать команду", en: "Create Team"))
                    .disabled(isBusy)
                }
                .padding(12)
                List(selection: $selectedTeamID) {
                    Section(UpdateLocalization.text(ru: "Команды", en: "Teams")) {
                        ForEach(visibleTeams) { team in
                            Label(team.name, systemImage: "person.3.fill")
                                .tag(team.id)
                        }
                        if visibleTeams.isEmpty && !isLoadingTeams && teamListError == nil {
                            Text(UpdateLocalization.text(ru: "Команды не найдены", en: "No Teams Found"))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !pendingInvitations.isEmpty {
                        Section(UpdateLocalization.text(ru: "Приглашения", en: "Invitations")) {
                            ForEach(pendingInvitations) { invitation in
                                Button {
                                    accept(invitation)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(invitation.displayTeamName())
                                        Text(roleTitle(invitation.role))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .disabled(isBusy)
                            }
                        }
                    }

                }
                .listStyle(.sidebar)
                .disabled(isBusy)
            }
            .navigationSplitViewColumnWidth(min: 175, ideal: 220, max: 295)
        } detail: {
            Group {
                if let teamListError {
                    ContentUnavailableView {
                        Label(UpdateLocalization.text(ru: "Не удалось загрузить команды", en: "Unable to Load Teams"),
                              systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(teamListError)
                    } actions: {
                        Button(UpdateLocalization.text(ru: "Повторить", en: "Retry"), action: reload)
                    }
                } else if let team = selectedTeam {
                    teamDetail(team)
                } else if isLoadingTeams {
                    ProgressView(UpdateLocalization.text(ru: "Загрузка команд…", en: "Loading Teams…"))
                } else {
                    ContentUnavailableView(
                        UpdateLocalization.text(ru: "Выберите команду", en: "Select a Team"),
                        systemImage: "person.3"
                    )
                }
            }
            .frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button(UpdateLocalization.text(ru: "Обновить", en: "Refresh"), systemImage: "arrow.clockwise") {
                    reload()
                }
                .disabled(isBusy || isLoadingTeams)
            }
        }
        .alert(UpdateLocalization.text(ru: "Новая команда", en: "New Team"), isPresented: $isCreatingTeam) {
            TextField(UpdateLocalization.text(ru: "Название", en: "Name"), text: $newTeamName)
            Button(UpdateLocalization.text(ru: "Создать", en: "Create")) { createTeam() }
                .disabled(normalized(newTeamName).isEmpty)
            Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), role: .cancel) {}
        }
        .task {
            sessionActive = true
            await loadTeams()
        }
        .task(id: selectedTeamID) { await loadSelectedTeam() }
        .sheet(item: $accessReference) { reference in
            SelectiveRemoteCloudResourceAccessView(
                reference: reference,
                client: .init(client: client),
                session: .init(endpoint: endpoint),
                onCommitted: { commit in
                    MacNotificationCenter.shared.observeCommittedAccess(
                        commit.notificationCandidates, referenceVaultID: reference.vaultID
                    )
                    onInventoryChanged()
                }
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionChanged)) { notification in
            if SelectiveRemoteCloudSessionTransition.invalidatesTeamManagement(notification) {
                invalidateAccessSession()
            }
        }
        .onDisappear { invalidateAccessSession() }
    }

    private func resetTeamDetail() {
        detailTeamID = nil
        detailRequestID = UUID()
        memberRequestID = UUID()
        accessVaultRequestID = UUID()
        accessReference = nil
        accessVaults = []
        accessVaultCursor = nil
        accessVaultError = nil
        accessVaultLoading = false
        members = []
        memberNextCursor = nil
        memberTotal = 0
        isLoadingMembers = false
        vaults = []
        hostDirectory = .loading
        invitations = []
        memberSearch = ""
        memberRoleFilter = ""
        invitationUsername = ""
        invitationEmail = ""
        latestInvitationURL = nil
        showsInvitations = false
        renamingVaultID = nil
        vaultNameDraft = ""
        statusMessage = nil
        errorMessage = nil
    }

    private func invalidateAccessSession() {
        sessionActive = false
        teamListRequestID = UUID()
        resetTeamDetail()
        teams = []
        selectedTeamID = nil
        pendingInvitations = []
        teamSearch = ""
        tab = .hosts
        isLoadingTeams = true
        teamListError = nil
        isBusy = false
        synchronizingVaultID = nil
    }

    private var selectedTeam: SelectiveRemoteCloudTeam? {
        teams.first { $0.id == selectedTeamID }
    }

    private var visibleTeams: [SelectiveRemoteCloudTeam] {
        let query = teamSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return teams }
        return teams.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    @ViewBuilder
    private func teamDetail(_ team: SelectiveRemoteCloudTeam) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(team.name).font(.title2.bold())
                    Text(roleTitle(team.role)).foregroundStyle(.secondary)
                }
                Spacer()
                if isBusy { ProgressView().controlSize(.small) }
            }
            .padding()

            if let statusMessage {
                Label(statusMessage.message(), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .padding(.horizontal)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .padding(.horizontal)
            }

            TabView(selection: $tab) {
                SelectiveRemoteCloudTeamHostDirectoryView(
                    team: team,
                    directory: detailTeamID == team.id ? hostDirectory : .loading,
                    onOpenHosts: onOpenHosts,
                    onRetry: { Task { await loadSelectedTeam() } }
                )
                .id(team.id)
                .tabItem { Label(UpdateLocalization.text(ru: "Хосты", en: "Hosts"), systemImage: "server.rack") }
                .tag(Tab.hosts)

                Group {
                    if detailTeamID == team.id {
                        membersView(team)
                    } else {
                        ProgressView()
                    }
                }
                .tabItem { Label(UpdateLocalization.text(ru: "Участники", en: "Members"), systemImage: "person.2") }
                .tag(Tab.members)

                Group {
                    if detailTeamID == team.id {
                        vaultsView(team)
                    } else {
                        ProgressView()
                    }
                }
                .tabItem { Label("Team Vaults", systemImage: "lock.square.stack") }
                .tag(Tab.vaults)
            }
            .padding(12)
        }
    }

    private func membersView(_ team: SelectiveRemoteCloudTeam) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker(UpdateLocalization.text(ru: "Роль", en: "Role"), selection: $memberRoleFilter) {
                    Text(UpdateLocalization.text(ru: "Все роли", en: "All Roles")).tag("")
                    Text(roleTitle(.owner)).tag(SelectiveRemoteCloudTeamRole.owner.rawValue)
                    Text(roleTitle(.admin)).tag(SelectiveRemoteCloudTeamRole.admin.rawValue)
                    Text(roleTitle(.editor)).tag(SelectiveRemoteCloudTeamRole.editor.rawValue)
                    Text(roleTitle(.viewer)).tag(SelectiveRemoteCloudTeamRole.viewer.rawValue)
                }
                .modernMenuPicker(minWidth: 138)
                Spacer()
                Text("\(members.count) / \(memberTotal)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if team.role == .owner || team.role == .admin {
                    Button(UpdateLocalization.text(ru: "Пригласить", en: "Invite"),
                           systemImage: "person.badge.plus") {
                        showsInvitations = true
                    }
                    .disabled(isBusy)
                    .popover(isPresented: $showsInvitations, arrowEdge: .bottom) {
                        invitationOptions(team)
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    UpdateLocalization.text(ru: "Имя или @username", en: "Name or @username"),
                    text: $memberSearch
                )
                .textFieldStyle(.plain)
                if !memberSearch.isEmpty {
                    Button { memberSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(UpdateLocalization.text(
                        ru: "Очистить поиск участников", en: "Clear Member Search"
                    )))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Color.primary.opacity(0.08))
            }

            List(members) { member in
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(member.displayName).font(.headline)
                        Text("@\(member.username)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(roleTitle(member.role))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }
            .listStyle(.inset)
            .task(id: memberSearch) {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await loadMembers(team, reset: true)
            }
            .onChange(of: memberRoleFilter) { _, _ in
                Task { await loadMembers(team, reset: true) }
            }

            if memberNextCursor != nil {
                Button(UpdateLocalization.text(ru: "Показать ещё", en: "Load More")) {
                    Task { await loadMembers(team, reset: false) }
                }
                .disabled(isLoadingMembers)
            }
        }
        .padding(14)
    }

    private func invitationOptions(_ team: SelectiveRemoteCloudTeam) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Picker(UpdateLocalization.text(ru: "Роль", en: "Role"), selection: $invitationRole) {
                    Text(roleTitle(.viewer)).tag(SelectiveRemoteCloudTeamRole.viewer)
                    Text(roleTitle(.editor)).tag(SelectiveRemoteCloudTeamRole.editor)
                    if team.role == .owner {
                        Text(roleTitle(.admin)).tag(SelectiveRemoteCloudTeamRole.admin)
                    }
                }
                .modernMenuPicker()
                usernameInvitationCard(team)
                alternativeInvitationCard(team)
                activeInvitationsCard
            }
            .padding(14)
        }
        .frame(width: 370, height: 485)
    }

    private func usernameInvitationCard(_ team: SelectiveRemoteCloudTeam) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                TextField("@username", text: $invitationUsername)
                    .textFieldStyle(.roundedBorder)
                Button(UpdateLocalization.text(ru: "Отправить приглашение", en: "Send Invitation")) {
                    invite(team)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isBusy || normalized(invitationUsername).isEmpty)
            }
            .padding(4)
        } label: {
            Label(
                UpdateLocalization.text(ru: "Пригласить по username", en: "Invite by Username"),
                systemImage: "at"
            )
        }
    }

    private func alternativeInvitationCard(_ team: SelectiveRemoteCloudTeam) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    TextField("Email", text: $invitationEmail)
                        .textFieldStyle(.roundedBorder)
                    Button(UpdateLocalization.text(ru: "Пригласить", en: "Invite")) {
                        inviteByEmail(team)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy || normalized(invitationEmail).isEmpty)
                }

                Divider()

                HStack {
                    Button(
                        UpdateLocalization.text(ru: "Создать одноразовую ссылку", en: "Create Single-Use Link"),
                        systemImage: "link.badge.plus"
                    ) {
                        createInvitationLink(team)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    Spacer()
                    if let latestInvitationURL {
                        Button(
                            UpdateLocalization.text(ru: "Скопировать", en: "Copy"),
                            systemImage: "doc.on.doc"
                        ) {
                            copyInvitationLink(latestInvitationURL)
                        }
                    }
                }

                if let latestInvitationURL {
                    Text(latestInvitationURL)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(4)
        } label: {
            Label(
                UpdateLocalization.text(ru: "Другие способы", en: "Other Methods"),
                systemImage: "paperplane"
            )
        }
    }

    private var activeInvitationsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if invitations.isEmpty {
                    Text(UpdateLocalization.text(
                        ru: "Активных приглашений нет.",
                        en: "There are no active invitations."
                    ))
                    .foregroundStyle(.secondary)
                }
                ForEach(invitations) { invitation in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(invitationTitle(invitation))
                            Text("\(roleTitle(invitation.role)) · \(UpdateLocalization.cloudTimestamp(invitation.expiresAt))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(
                            UpdateLocalization.text(ru: "Отозвать", en: "Revoke"),
                            role: .destructive
                        ) {
                            cancel(invitation)
                        }
                        .disabled(isBusy)
                    }
                }
            }
            .padding(4)
        } label: {
            Label(
                UpdateLocalization.text(ru: "Активные приглашения", en: "Active Invitations"),
                systemImage: "clock.badge"
            )
        }
    }

    private func vaultsView(_ team: SelectiveRemoteCloudTeam) -> some View {
        Form {
            Section(CloudAccessLocalization.text("Доступ к Vault", "Vault Access")) {
                Text(CloudAccessLocalization.text(
                    "Каталог доступа показывает состояние V1 и V2 отдельно от содержимого Team Vaults.",
                    "The Access directory shows V1 and V2 states separately from Team Vault contents."
                )).font(.caption).foregroundStyle(.secondary)
                ForEach(accessVaults) { vault in
                    HStack {
                        Text(vault.name)
                        Spacer()
                        Text(vault.formatState.rawValue).font(.caption).foregroundStyle(.secondary)
                        Button(CloudAccessLocalization.text("Доступ", "Access")) {
                            accessReference = try? .init(teamID: team.id, vaultID: vault.id,
                                                           resourceID: vault.id, kind: .vault)
                        }
                        .accessibilityLabel(CloudAccessLocalization.text("Доступ к Vault ", "Access to Vault ") + vault.name)
                        .accessibilityIdentifier("access-vault-\(vault.id.canonicalCloudString)")
                    }
                }
                if accessVaults.isEmpty && !accessVaultLoading && accessVaultError == nil {
                    Text(CloudAccessLocalization.text("Vault не найдены.", "No Vaults found."))
                        .foregroundStyle(.secondary)
                }
                if let accessVaultError { Text(accessVaultError).foregroundStyle(.orange) }
                if accessVaultLoading { ProgressView().controlSize(.small) }
                if accessVaultCursor != nil {
                    Button(CloudAccessLocalization.text("Следующие 50", "Next 50")) {
                        Task { await loadAccessVaults(teamID: team.id, reset: false) }
                    }.disabled(accessVaultLoading)
                }
            }
            Section("Team Vaults") {
                ForEach(vaults) { vault in
                    sharedVaultRow(vault, team: team)
                }
            }

            if team.role == .owner || team.role == .admin {
                Section(UpdateLocalization.text(ru: "Новое хранилище", en: "New Shared Vault")) {
                    TextField(UpdateLocalization.text(ru: "Название Vault", en: "Vault Name"), text: $newVaultName)
                    Button(UpdateLocalization.text(ru: "Создать Vault", en: "Create Vault")) {
                        createVault(team)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || normalized(newVaultName).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func sharedVaultRow(_ vault: SelectiveRemoteCloudSharedVault, team: SelectiveRemoteCloudTeam) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if renamingVaultID == vault.id {
                    TextField(UpdateLocalization.text(ru: "Название Vault", en: "Vault Name"), text: $vaultNameDraft)
                        .textFieldStyle(.roundedBorder)
                } else {
                    Label(vault.name, systemImage: "lock.square.stack.fill")
                }
                Spacer()
                Text("r\(vault.revision) · k\(vault.keyGeneration)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack {
                if renamingVaultID == vault.id {
                    Button(UpdateLocalization.text(ru: "Сохранить", en: "Save")) {
                        renameVault(vault, team: team)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(normalized(vaultNameDraft).isEmpty || isBusy)
                    Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel")) {
                        renamingVaultID = nil
                        vaultNameDraft = ""
                    }
                } else {
                    Button(UpdateLocalization.text(ru: "Открыть хосты", en: "Open Hosts")) {
                        onOpenHosts(.init(teamID: team.id, title: "\(team.name) · \(vault.name)", vaultID: vault.id))
                    }
                    Menu {
                        Button(UpdateLocalization.text(ru: "Синхронизировать", en: "Synchronize"),
                               systemImage: "arrow.triangle.2.circlepath") {
                            synchronizeVault(vault)
                        }
                        .disabled(isBusy || synchronizingVaultID != nil)
                        if team.role == .owner || team.role == .admin {
                            Button(UpdateLocalization.text(ru: "Переименовать", en: "Rename"), systemImage: "pencil") {
                                renamingVaultID = vault.id
                                vaultNameDraft = vault.name
                            }
                            .disabled(isBusy)
                        }
                    } label: {
                        Label(UpdateLocalization.text(ru: "Действия", en: "Actions"), systemImage: "ellipsis.circle")
                    }
                    .fixedSize()
                    .accessibilityLabel(UpdateLocalization.text(ru: "Действия с Vault", en: "Vault Actions"))
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 3)
    }

    private func reload() {
        Task { await loadTeams() }
    }

    @MainActor
    private func loadTeams(preferredID: UUID? = nil) async {
        guard sessionActive else { return }
        let requestID = UUID()
        teamListRequestID = requestID
        isLoadingTeams = true
        teamListError = nil
        defer {
            if teamListRequestID == requestID {
                isLoadingTeams = false
                isBusy = false
            }
        }
        do {
            async let loadedInvitations = client.pendingTeamInvitations(endpoint: endpoint)
            let teamResult = try await client.teams(endpoint: endpoint)
            guard sessionActive, teamListRequestID == requestID, !Task.isCancelled else { return }
            teams = teamResult.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            let previous = selectedTeamID
            let proposed = preferredID ?? previous ?? UUID(uuidString: rememberedTeamID)
            let selection = teams.first { $0.id == proposed }?.id ?? teams.first?.id
            selectedTeamID = selection
            if let selection {
                rememberedTeamID = selection.uuidString
            }
            if selection == previous { await loadSelectedTeam() }
            guard sessionActive, teamListRequestID == requestID, !Task.isCancelled else { return }
            do {
                let invitationResult = try await loadedInvitations
                guard sessionActive, teamListRequestID == requestID, !Task.isCancelled else { return }
                pendingInvitations = invitationResult.sorted {
                    ($0.teamName ?? "").localizedCaseInsensitiveCompare($1.teamName ?? "") == .orderedAscending
                }
            } catch {
                guard sessionActive, teamListRequestID == requestID, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        } catch {
            guard sessionActive, teamListRequestID == requestID, !Task.isCancelled else { return }
            teamListError = error.localizedDescription
        }
    }

    @MainActor
    private func loadSelectedTeam() async {
        guard sessionActive, let team = selectedTeam, !Task.isCancelled else { return }
        if detailTeamID != team.id {
            resetTeamDetail()
            detailTeamID = team.id
            rememberedTeamID = team.id.uuidString
            if team.role != .owner, invitationRole == .admin { invitationRole = .viewer }
        }
        let requestID = UUID()
        detailRequestID = requestID
        defer {
            if detailRequestID == requestID { isBusy = false }
        }

        async let memberLoad: Void = loadMembers(team, reset: true)
        async let vaultLoad: Void = loadVaultDirectory(teamID: team.id, requestID: requestID)
        async let accessLoad: Void = loadAccessVaults(teamID: team.id, reset: true)
        if team.role == .owner || team.role == .admin {
            do {
                let result = try await client.teamInvitations(endpoint: endpoint, teamID: team.id)
                guard isCurrentTeam(team.id, requestID: requestID) else { return }
                invitations = result
            } catch {
                guard isCurrentTeam(team.id, requestID: requestID) else { return }
                errorMessage = error.localizedDescription
            }
        } else {
            invitations = []
        }
        _ = await (memberLoad, vaultLoad, accessLoad)
    }

    private func isCurrentTeam(_ teamID: UUID, requestID: UUID) -> Bool {
        sessionActive && selectedTeamID == teamID && detailRequestID == requestID && !Task.isCancelled
    }

    @MainActor
    private func loadVaultDirectory(teamID: UUID, requestID: UUID) async {
        guard isCurrentTeam(teamID, requestID: requestID) else { return }
        hostDirectory = .loading
        do {
            let result = try await client.sharedVaults(endpoint: endpoint, teamID: teamID)
            guard isCurrentTeam(teamID, requestID: requestID) else { return }
            vaults = result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            hostDirectory = .available(vaults)
        } catch {
            guard isCurrentTeam(teamID, requestID: requestID) else { return }
            vaults = []
            hostDirectory = .failure(error)
        }
    }

    @MainActor
    private func loadAccessVaults(teamID: UUID, reset: Bool) async {
        guard sessionActive, selectedTeamID == teamID, reset || !accessVaultLoading else { return }
        let requestID = UUID()
        accessVaultRequestID = requestID
        accessVaultLoading = true
        if reset {
            accessVaults = []
            accessVaultCursor = nil
            accessVaultError = nil
        }
        let requestedCursor = reset ? nil : accessVaultCursor
        defer { if accessVaultRequestID == requestID { accessVaultLoading = false } }
        do {
            let page = try await SelectiveRemoteCloudAccessClient(client: client).vaults(
                teamID: teamID, session: .init(endpoint: endpoint), cursor: requestedCursor
            )
            guard sessionActive, selectedTeamID == teamID, accessVaultRequestID == requestID else { return }
            accessVaults = reset ? page.rows : accessVaults + page.rows
            accessVaultCursor = page.nextCursor
            accessVaultError = nil
        } catch {
            guard sessionActive, selectedTeamID == teamID, accessVaultRequestID == requestID else { return }
            accessVaultError = error.localizedDescription
        }
    }

    @MainActor
    private func loadMembers(_ team: SelectiveRemoteCloudTeam, reset: Bool) async {
        guard sessionActive, selectedTeamID == team.id else { return }
        let requestedSearch = memberSearch
        let requestedRole = memberRoleFilter
        let requestedCursor = reset ? nil : memberNextCursor
        let requestID = UUID()
        memberRequestID = requestID
        isLoadingMembers = true
        defer {
            if memberRequestID == requestID { isLoadingMembers = false }
        }
        do {
            let page = try await client.teamMembersPage(
                endpoint: endpoint,
                teamID: team.id,
                search: requestedSearch,
                role: SelectiveRemoteCloudTeamRole(rawValue: requestedRole),
                limit: 50,
                cursor: requestedCursor
            )
            guard sessionActive, selectedTeamID == team.id, memberRequestID == requestID,
                  !Task.isCancelled else { return }
            members = reset ? page.members : members + page.members
            memberNextCursor = page.nextCursor
            memberTotal = page.total
        } catch {
            guard sessionActive, selectedTeamID == team.id, memberRequestID == requestID,
                  !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func createTeam() {
        let name = normalized(newTeamName)
        guard !name.isEmpty else { return }
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                let team = try await client.createTeam(endpoint: endpoint, name: name)
                guard sessionActive else { return }
                newTeamName = ""
                statusMessage = .teamCreated
                onInventoryChanged()
                await loadTeams(preferredID: team.id)
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
                isBusy = false
            }
        }
    }

    private func invite(_ team: SelectiveRemoteCloudTeam) {
        let username = normalized(invitationUsername)
        guard !username.isEmpty else { return }
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                _ = try await client.inviteTeamMember(
                    endpoint: endpoint,
                    teamID: team.id,
                    username: username,
                    role: invitationRole
                )
                guard sessionActive else { return }
                invitationUsername = ""
                latestInvitationURL = nil
                statusMessage = .usernameInvited
                await loadSelectedTeam()
                guard sessionActive else { return }
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func createInvitationLink(_ team: SelectiveRemoteCloudTeam) {
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                let invitation = try await client.createTeamInvitationLink(
                    endpoint: endpoint,
                    teamID: team.id,
                    role: invitationRole
                )
                guard sessionActive else { return }
                guard let url = invitation.acceptanceURL else {
                    throw SelectiveRemoteCloudError.invalidResponse
                }
                latestInvitationURL = url
                statusMessage = .linkCreated
                await loadSelectedTeam()
                guard sessionActive else { return }
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func inviteByEmail(_ team: SelectiveRemoteCloudTeam) {
        let email = normalized(invitationEmail).lowercased()
        guard !email.isEmpty else { return }
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                _ = try await client.inviteTeamMember(endpoint: endpoint, teamID: team.id, email: email, role: invitationRole)
                guard sessionActive else { return }
                invitationEmail = ""
                statusMessage = .emailInvited
                await loadSelectedTeam()
                guard sessionActive else { return }
            } catch { guard sessionActive else { return }; errorMessage = error.localizedDescription }
            isBusy = false
        }
    }

    private func accept(_ invitation: SelectiveRemoteCloudTeamInvitation) {
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                _ = try await client.acceptTeamInvitation(endpoint: endpoint, invitationID: invitation.id)
                guard sessionActive else { return }
                statusMessage = .invitationAccepted
                onInventoryChanged()
                await loadTeams(preferredID: invitation.teamID)
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
                isBusy = false
            }
        }
    }

    private func cancel(_ invitation: SelectiveRemoteCloudTeamInvitation) {
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                try await client.cancelTeamInvitation(
                    endpoint: endpoint,
                    teamID: invitation.teamID,
                    invitationID: invitation.id
                )
                guard sessionActive else { return }
                if invitation.type == .link { latestInvitationURL = nil }
                statusMessage = .invitationRevoked
                await loadSelectedTeam()
                guard sessionActive else { return }
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func copyInvitationLink(_ value: String) {
        guard sessionActive else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func invitationTitle(_ invitation: SelectiveRemoteCloudTeamInvitation) -> String {
        switch invitation.type {
        case .username:
            "@\(invitation.targetUsername ?? "")"
        case .link:
            UpdateLocalization.text(ru: "Одноразовая ссылка", en: "Single-use link")
        case .email:
            UpdateLocalization.text(ru: "Прежнее email-приглашение", en: "Legacy email invitation")
        }
    }

    private func createVault(_ team: SelectiveRemoteCloudTeam) {
        let name = normalized(newVaultName)
        guard !name.isEmpty else { return }
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                _ = try await client.createSharedVault(endpoint: endpoint, teamID: team.id, name: name)
                guard sessionActive else { return }
                newVaultName = ""
                statusMessage = .vaultCreated
                onInventoryChanged()
                await loadSelectedTeam()
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
                isBusy = false
            }
        }
    }

    private func synchronizeVault(_ vault: SelectiveRemoteCloudSharedVault) {
        guard sessionActive else { return }
        guard let deviceID = UUID(uuidString: storedDeviceID),
              deviceID.isSelectiveRemoteCloudUUID
        else {
            errorMessage = UpdateLocalization.text(
                ru: "Сначала войдите в Cloud на этом Mac и зарегистрируйте устройство.",
                en: "Sign in to Cloud on this Mac and register the device first."
            )
            return
        }
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            synchronizingVaultID = vault.id
            errorMessage = nil
            defer {
                if sessionActive {
                    synchronizingVaultID = nil
                    isBusy = false
                }
            }
            do {
                let report = try await SelectiveRemoteTeamVaultAutoSync.shared.synchronizeOnce(
                    endpoint: endpoint,
                    deviceID: deviceID
                )
                guard sessionActive else { return }
                if report.failures > 0 || report.pendingWrappers > 0 || report.rotations > 0 {
                    let detail = report.lastFailure.map { " \($0)" } ?? ""
                    errorMessage = UpdateLocalization.text(
                        ru: "Синхронизация завершена не полностью: ошибок \(report.failures), ожидают wrapper \(report.pendingWrappers), требуют ротации \(report.rotations).",
                        en: "Synchronization was incomplete: \(report.failures) failures, \(report.pendingWrappers) pending wrappers, \(report.rotations) rotations required."
                    ) + detail
                } else {
                    statusMessage = .synchronized(
                        received: report.synchronizedVaults,
                        uploaded: report.uploadedVaults,
                        granted: report.wrappersGranted
                    )
                }
                await loadSelectedTeam()
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func renameVault(
        _ vault: SelectiveRemoteCloudSharedVault,
        team: SelectiveRemoteCloudTeam
    ) {
        let name = normalized(vaultNameDraft)
        guard !name.isEmpty else { return }
        CloudManagementActionQueue.enqueue(whileActive: { sessionActive }) {
            isBusy = true
            errorMessage = nil
            do {
                _ = try await client.renameSharedVault(
                    endpoint: endpoint,
                    teamID: team.id,
                    vaultID: vault.id,
                    name: name
                )
                guard sessionActive else { return }
                renamingVaultID = nil
                vaultNameDraft = ""
                statusMessage = .vaultRenamed
                onInventoryChanged()
                await loadSelectedTeam()
            } catch {
                guard sessionActive else { return }
                errorMessage = error.localizedDescription
                isBusy = false
            }
        }
    }

    private func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func roleTitle(_ role: SelectiveRemoteCloudTeamRole) -> String {
        role.displayRoleTitle()
    }
}
