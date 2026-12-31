import AppKit
import SwiftUI

extension View {
    func appErrorAlert(
        _ error: AppErrorPresentation?,
        dismiss: @escaping () -> Void,
        revealLog: (() -> Void)?,
        owner: NSWindow?,
        openSystemSettings: @escaping @MainActor () async -> Void
    ) -> some View {
        alert(UpdateLocalization.text(ru: "Ошибка", en: "Error"), isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { dismiss() } }
        ), presenting: error) { item in
            Button("OK", role: .cancel) {}
            if item.offersLocalNetworkSettings {
                Button(UpdateLocalization.text(ru: "Системные настройки…", en: "System Settings…")) {
                    let parent = NSApp.keyWindow?.sheetParent ?? owner
                    RDPSystemSettings.afterDismissal(of: parent?.attachedSheet, perform: openSystemSettings)
                }
            }
            if let revealLog {
                Button(UpdateLocalization.text(ru: "Показать журнал", en: "Show Log"), action: revealLog)
            }
        } message: { item in
            Text(verbatim: item.message)
        }
    }
}

@MainActor
enum RDPSystemSettings {
    // Hand off after the alert restores its owner's focus. Do not wait on a later sheet.
    static func afterDismissal(of sheet: NSWindow?, perform: @escaping @MainActor () async -> Void) {
        Task { @MainActor in
            if let parent = sheet?.sheetParent {
                // Swift 6.0 cannot send Notification across the main actor boundary.
                let ended = NotificationCenter.default.notifications(
                    named: NSWindow.didEndSheetNotification, object: parent
                ).map { @Sendable _ in () }
                for await _ in ended { break }
            }
            await perform()
        }
    }

    static func open() async -> Bool {
        guard NSApp.isActive else { return false }
        let settings = URL(fileURLWithPath: "/System/Applications/System Settings.app", isDirectory: true)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        guard let target = try? await NSWorkspace.shared.openApplication(at: settings, configuration: configuration)
        else { return false }
        if target.isActive { return true }
        // Never reclaim focus if the user has already switched to a third application.
        guard NSApp.isActive else { return false }
        NSApp.yieldActivation(to: target)
        return target.activate()
    }
}

private struct CloudProfileShareSelection: Identifiable {
    let id = UUID()
    let profile: ConnectionProfile
    let delivery: SelectiveRemoteTeamMutationDelivery
}

enum ProfileTab: String, CaseIterable, Identifiable {
    static func available(for type: ConnectionType) -> [ProfileTab] {
        switch type {
        case .rdp:
            [.general, .display, .devices, .folders, .security]
        case .ssh:
            [.general, .authentication, .route, .automation, .terminal, .sftp, .forwarding, .security]
        case .telnet, .serial:
            [.general, .terminal]
        }
    }

    case general = "Основные"
    case authentication = "Аутентификация"
    case route = "Маршрут"
    case display = "Дисплеи"
    case devices = "Устройства и звук"
    case folders = "Папки"
    case terminal = "Терминал"
    case automation = "Автоматизация"
    case sftp = "SFTP"
    case forwarding = "Туннели"
    case security = "Безопасность"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .authentication: "key.viewfinder"
        case .route: "point.3.connected.trianglepath.dotted"
        case .display: "display.2"
        case .devices: "headphones"
        case .folders: "folder"
        case .terminal: "terminal"
        case .automation: "gearshape.2"
        case .sftp: "folder.badge.gearshape"
        case .forwarding: "arrow.left.arrow.right"
        case .security: "lock.shield"
        }
    }
}

// A tab belongs to a profile, including during the render before onChange runs.
// Never carry the outgoing host's live SFTP or Terminal view into a new profile.
struct ProfileTabHistory {
    private var tabs: [UUID: ProfileTab] = [:]
    // A shared workspace can be showing a different remote tab even if this
    // profile is still selected. Only explicit SFTP selections renew the request.
    private(set) var sftpSelectionID = UUID()

    subscript(id: UUID) -> ProfileTab { tabs[id] ?? .general }

    private func key(_ id: UUID) -> String {
        "SelectiveRemote.profile.lastTab.v1.\(id.uuidString)"
    }

    mutating func select(_ tab: ProfileTab, for id: UUID, defaults: UserDefaults) {
        if tab == .sftp { sftpSelectionID = UUID() }
        tabs[id] = tab
        defaults.set(tab.rawValue, forKey: key(id))
    }

    mutating func restore(_ id: UUID, type: ConnectionType, defaults: UserDefaults) {
        let candidate = tabs[id] ?? defaults.string(forKey: key(id)).flatMap(ProfileTab.init(rawValue:)) ?? .general
        guard ProfileTab.available(for: type).contains(candidate) else {
            select(.general, for: id, defaults: defaults)
            return
        }
        tabs[id] = candidate
    }
}

enum MainArea: String, CaseIterable, Identifiable {
    case connectionCenter = "Connection Center"
    case worksets = "Worksets"
    case hosts = "Hosts"
    case ssh = "SSH"
    case terminal = "Терминал"
    case sftp = "SFTP"
    case forwarding = "Forwarding"
    case snippets = "Сниппеты"
    case sessionLogs = "Session Logs"
    case activity = "Журнал"
    case diagnostics = "Диагностика"
    case keychain = "Keychain"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .connectionCenter: UpdateLocalization.text(
            ru: "Центр подключений",
            en: "Connection Center"
        )
        case .worksets: UpdateLocalization.text(ru: "Рабочие наборы", en: "Worksets")
        case .hosts: UpdateLocalization.text(ru: "Хосты", en: "Hosts")
        case .ssh: "SSH"
        case .terminal: UpdateLocalization.text(ru: "Терминал", en: "Terminal")
        case .sftp: UpdateLocalization.text(ru: "Файлы SFTP", en: "SFTP")
        case .forwarding: UpdateLocalization.text(ru: "Туннели", en: "Forwarding")
        case .snippets: UpdateLocalization.text(ru: "Сниппеты", en: "Snippets")
        case .sessionLogs: UpdateLocalization.text(
            ru: "Журналы сессий",
            en: "Session Logs"
        )
        case .activity: UpdateLocalization.text(ru: "Журнал", en: "Activity")
        case .diagnostics: UpdateLocalization.text(ru: "Диагностика", en: "Diagnostics")
        case .keychain: UpdateLocalization.text(ru: "Связка ключей", en: "Keychain")
        }
    }

    var systemImage: String {
        switch self {
        case .connectionCenter: "point.3.connected.trianglepath.dotted"
        case .worksets: "square.grid.2x2"
        case .hosts: "server.rack"
        case .snippets: "curlybraces"
        case .sessionLogs: "doc.text.magnifyingglass"
        case .activity: "clock.arrow.circlepath"
        case .ssh: "network"
        case .terminal: "terminal"
        case .sftp: "folder.badge.gearshape"
        case .diagnostics: "stethoscope"
        case .keychain: "key.viewfinder"
        case .forwarding: "arrow.left.arrow.right"
        }
    }
}

private enum HostScope: String, CaseIterable, Identifiable {
    case personal
    case team

    var id: String { rawValue }

    var title: String {
        switch self {
        case .personal: HostScopeLabels.personal
        case .team: HostScopeLabels.team
        }
    }
}

private enum PersonalHostCollectionSurface: String {
    case sidebar
    case navigator
}

private struct SFTPWorkspaceSidebarStatus: View {
    @ObservedObject var workspace: SFTPWorkspaceModel

    var body: some View {
    if workspace.activeRemoteCount > 0 {
        Image(systemName: "circle.fill")
            .font(.system(size: 7))
            .foregroundStyle(.green)
    }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var language = AppLanguageStore.shared
    @EnvironmentObject private var appAppearance: AppAppearanceStore
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var syncPresentation = SyncPresentationStore.shared
    @ObservedObject private var notificationCenter = MacNotificationCenter.shared
    @StateObject private var terminalAppearance = TerminalAppearanceStore()
    @StateObject private var snippets = TerminalCommandHistoryStore.shared
    @StateObject private var teamHosts = SelectiveRemoteTeamHostStore.shared
    @StateObject private var teamSnippets = SelectiveRemoteTeamSnippetStore.shared
    @State private var profileTabs = ProfileTabHistory()
    private var selectedTab: ProfileTab {
        get { profileTabs[profile.id] }
        nonmutating set {
            profileTabs.select(newValue, for: profile.id, defaults: NativeCloudWorkspace.current.defaults)
        }
    }
    @State private var mainArea = MainArea.hosts
    @State private var hostScope = HostScope(rawValue:
        NativeCloudWorkspace.current.defaults.string(forKey: "SelectiveRemote.host-shelf.scope.v1") ?? ""
    ) ?? .personal
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var terminalFocusMode = false
    @State private var showsCaptureDiagnostics = false
    @State private var showsSSHKeyGenerator = false
    @State private var showsSSHDiagnostics = false
    @State private var showsAppearanceSettings = false
    @State private var usesCompactTitlebarActions = true
    @State private var showsNotifications = false
    @State private var notificationAccountEndpoint: String?
    @State private var notificationAccountID: UUID?
    @State private var pairedDeviceProofsInFlight: Set<UUID> = []
    @State private var profileToShare: CloudProfileShareSelection?
    @State private var personalHostPendingDeletion: ConnectionProfile?
    @State private var showsPersonalFolderCreator = false
    @State private var newPersonalFolderName = ""
    @State private var newPersonalFolderParent = ""
    @State private var teamHostsRoute: SelectiveRemoteTeamHostsRoute?
    @State private var teamHostsRouteEpoch: UUID?
    @State private var showsDeviceTrust = false
    @State private var showsCloudOnboarding = false
    @State private var showsSyncCenter = false
    @State private var opensCloudSettingsAfterSyncCenterDismissal = false
    @State private var diagnosticsCloudSyncRequestID: UUID?
    @State private var cloudSessionAvailable = false
    @State private var cloudSessionAvailabilityRequest = UUID()
    @AppStorage("SelectiveRemote.legacy-host-warning-dismissed.v1", store: NativeCloudWorkspace.current.defaults)
    private var dismissedLegacyHostWarning = ""
    @State private var legacyHostWarning: LegacyHostWarning?
    @State private var legacyHostCheckInFlight = false
    @State private var showsLegacyHostWarning = false
    @State private var teamHostSearchText = ""
    @State private var selectedTeamHostID = NativeCloudWorkspace.current.defaults
        .string(forKey: "SelectiveRemote.host-shelf.team-selection.v1")
        .flatMap(UUID.init(uuidString:))
    @State private var requestedTeamHostAction: SelectiveRemoteTeamHostActionRequest?
    @State private var hostScopePresentationID = UUID()
    @State private var personalHostSidebarPresentationID = UUID()
    @State private var personalHostNavigatorPresentationID = UUID()
    @State private var expandedSidebarTeamIDs = Set(
        (NativeCloudWorkspace.current.defaults.stringArray(
            forKey: "SelectiveRemote.sidebar-team-host.expanded-teams.v1"
        ) ?? []).compactMap { UUID(uuidString: $0) }
    )
    @State private var expandedSidebarTeamFolderIDs = Set(
        NativeCloudWorkspace.current.defaults.stringArray(
            forKey: "SelectiveRemote.sidebar-team-host.expanded-folders.v1"
        ) ?? []
    )
    @AppStorage("SelectiveRemote.team-host.display-mode.v1", store: NativeCloudWorkspace.current.defaults)
    private var teamHostDisplayMode = ProfileCollectionDisplayMode.list
    @AppStorage("SelectiveRemote.team-host.sort-mode.v1", store: NativeCloudWorkspace.current.defaults)
    private var teamHostSortMode = SelectiveRemoteTeamHostSortMode.manual
    @AppStorage(SelectiveRemoteTeamHostVaultFilter.preferenceKey, store: NativeCloudWorkspace.current.defaults)
    private var selectedTeamVaultsRaw = ""
    @State private var personalHostDropTargetID: UUID?
    @State private var sidebarTeamDropTargetID: String?
    @State private var sidebarTeamMutationInProgress = false
    @AppStorage("SelectiveRemote.personal-host.navigator-visible.v1", store: NativeCloudWorkspace.current.defaults)
    private var personalHostNavigatorVisible = true
    @AppStorage("SelectiveRemote.team-host.navigator-visible.v1", store: NativeCloudWorkspace.current.defaults)
    private var teamHostNavigatorVisible = true
    @AppStorage("SelectiveRemote.personal-host.detail-visible.v1", store: NativeCloudWorkspace.current.defaults)
    private var personalHostDetailVisible = true
    @AppStorage("SelectiveRemote.sidebar-host-quick-access-visible.v1", store: NativeCloudWorkspace.current.defaults)
    private var sidebarHostQuickAccessVisible = true
    @AppStorage("SelectiveRemote.sidebar.connections-only.v1", store: NativeCloudWorkspace.current.defaults)
    private var sidebarConnectionsOnly = false
    @AppStorage("SelectiveRemote.sidebar.workspace-expanded.v1", store: NativeCloudWorkspace.current.defaults)
    private var sidebarWorkspaceExpanded = true
    @State private var expandedPersonalFolderIDs = Set(
        NativeCloudWorkspace.current.defaults.stringArray(
            forKey: "SelectiveRemote.personal-host.expanded-folders.v1"
        ) ?? []
    )
    @AppStorage("SelectiveRemote.cloud.endpoint.v1", store: NativeCloudWorkspace.current.defaults)
    private var cloudEndpoint = SelectiveRemoteCloudEndpoint.production
    @AppStorage("SelectiveRemote.cloud.device-id.v1", store: NativeCloudWorkspace.current.defaults)
    private var cloudDeviceID = ""

    private let cloudClient = SelectiveRemoteCloudAPIClient()

    private let primaryMainAreas: [MainArea] = [
        .connectionCenter, .worksets, .hosts, .ssh, .terminal, .sftp, .forwarding, .snippets,
    ]
    private let secondaryMainAreas: [MainArea] = [
        .sessionLogs, .activity, .diagnostics, .keychain,
    ]

    private var showsHostQuickAccess: Bool {
        sidebarConnectionsOnly || sidebarHostQuickAccessVisible
    }

    private var sidebarModeButton: some View {
        Button {
            sidebarConnectionsOnly.toggle()
        } label: {
            Label(
                sidebarConnectionsOnly
                    ? UpdateLocalization.text(ru: "Показать разделы", en: "Show Sections")
                    : UpdateLocalization.text(ru: "Только подключения", en: "Connections Only"),
                systemImage: sidebarConnectionsOnly ? "sidebar.left" : "list.bullet"
            )
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .help(sidebarConnectionsOnly
            ? UpdateLocalization.text(ru: "Показать разделы", en: "Show Sections")
            : UpdateLocalization.text(ru: "Только подключения", en: "Connections Only"))
        .accessibilityIdentifier("sidebar.connections-only")
    }

    private var profile: ConnectionProfile { model.selectedProfile }
    private var profileBinding: Binding<ConnectionProfile> {
        Binding(
            get: { model.selectedProfile },
            set: { model.updateSelectedProfile($0) }
        )
    }
    private var availableTabs: [ProfileTab] {
        ProfileTab.available(for: profile.connectionType)
    }
    private var cameraSelectionBinding: Binding<String> {
        Binding(
            get: { model.cameraSelectionToken },
            set: { model.setCameraSelectionToken($0) }
        )
    }
    private var rdpWindowModeBinding: Binding<RDPWindowMode> {
        Binding(
            get: { profile.rdpWindowMode },
            set: { mode in
                model.mutateSelectedProfile {
                    $0.rdpWindowMode = mode
                    $0.startFullScreen = mode == .fullScreen
                }
            }
        )
    }

    var body: some View { notificationLifecycle(mainContent) }

    private var mainContent: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(
                    min: 260,
                    ideal: 300,
                    max: 380
                )
        } detail: {
            detail
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width <= 1_200
        } action: { compact in
            usesCompactTitlebarActions = compact
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                SelectiveRemoteWorkspaceActions(
                    model: model,
                    sftpWorkspace: model.sftpWorkspace,
                    compact: usesCompactTitlebarActions,
                    openWorksets: { setMainArea(.worksets) },
                    openConnectionCenter: { setMainArea(.connectionCenter) }
                )
            }
        }
        .background {
            AppWindowBackdrop(appearance: appAppearance.snapshot)
                .ignoresSafeArea()
        }
        .preferredColorScheme(appAppearance.theme.colorScheme)
        .appTextSize(appAppearance.textSize)
        .controlSize(appAppearance.density.controlSize)
        .tint(.accentColor)
        .onAppear { refreshLegacyHostWarning() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            refreshLegacyHostWarning()
        }
        .confirmationDialog(
            UpdateLocalization.text(ru: "Удалить Host?", en: "Delete Host?"),
            isPresented: Binding(
                get: { personalHostPendingDeletion != nil },
                set: { if !$0 { personalHostPendingDeletion = nil } }
            ),
            presenting: personalHostPendingDeletion
        ) { profile in
            Button(UpdateLocalization.text(ru: "Удалить", en: "Delete"), role: .destructive) {
                model.selectProfile(profile.id)
                model.deleteSelectedProfile()
                personalHostPendingDeletion = nil
            }
            Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), role: .cancel) {}
        } message: { profile in
            Text(profile.friendlyName)
        }
        .onChange(of: hostScope) { _, scope in
            NativeCloudWorkspace.current.defaults.set(
                scope.rawValue, forKey: "SelectiveRemote.host-shelf.scope.v1"
            )
        }
        .onChange(of: selectedTeamHostID) { _, id in
            NativeCloudWorkspace.current.defaults.set(
                id?.uuidString,
                forKey: "SelectiveRemote.host-shelf.team-selection.v1"
            )
        }
        .alert(UpdateLocalization.text(ru: "Не удалось подтвердить выход из Cloud", en: "Cloud sign-out could not be confirmed"),
               isPresented: Binding(
                get: { syncPresentation.unconfirmedSessionCleanup },
                set: { if !$0 { syncPresentation.acknowledgeUnconfirmedSessionCleanup() } }
               )) {
            Button("OK", role: .cancel) { syncPresentation.acknowledgeUnconfirmedSessionCleanup() }
        } message: {
            Text(SelectiveRemoteCloudError.logoutUnconfirmed.localizedDescription)
        }
        .appErrorAlert(
            model.presentedError,
            dismiss: { model.errorMessage = nil },
            revealLog: model.sessionLogURL == nil ? nil : { model.revealSessionLog() },
            owner: model.mainWorkspaceWindow,
            openSystemSettings: {
                guard !(await RDPSystemSettings.open()) else { return }
                model.statusMessage = UpdateLocalization.text(
                    ru: "Откройте вручную «Системные настройки → Конфиденциальность и безопасность → Локальная сеть».",
                    en: "Manually open System Settings → Privacy & Security → Local Network."
                )
            }
        )
        .alert(
            UpdateLocalization.text(
                ru: "Проверка после обновления",
                en: "Post-Update Check"
            ),
            isPresented: Binding(
                get: { model.postUpgradeHealthWarning != nil },
                set: {
                    if !$0 {
                        model.postUpgradeHealthWarning = nil
                    }
                }
            )
        ) {
            Button(UpdateLocalization.text(
                ru: "Открыть диагностику",
                en: "Open Diagnostics"
            )) {
                model.postUpgradeHealthWarning = nil
                setMainArea(.diagnostics)
            }
            Button("OK", role: .cancel) {
                model.postUpgradeHealthWarning = nil
            }
        } message: {
            Text(model.postUpgradeHealthWarning ?? "")
        }
        .sheet(isPresented: $model.quickConnectPresented) {
            QuickConnectView(
                worksets: model.worksets,
                onOpenProfile: { profileID, action in
                    let matches = model.profiles.filter { $0.id == profileID }
                    guard matches.count == 1, action.isSupported(by: matches[0].connectionType) else { return }
                    if model.selectedProfileID != profileID { model.selectProfile(profileID) }
                    guard model.selectedProfileID == profileID else { return }
                    personalHostDetailVisible = true
                    openPersonalHosts()
                    switch action {
                    case .terminal: selectedTab = .terminal
                    case .sftp: selectedTab = .sftp
                    case .connect: model.connect()
                    }
                },
                onOpenSSH: openQuickConnectSSH
            )
            .environmentObject(model)
        }
        .sheet(item: $model.knownHostRecoveryCandidate) { candidate in
            KnownHostRecoverySheet(
                candidate: candidate,
                isWorking: model.knownHostRecoveryWorking,
                onCancel: { model.cancelKnownHostRecovery() },
                onConfirm: { model.confirmKnownHostRecovery(candidateID: candidate.id) }
            )
        }
        .sheet(isPresented: $showsCaptureDiagnostics) {
            CaptureDiagnosticsView(
                cameraSelectionMode: profile.cameraSelectionMode,
                selectedCameraID: profile.cameraDeviceID,
                cameraSelectionDescription: model.cameraSelectionDescription,
                cameraQuality: profile.cameraQuality,
                cameraCount: model.cameras.count,
                redirectsCamera: profile.redirectCamera,
                redirectsMicrophone: profile.redirectMicrophone
            )
        }
        .sheet(isPresented: $showsSSHDiagnostics) {
            SSHDiagnosticsView(
                profile: profile,
                identity: model.selectedSSHKey,
                jumpHost: profile.sshJumpHostProfileID.flatMap { jumpID in
                    model.profiles.first(where: { $0.id == jumpID })
                }
            )
        }
        .sheet(isPresented: $showsSSHKeyGenerator) {
            SSHKeyGenerationView(
                touchIDPreset: profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey
            ) { request, session in
                model.generateSSHKey(request, session: session)
            }
        }
        .sheet(item: $profileToShare) { selection in
            SelectiveRemoteCloudProfileShareView(profile: selection.profile, openingDelivery: selection.delivery)
        }
        .sheet(isPresented: $showsPersonalFolderCreator) {
            personalFolderCreator
        }
        .onAppear {
            restoreProfileTab()
            refreshCloudSessionAvailability()
        }
        .onChange(of: profile.id) { _, _ in
            setTerminalFocusMode(false)
            restoreProfileTab()
        }
        .onChange(of: profile.connectionType) { _, _ in
            restoreProfileTab()
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != .terminal {
                setTerminalFocusMode(false)
            }
        }
        .onChange(of: model.requestedWorksetID, initial: true) { _, id in
            guard id != nil else { return }
            model.requestedWorksetID = nil
            setMainArea(.worksets)
        }
        .onChange(of: model.requestedSSHConsoleProfileID) { _, profileID in
            guard profileID == profile.id else { return }
            hostScope = .personal
            mainArea = .hosts
            selectedTab = .terminal
            model.consumeSSHConsoleNavigationRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteNewLocalTerminal)) { _ in
            openNewLocalTerminalTab()
        }
        .onChange(of: model.requestedTeamHostsRoute, initial: true) { _, route in
            guard let route, model.requestedTeamHostsRoute == route else { return }
            model.requestedTeamHostsRoute = nil
            openTeamHosts(route)
        }
        .sheet(isPresented: $showsDeviceTrust) {
            if let endpoint = try? SelectiveRemoteCloudEndpoint.normalized(cloudEndpoint) {
                SelectiveRemoteCloudDeviceTrustView(endpoint: endpoint, client: cloudClient)
            }
        }
        .sheet(isPresented: $showsCloudOnboarding, onDismiss: {
            refreshCloudSessionAvailability()
        }) {
            SelectiveRemoteCloudOnboardingSheet(model: model)
        }
        .sheet(isPresented: $showsSyncCenter, onDismiss: {
            guard opensCloudSettingsAfterSyncCenterDismissal else { return }
            opensCloudSettingsAfterSyncCenterDismissal = false
            // Opening Settings during sheet teardown can reenter AppKit focus layout.
            NativeCloudWorkspace.current.defaults.set("cloud", forKey: "SelectiveRemote.settings.selected-tab.v1")
            openSettings()
        }) {
            SyncCenterView(
                onOpenCloudSettings: {
                    opensCloudSettingsAfterSyncCenterDismissal = true
                    showsSyncCenter = false
                },
                onOpenCloudManagement: {
                    showsSyncCenter = false
                    openCloudManagement()
                },
                onReviewDevices: {
                    showsSyncCenter = false
                    openCloudDevices()
                },
                onOpenDiagnostics: {
                    showsSyncCenter = false
                    diagnosticsCloudSyncRequestID = UUID()
                    setMainArea(.diagnostics)
                }
            )
        }
    }

    private enum LegacyHostWarning: String, Sendable {
        case changed, unavailable
    }

    private func refreshLegacyHostWarning() {
        guard NativeCloudWorkspace.current.isLegacy, !legacyHostCheckInFlight else { return }
        legacyHostCheckInFlight = true
        Task {
            let result = await Task.detached(priority: .utility) { () -> LegacyHostWarning? in
                do {
                    return try LegacyProfileChangeDetector.hasChanges(NativeCloudWorkspace.current.defaults) ? .changed : nil
                } catch {
                    return .unavailable
                }
            }.value
            if result == nil, !dismissedLegacyHostWarning.isEmpty { dismissedLegacyHostWarning = "" }
            legacyHostWarning = result
            legacyHostCheckInFlight = false
        }
    }

    private func legacyHostWarningView(_ warning: LegacyHostWarning) -> some View {
        let title = warning == .changed
            ? UpdateLocalization.text(ru: "Старые профили изменились", en: "Legacy profiles changed")
            : UpdateLocalization.text(ru: "Старые профили не проверены", en: "Legacy profiles not checked")
        let message = warning == .changed
            ? UpdateLocalization.text(
                ru: "Данные подключений предыдущей версии изменились после обновления и не отображаются здесь. Откройте предыдущую версию, чтобы их просмотреть. Не редактируйте подключения одновременно в обеих версиях.",
                en: "Connection data from the previous version changed after the upgrade and is not shown here. Open the previous version to view it. Avoid editing connections in both versions at the same time."
              )
            : UpdateLocalization.text(
                ru: "Не удалось проверить изменения подключений в предыдущей версии. Закройте предыдущую версию и перезапустите приложение. Если сообщение сохранится, сохраните копию данных перед дальнейшими изменениями.",
                en: "Changes to connection data in the previous version could not be checked. Close the previous version and restart the app. If this message remains, keep a copy of your data before making further changes."
              )
        return HStack(spacing: 8) {
            Button {
                showsLegacyHostWarning = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(title).font(.callout.weight(.medium)).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("legacy-host-warning")
            .help(message)

            let hideLabel = UpdateLocalization.text(ru: "Скрыть предупреждение", en: "Hide warning")
            Button {
                dismissedLegacyHostWarning = warning.rawValue
            } label: {
                Label(hideLabel, systemImage: "xmark").labelStyle(.iconOnly)
                    .font(.caption)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .help(hideLabel)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        .alert(title, isPresented: $showsLegacyHostWarning) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(message)
        }
    }

    private func notificationLifecycle<V: View>(_ view: V) -> some View {
        view
            .task(id: cloudSessionAvailable) {
                await refreshNotificationSources()
                while cloudSessionAvailable && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(30)) }
                    catch { return }
                    await refreshNotificationSources()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionChanged)) { notification in
                if SelectiveRemoteCloudSessionTransition.invalidatesTeamManagement(notification)
                    || teamHostsRouteEpoch != currentCloudSessionEpoch {
                    clearTeamHostsRoute()
                }
                notificationAccountID = nil
                notificationCenter.setAccount(nil)
                refreshCloudSessionAvailability { _ in
                    Task { await refreshNotificationSources() }
                }
            }
            .onChange(of: showsNotifications) { _, visible in
                if visible { Task { await refreshNotificationSources() } }
            }
            .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionLost)) { _ in
                if teamHostsRouteEpoch != currentCloudSessionEpoch { clearTeamHostsRoute() }
            }
            .onChange(of: cloudEndpoint) { _, _ in
                clearTeamHostsRoute()
                notificationAccountEndpoint = nil
                notificationAccountID = nil
                notificationCenter.setAccount(nil)
                refreshCloudSessionAvailability { _ in
                    Task { await refreshNotificationSources() }
                }
            }
            .onChange(of: syncPresentation.personal) { _, snapshot in
                if notificationAccountID != nil &&
                    notificationAccountID == notificationCenter.currentAccountID {
                    notificationCenter.applySyncSnapshot(snapshot)
                }
            }
            .onChange(of: syncPresentation.team) { _, snapshot in
                if notificationAccountID != nil &&
                    notificationAccountID == notificationCenter.currentAccountID {
                    notificationCenter.applySyncSnapshot(snapshot)
                }
            }
    }

    private var notificationBell: some View {
        NotificationBellButton(attentionCount: notificationCenter.attentionCount,
                               english: language.selection.usesEnglish) {
            showsNotifications.toggle()
        }
        .popover(isPresented: $showsNotifications, arrowEdge: .top) {
            NotificationCenterView(center: notificationCenter, onOpen: openNotification)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if sidebarConnectionsOnly {
                HStack {
                    Text(UpdateLocalization.text(ru: "Подключения", en: "Connections"))
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    sidebarModeButton
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            } else {
                sidebarHeader
            }

            if let legacyHostWarning, dismissedLegacyHostWarning != legacyHostWarning.rawValue {
                legacyHostWarningView(legacyHostWarning)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            if showsHostQuickAccess {
                sidebarHostSearch
            }

            if !sidebarConnectionsOnly {
                sidebarSections
            }

            if showsHostQuickAccess {
                sidebarHostScopeSelector
            }

            if showsHostQuickAccess && hostScope == .personal {
                profileTagFilterBar
                profileCollection(surface: .sidebar)
                    .id("personal-sidebar-\(hostScopePresentationID)")
            } else if showsHostQuickAccess {
                teamHostSidebarCollection
                    .id("team-sidebar-\(hostScopePresentationID)")
            }

            if showsHostQuickAccess && !sidebarConnectionsOnly {
                sidebarHostActions
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 6) {
                let settings = UpdateLocalization.text(ru: "Настройки", en: "Settings")
                Button {
                    openSettings()
                } label: {
                    Label(settings, systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("\(settings) (⌘,)")
                .accessibilityIdentifier("sidebar.settings")
                CloudSyncMenu(
                    lifecycle: syncPresentation.aggregate,
                    hasSyncFailure: syncPresentation.hasUnresolvedFailure,
                    english: language.selection.usesEnglish,
                    cloudSessionAvailable: cloudSessionAvailable,
                    onCloud: { openCloudManagement() },
                    onSync: { showsSyncCenter = true }
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
        }
        .background {
            LinearGradient(
                colors: [
                    SelectiveRemoteWorkspaceChrome.accent.opacity(0.055),
                    Color(nsColor: .controlBackgroundColor).opacity(0.32),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(width: 1)
        }
    }

    private var sidebarHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    SelectiveRemoteWorkspaceChrome.accent,
                                    Color(red: 0.12, green: 0.52, blue: 0.46)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "network")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 29, height: 29)

                Text(AppBrand.name)
                    .font(.headline)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 6)
                sidebarModeButton
                notificationBell
                Button {
                    showsAppearanceSettings.toggle()
                } label: {
                    Label(UpdateLocalization.text(ru: "Оформление", en: "Appearance"), systemImage: "paintpalette")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                // This is an auxiliary mouse action, not the primary action of
                // the window. Excluding it from the key-view loop prevents
                // macOS from painting it as selected immediately after launch.
                .focusable(false)
                .help(UpdateLocalization.text(ru: "Оформление приложения и терминала",
                                              en: "App and Terminal Appearance"))
                .popover(isPresented: $showsAppearanceSettings, arrowEdge: .top) {
                    TerminalAppearanceView(
                        store: terminalAppearance,
                        appAppearance: appAppearance
                    )
                }
            }

            if model.availableUpdateVersion != nil || model.showsUpdatePopover {
                let version = model.availableUpdateVersion
                Button {
                    model.showsUpdatePopover.toggle()
                } label: {
                    Label {
                        Text(
                            model.updateOperationDescription ?? version.map { version in
                                UpdateLocalization.text(ru: "Обновление \(version)", en: "Update \(version)")
                            } ?? UpdateLocalization.text(ru: "Обновления", en: "Updates")
                        )
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    } icon: {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    .font(.caption.bold())
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .focusable(false)
                .layoutPriority(1)
                .help(
                    UpdateLocalization.text(ru: "Обновления Selective Remote",
                                            en: "Selective Remote Updates")
                )
                .popover(isPresented: $model.showsUpdatePopover, arrowEdge: .bottom) {
                    UpdateExperiencePopover(model: model)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.2),
                    value: version
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var sidebarHostSearch: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(
                hostScope == .personal
                    ? UpdateLocalization.text(
                        ru: "Поиск личных хостов",
                        en: "Search Personal Hosts"
                    )
                    : UpdateLocalization.text(
                        ru: "Поиск командных хостов",
                        en: "Search Team Hosts"
                    ),
                text: sidebarHostSearchBinding
            )
            .textFieldStyle(.plain)
            if !sidebarHostSearchBinding.wrappedValue.isEmpty {
                Button { sidebarHostSearchBinding.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 38)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var sidebarSections: some View {
        VStack(alignment: .leading, spacing: 5) {
            DisclosureGroup(isExpanded: $sidebarWorkspaceExpanded) {
                VStack(spacing: 5) {
                    ForEach(primaryMainAreas) { area in
                        Button {
                            setMainArea(area)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: area.systemImage)
                                    .frame(width: 22)
                                Text(area.title)
                                Spacer()
                                if area == .hosts, scopedTeamHostCount > 0 {
                                    Text("\(scopedTeamHostCount)")
                                        .font(.caption.bold())
                                        .foregroundStyle(Color.accentColor)
                                }
                                if area == .ssh,
                                   model.globalTerminalWorkspace().runningSessionCount > 0 {
                                    Text("\(model.globalTerminalWorkspace().runningSessionCount)")
                                        .font(.caption.bold())
                                        .foregroundStyle(.green)
                                }
                                if area == .terminal, model.runningLocalTerminalCount > 0 {
                                    Text("\(model.runningLocalTerminalCount)")
                                        .font(.caption.bold())
                                        .foregroundStyle(.blue)
                                }
                                if area == .sftp {
                                    SFTPWorkspaceSidebarStatus(workspace: model.sftpWorkspace)
                                }
                                if area == .forwarding,
                                   model.runningIndependentSSHTunnelCount > 0 {
                                    Text("\(model.runningIndependentSSHTunnelCount)")
                                        .font(.caption.bold())
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SelectiveRemoteNavigationButtonStyle(selected: mainArea == area))
                    }

                    Menu {
                        ForEach(secondaryMainAreas) { area in
                            Button {
                                setMainArea(area)
                            } label: {
                                Label(area.title, systemImage: area.systemImage)
                            }
                        }
                        Divider()
                        Section(UpdateLocalization.text(ru: "Боковая панель", en: "Sidebar")) {
                            Toggle(
                                UpdateLocalization.text(
                                    ru: "Показывать Host Shelf",
                                    en: "Show Host Shelf"
                                ),
                                isOn: $sidebarHostQuickAccessVisible
                            )
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "ellipsis.circle")
                                .frame(width: 22)
                            Text(UpdateLocalization.text(ru: "Инструменты", en: "Tools"))
                            Spacer()
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .background(
                        secondaryMainAreas.contains(mainArea)
                            ? Color.accentColor.opacity(0.18)
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                }
            } label: {
                Text(UpdateLocalization.text(ru: "Разделы", en: "Workspace"))
            }
            .accessibilityIdentifier("sidebar.workspace")
        }
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    private var sidebarHostScopeSelector: some View {
        VStack(spacing: 0) {
            if !sidebarConnectionsOnly {
                Divider()
                    .padding(.horizontal, 12)
                HStack(spacing: 7) {
                    Image(systemName: "server.rack")
                        .foregroundStyle(Color.accentColor)
                    Text(UpdateLocalization.text(ru: "ХОСТЫ", en: "HOSTS"))
                        .font(.caption2.weight(.bold))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if mainArea == .hosts {
                        Button {
                            if hostScope == .personal {
                                personalHostNavigatorVisible.toggle()
                            } else {
                                teamHostNavigatorVisible.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.left")
                                .foregroundStyle((hostScope == .personal
                                    ? personalHostNavigatorVisible : teamHostNavigatorVisible)
                                    ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help((hostScope == .personal
                            ? personalHostNavigatorVisible : teamHostNavigatorVisible)
                            ? UpdateLocalization.text(ru: "Скрыть каталог хостов", en: "Hide Host Catalog")
                            : UpdateLocalization.text(ru: "Показать каталог хостов", en: "Show Host Catalog"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 4)
            }
            Picker("", selection: $hostScope) {
                ForEach(HostScope.allCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .id(language.selection)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .onChange(of: hostScope) { _, scope in
                personalHostDropTargetID = nil
                DispatchQueue.main.async {
                    refreshHostPresentations()
                }
            }
        }
    }

    @ViewBuilder
    private var sidebarHostActions: some View {
        if hostScope == .personal {
                Divider()
                HStack(spacing: 9) {
                Menu {
                    Button(UpdateLocalization.text(ru: "Новое RDP", en: "New RDP"), systemImage: "desktopcomputer") {
                        model.addProfile(connectionType: .rdp)
                    }
                    Button(UpdateLocalization.text(ru: "Новое SSH", en: "New SSH"), systemImage: "terminal") {
                        model.addProfile(connectionType: .ssh)
                    }
                    Button(UpdateLocalization.text(ru: "Новое Telnet", en: "New Telnet"), systemImage: "network") {
                        model.addProfile(connectionType: .telnet)
                    }
                    Button(UpdateLocalization.text(ru: "Новое Serial", en: "New Serial"), systemImage: "cable.connector") {
                        model.addProfile(connectionType: .serial)
                    }
                    Divider()
                    Button(
                        UpdateLocalization.text(
                            ru: "Новая папка для выбранного Host…",
                            en: "New Folder for Selected Host…"
                        ),
                        systemImage: "folder.badge.plus"
                    ) {
                        preparePersonalFolderCreator()
                    }
                    .disabled(model.selectedProfileOrNil == nil)
                } label: {
                    Image(systemName: "plus")
                }
                .help(UpdateLocalization.text(ru: "Новое подключение", en: "New Connection"))
                Button { model.duplicateSelectedProfile() } label: {
                    Image(systemName: "doc.on.doc")
                }
                .disabled(model.selectedProfileID == nil)
                .help(UpdateLocalization.text(ru: "Создать копию", en: "Duplicate Host"))
                Button {
                    personalHostPendingDeletion = model.profiles.first {
                        $0.id == model.selectedProfileID
                    }
                } label: { Image(systemName: "trash") }
                    .disabled(model.selectedProfileID == nil)
                    .help(UpdateLocalization.text(ru: "Удалить Host", en: "Delete Host"))

                Spacer()

                ProfileCollectionDisplayModePicker(
                    selection: $model.profileCollectionDisplayMode
                )

                Menu {
                    Button(UpdateLocalization.text(ru: "Импортировать…", en: "Import…"), systemImage: "square.and.arrow.down") {
                        model.importProfiles()
                    }
                    Divider()
                    Button(
                        UpdateLocalization.text(
                            ru: "Все профили \(AppBrand.name)…",
                            en: "All \(AppBrand.name) profiles…"
                        ),
                        systemImage: "archivebox"
                    ) {
                        model.exportAllProfiles()
                    }
                    Button(UpdateLocalization.text(ru: "Выбранный профиль как .rdp…", en: "Selected Profile as .rdp…"), systemImage: "doc") {
                        model.exportSelectedRDP()
                    }
                    .disabled(model.selectedProfileOrNil?.connectionType != .rdp)
                } label: {
                    Image(systemName: "square.and.arrow.up.on.square")
                }
                .help(UpdateLocalization.text(ru: "Импорт и экспорт без паролей и SSH-ключей", en: "Import and export without passwords or SSH keys"))

                Menu {
                    Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"), selection: $model.profileSortMode) {
                        ForEach(ProfileSortMode.allCases) { mode in
                            Text(LocalizedStringKey(mode.title)).tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .help(UpdateLocalization.text(ru: "Сортировка подключений", en: "Sort Connections"))
                }
                .buttonStyle(.borderless)
                .padding(12)
        } else {
                Divider()
                ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    if let host = teamHosts.hosts.first(where: { $0.id == selectedTeamHostID }),
                       SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
                        Button {
                            requestTeamHostAction(.create, for: host)
                        } label: { Image(systemName: "plus") }
                        .help(UpdateLocalization.text(ru: "Новый Team Host", en: "New Team Host"))
                        Button {
                            requestTeamHostAction(.duplicate, for: host)
                        } label: { Image(systemName: "doc.on.doc") }
                        .help(UpdateLocalization.text(ru: "Создать копию Team Host", en: "Duplicate Team Host"))
                        Button {
                            requestTeamHostAction(.delete, for: host)
                        } label: { Image(systemName: "trash") }
                        .help(UpdateLocalization.text(ru: "Удалить Team Host", en: "Delete Team Host"))
                    }
                    Button {
                        NotificationCenter.default.post(
                            name: .selectiveRemoteTeamVaultSyncNow,
                            object: nil
                        )
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .help(UpdateLocalization.text(
                        ru: "Синхронизировать Team Vaults",
                        en: "Synchronize Team Vaults"
                    ))

                    Spacer()

                    if teamHostsRoute == nil {
                        SelectiveRemoteTeamVaultFilterControl(
                            vaults: teamHosts.vaults, rawSelection: $selectedTeamVaultsRaw
                        )
                    }

                    ProfileCollectionDisplayModePicker(selection: $teamHostDisplayMode)

                    Menu {
                        Picker(
                            UpdateLocalization.text(ru: "Сортировка", en: "Sort"),
                            selection: $teamHostSortMode
                        ) {
                            ForEach(SelectiveRemoteTeamHostSortMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .help(UpdateLocalization.text(
                        ru: "Сортировка Team Hosts",
                        en: "Sort Team Hosts"
                    ))

                    Button {
                        openCloudManagement()
                    } label: {
                        Image(systemName: "cloud")
                    }
                    .help(UpdateLocalization.text(
                        ru: "Управление Team Vaults",
                        en: "Manage Team Vaults"
                    ))
                }
                HStack(spacing: 8) {
                    if let host = teamHosts.hosts.first(where: { $0.id == selectedTeamHostID }),
                       SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
                        Button {
                            requestTeamHostAction(.create, for: host)
                        } label: { Image(systemName: "plus") }
                        .help(UpdateLocalization.text(ru: "Новый Team Host", en: "New Team Host"))
                    }
                    if teamHostsRoute == nil {
                        SelectiveRemoteTeamVaultFilterControl(
                            vaults: teamHosts.vaults, rawSelection: $selectedTeamVaultsRaw
                        )
                    }
                    ProfileCollectionDisplayModePicker(selection: $teamHostDisplayMode)
                    Menu {
                        Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"),
                               selection: $teamHostSortMode) {
                            ForEach(SelectiveRemoteTeamHostSortMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                    .help(UpdateLocalization.text(ru: "Сортировка Team Hosts", en: "Sort Team Hosts"))
                    Menu {
                        if let host = teamHosts.hosts.first(where: { $0.id == selectedTeamHostID }),
                           SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
                            Button(UpdateLocalization.text(ru: "Создать копию", en: "Duplicate"),
                                   systemImage: "doc.on.doc") {
                                requestTeamHostAction(.duplicate, for: host)
                            }
                            Button(UpdateLocalization.text(ru: "Удалить", en: "Delete"),
                                   systemImage: "trash", role: .destructive) {
                                requestTeamHostAction(.delete, for: host)
                            }
                            Divider()
                        }
                        Button(UpdateLocalization.text(ru: "Синхронизировать", en: "Sync"),
                               systemImage: "arrow.triangle.2.circlepath") {
                            NotificationCenter.default.post(
                                name: .selectiveRemoteTeamVaultSyncNow, object: nil
                            )
                        }
                        Button(UpdateLocalization.text(ru: "Team Vaults", en: "Team Vaults"),
                               systemImage: "cloud") {
                            openCloudManagement()
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .help(UpdateLocalization.text(ru: "Другие действия", en: "More Actions"))
                    Spacer(minLength: 0)
                }
                }
                .buttonStyle(.borderless)
                .padding(12)
            }
    }

    @ViewBuilder
    private var profileTagFilterBar: some View {
        if !model.profileTagNames.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if !model.profileTagFilter.isEmpty {
                        Button {
                            model.profileTagFilter.removeAll()
                        } label: {
                            Label("Все", systemImage: "xmark.circle.fill")
                        }
                        .help("Сбросить фильтр тегов")
                    }
                    ForEach(model.profileTagNames, id: \.self) { tag in
                        let selected = model.profileTagFilter.contains(tag)
                        Button {
                            model.toggleProfileTagFilter(tag)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tag.fill")
                                Text(tag).lineLimit(1)
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(selected ? Color.white : Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                selected ? Color.accentColor : Color.accentColor.opacity(0.12),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .help(selected
                            ? UpdateLocalization.text(ru: "Убрать тег из фильтра", en: "Remove tag from filter")
                            : UpdateLocalization.text(ru: "Фильтровать по тегу «\(tag)»", en: "Filter by tag ‘\(tag)’"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 3)
            }
            .frame(height: 34)
        }
    }

    @ViewBuilder
    private func profileCollection(
        surface: PersonalHostCollectionSurface
    ) -> some View {
        if model.profileGroups.isEmpty {
            ContentUnavailableView {
                Label("Подключения не найдены", systemImage: "rectangle.stack.badge.questionmark")
            } description: {
                Text(
                    model.profileTagFilter.isEmpty
                        ? "Измените строку поиска или создайте новое подключение."
                        : "Сбросьте один или несколько фильтров тегов."
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { personalHostEmptySpaceContextMenu }
        } else if surface == .sidebar && sidebarConnectionsOnly {
            List {
                ForEach(model.profileGroups.flatMap(\.profiles)) { item in
                    personalHostListRow(item, surface: surface)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .contextMenu { profileContextMenu(item) }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .contextMenu { personalHostEmptySpaceContextMenu }
        } else if model.profileCollectionDisplayMode == .list {
            List {
                SelectiveRemotePersistentOutlineRows(
                    items: model.profileOutlineItems,
                    children: \.children,
                    expandedIDs: $expandedPersonalFolderIDs
                ) { outline in
                    switch outline.kind {
                    case let .folder(path, name):
                        Label(name, systemImage: path.isEmpty ? "tray" : "folder")
                            .draggable(SelectiveRemoteHostDragIdentity.personalFolder(path).value)
                            .font(.headline)
                            .dropDestination(for: String.self) { values, location in
                                movePersonalProfile(
                                    values, toFolder: path,
                                    beforeFolder: location.y < 12 ? path : nil
                                )
                            }
                    case let .profile(item):
                        personalHostListRow(item, surface: surface)
                        .id("\(surface.rawValue)-profile:\(item.id.uuidString)")
                        .listRowBackground(
                            Color.clear
                        )
                        .listRowSeparator(.hidden)
                        .overlay(alignment: .top) {
                            personalHostInsertionIndicator(for: item.id)
                        }
                        .contentShape(Rectangle())
                        .contextMenu { profileContextMenu(item) }
                        .dropDestination(for: String.self) { values, _ in
                            setPersonalHostDropTarget(nil)
                            return movePersonalProfile(
                                values,
                                toFolder: item.group,
                                before: item.id
                            )
                        } isTargeted: { isTargeted in
                            if isTargeted {
                                setPersonalHostDropTarget(item.id)
                            } else if personalHostDropTargetID == item.id {
                                setPersonalHostDropTarget(nil)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .id(personalHostsPresentationID(for: surface))
            .onAppear { restoreOrInitializePersonalFolderExpansion() }
            .onChange(of: expandedPersonalFolderIDs) { _, value in
                NativeCloudWorkspace.current.defaults.set(
                    value.sorted(),
                    forKey: "SelectiveRemote.personal-host.expanded-folders.v1"
                )
            }
            .onChange(of: model.profiles.map { "\($0.id.uuidString):\($0.group)" }) { _, _ in
                sanitizePersonalFolderExpansion()
            }
            .contextMenu { personalHostEmptySpaceContextMenu }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(personalGridGroups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            let groupPath: String = {
                                if case let .named(path) = group.id { return path }
                                return ""
                            }()
                            Text(group.name)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 2)
                                .draggable(SelectiveRemoteHostDragIdentity.personalFolder(groupPath).value)
                                .dropDestination(for: String.self) { values, location in
                                    movePersonalProfile(
                                        values,
                                        toFolder: groupPath,
                                        beforeFolder: location.y < 12
                                            ? groupPath : nil
                                    )
                                }
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 100), spacing: 8)],
                                spacing: 9
                            ) {
                                ForEach(group.profiles) { item in
                                    SelectiveRemoteDraggableHostCard(
                                        identity: SelectiveRemoteHostDragIdentity.personalHost(item.id).value,
                                        navigationScope: "personal-\(surface.rawValue)",
                                        previewTitle: item.friendlyName,
                                        select: { openProfile(item.id) },
                                        activate: { openProfile(item.id); model.connect() }
                                    ) {
                                        ProfileGridCard(
                                            profile: item,
                                            isSelected: showsPersonalHostSelection(on: surface)
                                                && model.selectedProfileID == item.id,
                                            session: model.sessions[item.id],
                                            hasActiveSSH: model.isSSHTerminalRunning(
                                                profileID: item.id
                                            ),
                                            activeTunnelCount: activeTunnelCount(for: item.id)
                                        )
                                    }
                                    .contextMenu { profileContextMenu(item) }
                                    .dropDestination(for: String.self) { values, _ in
                                        movePersonalProfile(
                                            values,
                                            toFolder: item.group,
                                            before: item.id
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .contextMenu { personalHostEmptySpaceContextMenu }
        }
    }

    @ViewBuilder
    private var personalHostEmptySpaceContextMenu: some View {
        Menu(UpdateLocalization.text(ru: "Новый Host", en: "New Host")) {
            Button("SSH") { addPersonalHostInCurrentFolder(.ssh) }
            Button("RDP") { addPersonalHostInCurrentFolder(.rdp) }
            Button("Telnet") { addPersonalHostInCurrentFolder(.telnet) }
            Button("Serial") { addPersonalHostInCurrentFolder(.serial) }
        }
        Button(UpdateLocalization.text(ru: "Новая папка", en: "New Folder"), systemImage: "folder.badge.plus") {
            preparePersonalFolderCreator()
        }
        .disabled(model.profiles.isEmpty)
    }

    private func addPersonalHostInCurrentFolder(_ type: ConnectionType) {
        let folder = model.profiles.isEmpty ? "" : model.selectedProfile.group
        model.addProfile(connectionType: type)
        if !folder.isEmpty {
            model.moveProfile(profileID: model.selectedProfile.id, toFolder: folder)
        }
    }

    private var personalGridGroups: [ProfileGroupSection] {
        let groups = model.profileGroups
        var byPath: [String: ProfileGroupSection] = [:]
        var ungrouped: ProfileGroupSection?
        for group in groups {
            switch group.id {
            case .ungrouped:
                ungrouped = group
            case let .named(path):
                byPath[path] = group
                let parts = SelectiveRemoteHostFolderPath.components(path)
                for depth in 1 ..< parts.count {
                    let prefix = parts.prefix(depth).joined(separator: "/")
                    if byPath[prefix] == nil {
                        byPath[prefix] = .init(name: prefix, profiles: [])
                    }
                }
            }
        }
        let order = SelectiveRemoteHostFolderOrganizer.Order(profiles: groups.flatMap(\.profiles))
        let ordered = byPath.keys.sorted(by: order.precedes).compactMap { byPath[$0] }
        return ungrouped.map { [$0] + ordered } ?? ordered
    }

    private func personalHostListRow(
        _ item: ConnectionProfile, surface: PersonalHostCollectionSurface
    ) -> some View {
        SelectiveRemoteDraggableHostCard(
            identity: SelectiveRemoteHostDragIdentity.personalHost(item.id).value,
            navigationScope: "personal-\(surface.rawValue)",
            previewTitle: item.friendlyName,
            select: { openProfile(item.id) },
            activate: { openProfile(item.id); model.connect() }
        ) {
            ProfileRow(
                profile: item,
                isSelected: showsPersonalHostSelection(on: surface)
                    && model.selectedProfileID == item.id,
                session: model.sessions[item.id],
                hasActiveSSH: model.isSSHTerminalRunning(profileID: item.id),
                activeTunnelCount: activeTunnelCount(for: item.id),
                compact: surface == .sidebar
            )
        }
    }

    private var sidebarHostSearchBinding: Binding<String> {
        Binding(
            get: {
                hostScope == .personal ? model.searchText : teamHostSearchText
            },
            set: { value in
                if hostScope == .personal {
                    model.searchText = value
                } else {
                    teamHostSearchText = value
                }
            }
        )
    }

    private var visibleSidebarTeamHosts: [SelectiveRemoteTeamHost] {
        let query = teamHostSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedVaults = SelectiveRemoteTeamHostVaultFilter.effectiveKeys(
            raw: selectedTeamVaultsRaw, available: teamHosts.vaults
        )
        return teamHosts.hosts.filter { host in
            (teamHostsRoute?.contains(host) ?? SelectiveRemoteTeamHostVaultFilter.includes(host, selected: selectedVaults))
                && host.matchesSearch(query)
        }
        .sorted { lhs, rhs in sidebarTeamHostComesBefore(lhs, rhs) }
    }

    private var sidebarTeamIDs: [UUID] {
        Array(Set(visibleSidebarTeamHosts.map(\.teamID))).sorted { lhs, rhs in
            sidebarTeamName(lhs).localizedCaseInsensitiveCompare(
                sidebarTeamName(rhs)
            ) == .orderedAscending
        }
    }

    private func sidebarTeamName(_ teamID: UUID) -> String {
        teamHosts.hosts.first(where: { $0.teamID == teamID })?.teamName
            ?? UpdateLocalization.text(ru: "Команда", en: "Team")
    }

    private func sidebarTeamFolders(_ teamID: UUID) -> [String] {
        SelectiveRemoteHostFolderOrganizer.visibleFolderPaths(
            profiles: visibleSidebarTeamHosts.filter { $0.teamID == teamID }
                .map(\.profile)
        )
    }

    private func sidebarTeamOutlineItems(
        _ teamID: UUID
    ) -> [SelectiveRemoteTeamHostOutlineItem] {
        SelectiveRemoteTeamHostOutlineItem.roots(
            teamID: teamID,
            hosts: visibleSidebarTeamHosts.filter { $0.teamID == teamID },
            areInIncreasingOrder: { lhs, rhs in sidebarTeamHostComesBefore(lhs, rhs) }
        )
    }

    @ViewBuilder
    private var teamHostSidebarCollection: some View {
        if visibleSidebarTeamHosts.isEmpty {
            ContentUnavailableView {
                Label(
                    UpdateLocalization.text(ru: "Командные хосты не найдены", en: "No Team Hosts Found"),
                    systemImage: "person.2.slash"
                )
            } description: {
                Text(UpdateLocalization.text(
                    ru: teamHosts.hosts.isEmpty
                        ? "Синхронизируйте Team Vault или переключитесь на личные хосты."
                        : "Измените поиск или фильтр Vault.",
                    en: teamHosts.hosts.isEmpty
                        ? "Synchronize a Team Vault or switch to Personal Hosts."
                        : "Change the search or Vault filter."
                ))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sidebarConnectionsOnly {
            List(visibleSidebarTeamHosts) { host in
                teamHostSidebarRow(host)
                    .contextMenu { teamHostContextMenu(host) }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .contextMenu { teamHostEmptySpaceContextMenu }
        } else if teamHostDisplayMode == .list {
            List {
                ForEach(sidebarTeamIDs, id: \.self) { teamID in
                    DisclosureGroup(
                        isExpanded: sidebarTeamExpansionBinding(teamID)
                    ) {
                        SelectiveRemotePersistentOutlineRows(
                            items: sidebarTeamOutlineItems(teamID),
                            children: \.children,
                            expandedIDs: sidebarTeamFolderExpansionBinding
                        ) { item in
                            switch item.kind {
                            case let .folder(path, name):
                                Label(
                                    name,
                                    systemImage: path.isEmpty ? "tray" : "folder"
                                )
                                .draggable(sidebarTeamFolderDragValue(teamID: teamID, path: path))
                                .contextMenu {
                                    Button(CloudAccessLocalization.text("Кто имеет доступ…", "Who has access…"), systemImage: "person.crop.circle.badge.checkmark") {
                                        AccessResourceEntry.showLegacy(kind: .folder)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .background(sidebarTeamDropTargetID == "\(teamID.uuidString):\(path)"
                                            ? Color.accentColor.opacity(0.14) : Color.clear)
                                .dropDestination(for: String.self) { values, location in
                                    sidebarTeamDropTargetID = nil
                                    return moveSidebarTeamItem(
                                        values, toFolder: path, teamID: teamID,
                                        beforeFolder: location.y < 12 ? path : nil
                                    )
                                } isTargeted: { targeted in
                                    sidebarTeamDropTargetID = targeted
                                        ? "\(teamID.uuidString):\(path)" : nil
                                }
                            case let .host(host):
                                teamHostSidebarRow(host)
                                    .tag(host.id)
                                    .contextMenu { teamHostContextMenu(host) }
                                    .dropDestination(for: String.self) { values, _ in
                                        moveSidebarTeamItem(
                                            values, toFolder: host.profile.group,
                                            teamID: teamID, before: host.id
                                        )
                                    }
                            }
                        }
                    } label: {
                        Label(sidebarTeamName(teamID), systemImage: "person.3.fill")
                            .font(.headline)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .id("sidebar-team-list-\(teamHostSortMode.rawValue)")
            .onAppear { restoreOrInitializeSidebarTeamExpansion() }
            .contextMenu { teamHostEmptySpaceContextMenu }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sidebarTeamIDs, id: \.self) { teamID in
                        Label(sidebarTeamName(teamID), systemImage: "person.3.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ForEach(sidebarTeamFolders(teamID), id: \.self) { folder in
                            VStack(alignment: .leading, spacing: 7) {
                                Label(
                                    folder.isEmpty
                                        ? UpdateLocalization.text(ru: "Без папки", en: "No Folder")
                                        : folder,
                                    systemImage: folder.isEmpty ? "tray" : "folder"
                                )
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .draggable(sidebarTeamFolderDragValue(teamID: teamID, path: folder))

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 118), spacing: 8)],
                                    spacing: 8
                                ) {
                                    ForEach(visibleSidebarTeamHosts.filter {
                                        $0.teamID == teamID && $0.profile.group == folder
                                    }) { host in
                                        SelectiveRemoteDraggableHostCard(
                                            identity: SelectiveRemoteHostDragIdentity.teamHost(host.id).value,
                                            navigationScope: "team-sidebar",
                                            previewTitle: host.profile.friendlyName,
                                            select: { openTeamHostCard(host) },
                                            activate: { requestTeamHostAction(.connect, for: host) }
                                        ) {
                                            teamHostSidebarGridCard(host)
                                        }
                                        .contextMenu { teamHostContextMenu(host) }
                                        .dropDestination(for: String.self) { values, _ in
                                            moveSidebarTeamItem(
                                                values, toFolder: host.profile.group,
                                                teamID: teamID, before: host.id
                                            )
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .background(sidebarTeamDropTargetID == "\(teamID.uuidString):\(folder)"
                                        ? Color.accentColor.opacity(0.14) : Color.clear)
                            .dropDestination(for: String.self) { values, location in
                                sidebarTeamDropTargetID = nil
                                return moveSidebarTeamItem(
                                    values, toFolder: folder, teamID: teamID,
                                    beforeFolder: location.y < 12 ? folder : nil
                                )
                            } isTargeted: { targeted in
                                sidebarTeamDropTargetID = targeted
                                    ? "\(teamID.uuidString):\(folder)" : nil
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .contextMenu { teamHostEmptySpaceContextMenu }
        }
    }

    @ViewBuilder
    private var teamHostEmptySpaceContextMenu: some View {
        if let host = teamHosts.hosts.first(where: { $0.id == selectedTeamHostID }),
           SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
            Button(UpdateLocalization.text(ru: "Новый Host", en: "New Host"), systemImage: "plus") {
                requestTeamHostAction(.create, for: host)
            }
            Button(UpdateLocalization.text(ru: "Новая папка", en: "New Folder"), systemImage: "folder.badge.plus") {
                requestTeamHostAction(.createFolder, for: host)
            }
        }
    }

    private func teamHostSidebarRow(_ host: SelectiveRemoteTeamHost) -> some View {
        SelectiveRemoteDraggableHostCard(
            identity: SelectiveRemoteHostDragIdentity.teamHost(host.id).value,
            navigationScope: "team-sidebar",
            previewTitle: host.profile.friendlyName,
            select: { openTeamHostCard(host) },
            activate: { requestTeamHostAction(.connect, for: host) }
        ) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Label(
                        host.profile.friendlyName.isEmpty
                            ? UpdateLocalization.text(ru: "Без названия", en: "Untitled")
                            : host.profile.friendlyName,
                        systemImage: host.profile.connectionType.systemImage
                    )
                    .font(.headline)
                    if model.isSSHTerminalRunning(profileID: host.id) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.green)
                            .accessibilityLabel(UpdateLocalization.text(ru: "Активная сессия", en: "Active Session"))
                    }
                }
                Text("\(host.vaultName) · \(host.profile.connectionType.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(host.address)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    private func teamHostSidebarGridCard(_ host: SelectiveRemoteTeamHost) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: host.profile.connectionType.systemImage)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            Text(host.profile.friendlyName)
                .font(.caption.bold())
                .lineLimit(2)
            Text(host.address)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if model.isSSHTerminalRunning(profileID: host.id) {
                Label(UpdateLocalization.text(ru: "Активно", en: "Active"), systemImage: "circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
        .padding(9)
        .background(
            selectedTeamHostID == host.id
                ? Color.accentColor.opacity(0.16)
                : Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    selectedTeamHostID == host.id
                        ? Color.accentColor.opacity(0.7)
                        : Color.primary.opacity(0.07)
                )
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func teamHostContextMenu(_ host: SelectiveRemoteTeamHost) -> some View {
        Button(CloudAccessLocalization.text("Поделиться / Кто имеет доступ…", "Share / Who has access…"), systemImage: "person.crop.circle.badge.checkmark") {
            AccessResourceEntry.showLegacy(kind: .host)
        }
        Button(
            UpdateLocalization.text(ru: "Открыть карточку", en: "Open Details"),
            systemImage: "sidebar.right"
        ) {
            openTeamHostCard(host)
        }
        if host.profile.connectionType != .rdp {
            Button(
                UpdateLocalization.text(ru: "Открыть терминал", en: "Open Terminal"),
                systemImage: "terminal"
            ) {
                openTeamTerminal(
                    host,
                    username: host.profile.username,
                    temporaryPassword: host.credentials.password
                )
            }
        }
        if host.profile.connectionType == .ssh {
            Button(
                UpdateLocalization.text(ru: "Открыть SFTP", en: "Open SFTP"),
                systemImage: "folder.badge.gearshape"
            ) {
                openTeamSFTP(
                    host,
                    username: host.profile.username,
                    temporaryPassword: host.credentials.password
                )
            }
        }
        Divider()
        Button(
            UpdateLocalization.text(ru: "Мои настройки", en: "My Settings"),
            systemImage: "person.crop.circle.badge.gearshape"
        ) {
            requestTeamHostAction(.personalSettings, for: host)
        }
        if SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
            Button(
                UpdateLocalization.text(ru: "Изменить", en: "Edit"),
                systemImage: "pencil"
            ) {
                requestTeamHostAction(.edit, for: host)
            }
            Button(
                UpdateLocalization.text(ru: "Удалить", en: "Delete"),
                systemImage: "trash",
                role: .destructive
            ) {
                requestTeamHostAction(.delete, for: host)
            }
        }
    }

    private var currentCloudSessionEpoch: UUID? {
        guard let endpoint = try? SelectiveRemoteCloudEndpoint.normalized(cloudEndpoint) else { return nil }
        return SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
    }

    private var scopedTeamHostCount: Int {
        if let teamHostsRoute { return teamHosts.hosts.lazy.filter(teamHostsRoute.contains).count }
        return teamHosts.hosts.count
    }

    private func openTeamHosts(_ route: SelectiveRemoteTeamHostsRoute) {
        teamHostsRoute = route
        teamHostsRouteEpoch = currentCloudSessionEpoch
        teamHostSearchText = ""
        requestedTeamHostAction = nil
        selectedTeamHostID = nil
        hostScope = .team
        teamHostNavigatorVisible = true
        expandedSidebarTeamIDs.insert(route.teamID)
        if let host = teamHosts.hosts.first(where: { $0.id == route.hostID && route.contains($0) }) {
            openTeamHostCard(host)
        }
        setMainArea(.hosts)
        refreshHostPresentations()
    }

    private func clearTeamHostsRoute() {
        guard teamHostsRoute != nil else { return }
        teamHostsRoute = nil
        teamHostsRouteEpoch = nil
        selectedTeamHostID = nil
        requestedTeamHostAction = nil
        refreshHostPresentations()
    }

    private func openTeamHostCard(_ host: SelectiveRemoteTeamHost) {
        if let teamHostsRoute, !teamHostsRoute.contains(host) {
            clearTeamHostsRoute()
        }
        let detailVisible = NativeCloudWorkspace.current.defaults.bool(
            forKey: "SelectiveRemote.team-host.detail-visible.v1"
        )
        guard SelectiveRemoteHostSelectionTransition.needsTransition(
            currentID: selectedTeamHostID?.uuidString,
            requestedID: host.id.uuidString,
            detailsVisible: detailVisible,
            alreadyInHosts: hostScope == .team && mainArea == .hosts
        ) else { return }
        hostScope = .team
        selectedTeamHostID = host.id
        NativeCloudWorkspace.current.defaults.set(
            true,
            forKey: "SelectiveRemote.team-host.detail-visible.v1"
        )
        setMainArea(.hosts)
    }

    private func requestTeamHostAction(
        _ action: SelectiveRemoteTeamHostRequestedAction,
        for host: SelectiveRemoteTeamHost
    ) {
        openTeamHostCard(host)
        requestedTeamHostAction = .init(hostID: host.id, action: action)
    }

    private func sidebarTeamHostComesBefore(
        _ lhs: SelectiveRemoteTeamHost,
        _ rhs: SelectiveRemoteTeamHost
    ) -> Bool {
        teamHostSortMode.comesBefore(lhs, rhs)
    }

    private func sidebarTeamFolderDragValue(teamID: UUID, path: String) -> String {
        guard !path.isEmpty else { return "" }
        let vaultIDs = Set(teamHosts.hosts.filter {
            $0.teamID == teamID
                && ($0.profile.group == path || $0.profile.group.hasPrefix(path + "/"))
        }.map(\.vaultID))
        guard vaultIDs.count == 1, let vaultID = vaultIDs.first else { return "" }
        return SelectiveRemoteHostDragIdentity.teamFolder(
            vaultID: vaultID, path: path
        ).value
    }

    private func moveSidebarTeamItem(
        _ values: [String], toFolder rawFolder: String, teamID: UUID,
        beforeFolder: String? = nil, before targetID: UUID? = nil
    ) -> Bool {
        guard !sidebarTeamMutationInProgress, let value = values.first else { return false }
        let folder = SelectiveRemoteHostFolderPath.normalize(rawFolder)
        let scopedHosts: [SelectiveRemoteTeamHost]
        let selectedRecordID: UUID
        let updatedProfiles: [ConnectionProfile]

        if value.hasPrefix("team-folder:") {
            let suffix = String(value.dropFirst("team-folder:".count))
            guard suffix.count > 37,
                  let vaultID = UUID(uuidString: String(suffix.prefix(36))),
                  suffix[suffix.index(suffix.startIndex, offsetBy: 36)] == ":"
            else { return false }
            let source = String(suffix.dropFirst(37))
            scopedHosts = teamHosts.hosts.filter {
                $0.teamID == teamID && $0.vaultID == vaultID
            }
            guard let selected = scopedHosts.first(where: {
                $0.profile.group == source || $0.profile.group.hasPrefix(source + "/")
            }) else { return false }
            selectedRecordID = selected.recordID
            let parent = beforeFolder == nil ? folder
                : folder.split(separator: "/").dropLast().joined(separator: "/")
            guard parent.isEmpty || scopedHosts.contains(where: {
                $0.profile.group == parent || $0.profile.group.hasPrefix(parent + "/")
            }), let arranged = try? SelectiveRemoteHostFolderOrganizer.move(
                profiles: scopedHosts.map(\.profile), folder: source,
                toParent: parent, before: beforeFolder
            ) else { return false }
            updatedProfiles = arranged
        } else if value.hasPrefix("team-host:"),
                  let hostID = UUID(uuidString: String(value.dropFirst("team-host:".count))),
                  let host = teamHosts.hosts.first(where: { $0.id == hostID }),
                  host.teamID == teamID {
            guard let plan = SelectiveRemoteTeamHostMovePlan.make(
                hosts: teamHosts.hosts, sourceID: hostID,
                targetTeamID: teamID, toFolder: folder,
                before: targetID
            ) else {
                if SelectiveRemoteTeamHostMovePlan.crossesVault(
                    hosts: teamHosts.hosts, sourceID: hostID,
                    targetTeamID: teamID, toFolder: folder,
                    before: targetID
                ) {
                    model.errorMessage = UpdateLocalization.text(
                        ru: "Папка находится в другом Team Vault. Перенос Host между Vaults не поддерживается.",
                        en: "This folder is in another Team Vault. Moving a Host between Vaults is not supported."
                    )
                }
                return false
            }
            scopedHosts = teamHosts.hosts.filter {
                $0.teamID == host.teamID && $0.vaultID == host.vaultID
            }
            selectedRecordID = plan.selectedRecordID
            updatedProfiles = plan.profiles
        } else { return false }

        guard let source = scopedHosts.first,
              let context = teamHosts.vaults.first(where: {
                  $0.teamID == source.teamID && $0.vaultID == source.vaultID
              }),
              SelectiveRemoteTeamHostDocumentMutation.isWritable(role: context.role)
        else { return false }
        let updates = zip(scopedHosts, updatedProfiles).compactMap { host, profile in
            host.profile == profile ? nil
                : SelectiveRemoteTeamHostOrganizationUpdate(
                    recordID: host.recordID, profile: profile,
                    expectedModifiedAt: host.modifiedAt
                )
        }
        guard !updates.isEmpty else { return false }
        let changesAncestry = updates.contains { update in
            scopedHosts.first(where: { $0.recordID == update.recordID })?.profile.group != update.profile.group
        }
        sidebarTeamMutationInProgress = true
        teamHostSortMode = .manual
        let pendingDelivery = Result {
            guard let deviceID = UUID(uuidString: cloudDeviceID), deviceID.isSelectiveRemoteCloudUUID,
                  let owner = teamHosts.session(teamID: context.teamID, vaultID: context.vaultID)
            else { throw SelectiveRemoteCloudError.authenticationRequired }
            return try SelectiveRemoteTeamMutationDelivery(endpoint: cloudEndpoint, deviceID: deviceID, owner: owner)
        }
        Task { @MainActor in
            defer { sidebarTeamMutationInProgress = false }
            do {
                let delivery = try pendingDelivery.get()
                guard let owner = delivery.owner else { throw SelectiveRemoteCloudError.authenticationRequired }
                let boundClient = SelectiveRemoteCloudAPIClient(boundPublicationSession: owner)
                let currentDevice = { UUID(uuidString: cloudDeviceID) ?? UUID() }
                try delivery.check(currentEndpoint: cloudEndpoint, currentDeviceID: currentDevice())
                let endpoint = delivery.endpoint
                let outcome = try await AccessMoveDecision.perform(
                    changesAncestry: changesAncestry,
                    decide: {
                        try await AccessMoveDecision.fetch(
                            teamID: context.teamID, vaultID: context.vaultID,
                            endpoint: endpoint, client: boundClient,
                            changesAncestry: true
                        )
                    },
                    persist: {
                        try delivery.check(currentEndpoint: cloudEndpoint, currentDeviceID: currentDevice())
                        let identity = try await SelectiveRemoteTeamDeviceIdentityManager()
                            .identity(endpoint: endpoint, deviceID: delivery.deviceID)
                        try delivery.check(currentEndpoint: cloudEndpoint, currentDeviceID: currentDevice())
                        let service = try SelectiveRemoteTeamHostMutationService(
                            remote: boundClient, snapshots: SelectiveRemoteTeamVaultFileSnapshotStore(), session: owner)
                        return try await service.apply(
                            .organize(updates), to: context, endpoint: endpoint,
                            identity: identity
                        )
                    }
                )
                guard let snapshot = outcome.result else {
                    let explanation = outcome.decision.explanation ?? CloudAccessLocalization.text(
                        "Перенос не сохранён.", "The move was not saved."
                    )
                    model.errorMessage = explanation
                    return
                }
                let boundSnapshot = try delivery.bind(snapshot)
                try delivery.commit(currentEndpoint: cloudEndpoint, currentDeviceID: currentDevice()) {
                    teamHosts.replaceVault(with: boundSnapshot)
                    selectedTeamHostID = SelectiveRemoteTeamHostMaterializer.scopedID(
                        teamID: context.teamID, vaultID: context.vaultID,
                        recordID: selectedRecordID
                    )
                }
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
        return true
    }

    private func sidebarTeamExpansionBinding(_ teamID: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedSidebarTeamIDs.contains(teamID) },
            set: { expanded in
                if expanded { expandedSidebarTeamIDs.insert(teamID) }
                else { expandedSidebarTeamIDs.remove(teamID) }
                NativeCloudWorkspace.current.defaults.set(
                    expandedSidebarTeamIDs.map(\.canonicalCloudString).sorted(),
                    forKey: "SelectiveRemote.sidebar-team-host.expanded-teams.v1"
                )
            }
        )
    }

    private var sidebarTeamFolderExpansionBinding: Binding<Set<String>> {
        Binding(
            get: { expandedSidebarTeamFolderIDs },
            set: { value in
                expandedSidebarTeamFolderIDs = value
                NativeCloudWorkspace.current.defaults.set(
                    value.sorted(),
                    forKey: "SelectiveRemote.sidebar-team-host.expanded-folders.v1"
                )
            }
        )
    }

    private func restoreOrInitializeSidebarTeamExpansion() {
        let defaults = NativeCloudWorkspace.current.defaults
        let teamKey = "SelectiveRemote.sidebar-team-host.expanded-teams.v1"
        let folderKey = "SelectiveRemote.sidebar-team-host.expanded-folders.v1"
        if defaults.object(forKey: teamKey) == nil {
            expandedSidebarTeamIDs = Set(sidebarTeamIDs)
        }
        if defaults.object(forKey: folderKey) == nil {
            expandedSidebarTeamFolderIDs = Set(sidebarTeamIDs.flatMap {
                sidebarTeamFolderIDs(sidebarTeamOutlineItems($0))
            })
        }
    }

    private func sidebarTeamFolderIDs(
        _ items: [SelectiveRemoteTeamHostOutlineItem]
    ) -> [String] {
        items.flatMap { item -> [String] in
            guard let children = item.children else { return [] }
            return [item.id] + sidebarTeamFolderIDs(children)
        }
    }

    private var personalHostsManagementDetail: some View {
        GeometryReader { available in
          let catalogVisible = SelectiveRemoteHostCatalogLayout.showsCatalog(
              preference: personalHostNavigatorVisible,
              availableWidth: available.size.width,
              detailVisible: personalHostDetailVisible
          )
          HSplitView {
            if catalogVisible {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(SelectiveRemoteWorkspaceChrome.accent.opacity(0.14))
                            Image(systemName: "server.rack")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(SelectiveRemoteWorkspaceChrome.accentStrong)
                        }
                        .frame(width: 42, height: 42)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(UpdateLocalization.text(ru: "PERSONAL VAULT", en: "PERSONAL VAULT"))
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .tracking(1.3)
                                .foregroundStyle(SelectiveRemoteWorkspaceChrome.accentStrong)
                            Text(UpdateLocalization.text(ru: "Все личные хосты", en: "All Personal Hosts"))
                                .font(.headline)
                            Text(UpdateLocalization.text(
                                ru: "Папки, порядок и быстрый выбор",
                                en: "Folders, ordering, and quick selection"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(model.profileGroups.reduce(0) { $0 + $1.profiles.count })")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(SelectiveRemoteWorkspaceChrome.accentStrong)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                SelectiveRemoteWorkspaceChrome.accent.opacity(0.11),
                                in: Capsule()
                            )
                        Button {
                            personalHostDetailVisible.toggle()
                        } label: {
                            Image(systemName: "sidebar.right")
                        }
                        .buttonStyle(.borderless)
                        .help(personalHostDetailVisible
                            ? UpdateLocalization.text(
                                ru: "Свернуть карточку хоста",
                                en: "Collapse Host details"
                            )
                            : UpdateLocalization.text(
                                ru: "Показать карточку хоста",
                                en: "Show Host details"
                            )
                        )
                        Button {
                            personalHostDetailVisible = true
                            personalHostNavigatorVisible = false
                        } label: {
                            Image(systemName: "sidebar.left")
                        }
                        .buttonStyle(.borderless)
                        .help(UpdateLocalization.text(
                            ru: "Свернуть список хостов",
                            en: "Collapse Host list"
                        ))
                    }
                    .padding(16)
                    .background(SelectiveRemoteWorkspaceChrome.accent.opacity(0.035))
                    personalHostNavigatorToolbar
                    Divider()
                    profileTagFilterBar
                    profileCollection(surface: .navigator)
                    Divider()
                    personalHostNavigatorFooter
                }
                .frame(
                    minWidth: 300,
                    idealWidth: 380,
                    maxWidth: personalHostDetailVisible ? 500 : .infinity
                )
            }

            if personalHostDetailVisible || !personalHostNavigatorVisible {
                profileDetail
                    .frame(
                        minWidth: SelectiveRemoteSplitColumnLayout.detailMinimumWidth(
                            preferred: 520,
                            availableWidth: available.size.width,
                            leadingVisible: catalogVisible,
                            leadingMinimumWidth: 300
                        ),
                        maxWidth: .infinity, maxHeight: .infinity
                    )
                    .overlay(alignment: .topLeading) {
                        if !personalHostNavigatorVisible || available.size.width < 760 {
                            Button {
                                personalHostNavigatorVisible = true
                                if available.size.width < 760 {
                                    personalHostDetailVisible = false
                                }
                            } label: {
                                Label(
                                    UpdateLocalization.text(ru: "Хосты", en: "Hosts"),
                                    systemImage: "sidebar.left"
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(10)
                            .help(UpdateLocalization.text(
                                ru: "Показать список хостов",
                                en: "Show Host list"
                            ))
                        }
                    }
            }
          }
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.18),
            value: personalHostNavigatorVisible
        )
        .onChange(of: personalHostDetailVisible) { _, _ in
            DispatchQueue.main.async {
                personalHostNavigatorPresentationID = UUID()
            }
        }
    }

    private var personalHostNavigatorToolbar: some View {
        VStack(spacing: 9) {
            if cloudSessionAvailable || !teamHosts.hosts.isEmpty {
                Picker("", selection: $hostScope) {
                    ForEach(HostScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .id(language.selection)
                .labelsHidden()
                .onChange(of: hostScope) { _, scope in
                    personalHostDropTargetID = nil
                    DispatchQueue.main.async { refreshHostPresentations() }
                    if scope == .team { setMainArea(.hosts) }
                }
            }

            SelectiveRemoteMeasuredPriorityToolbar {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        UpdateLocalization.text(
                            ru: "Поиск личных хостов",
                            en: "Search Personal Hosts"
                        ),
                        text: sidebarHostSearchBinding
                    )
                    .textFieldStyle(.plain)
                    if !sidebarHostSearchBinding.wrappedValue.isEmpty {
                        Button { sidebarHostSearchBinding.wrappedValue = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            } controls: {
              HStack(spacing: 8) {
                Menu {
                    Button(
                        UpdateLocalization.text(ru: "Новый RDP", en: "New RDP"),
                        systemImage: "desktopcomputer"
                    ) { model.addProfile(connectionType: .rdp) }
                    Button(
                        UpdateLocalization.text(ru: "Новый SSH", en: "New SSH"),
                        systemImage: "terminal"
                    ) { model.addProfile(connectionType: .ssh) }
                    Button(
                        UpdateLocalization.text(ru: "Новый Telnet", en: "New Telnet"),
                        systemImage: "network"
                    ) { model.addProfile(connectionType: .telnet) }
                    Button(
                        UpdateLocalization.text(ru: "Новый Serial", en: "New Serial"),
                        systemImage: "cable.connector"
                    ) { model.addProfile(connectionType: .serial) }
                } label: {
                    SelectiveRemoteCompactAddMenuLabel()
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(UpdateLocalization.text(ru: "Добавить Host", en: "Add Host"))

                ProfileCollectionDisplayModePicker(
                    selection: $model.profileCollectionDisplayMode
                )

                Menu {
                    Picker(
                        UpdateLocalization.text(ru: "Сортировка", en: "Sort"),
                        selection: $model.profileSortMode
                    ) {
                        ForEach(ProfileSortMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .help(UpdateLocalization.text(
                    ru: "Сортировка хостов",
                    en: "Sort Hosts"
                ))
              }
            } priority: {
                HStack(spacing: 8) {
                    Menu {
                        Button("SSH") { model.addProfile(connectionType: .ssh) }
                        Button("RDP") { model.addProfile(connectionType: .rdp) }
                        Button("Telnet") { model.addProfile(connectionType: .telnet) }
                        Button("Serial") { model.addProfile(connectionType: .serial) }
                    } label: { SelectiveRemoteCompactAddMenuLabel() }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    ProfileCollectionDisplayModePicker(selection: $model.profileCollectionDisplayMode)
                    Menu {
                        Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"), selection: $model.profileSortMode) {
                            ForEach(ProfileSortMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .help(UpdateLocalization.text(ru: "Сортировка хостов", en: "Sort Hosts"))
                }
            } primary: {
                HStack(spacing: 8) {
                    Menu {
                        Button("SSH") { model.addProfile(connectionType: .ssh) }
                        Button("RDP") { model.addProfile(connectionType: .rdp) }
                        Button("Telnet") { model.addProfile(connectionType: .telnet) }
                        Button("Serial") { model.addProfile(connectionType: .serial) }
                    } label: { SelectiveRemoteCompactAddMenuLabel() }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Menu {
                        Picker(UpdateLocalization.text(ru: "Вид", en: "View"), selection: $model.profileCollectionDisplayMode) {
                            ForEach(ProfileCollectionDisplayMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                        Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"), selection: $model.profileSortMode) {
                            ForEach(ProfileSortMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .help(UpdateLocalization.text(ru: "Действия с хостами", en: "Host actions"))
                }
            } overflow: {
                Menu {
                    Menu(UpdateLocalization.text(ru: "Новый Host", en: "New Host")) {
                        Button("SSH") { model.addProfile(connectionType: .ssh) }
                        Button("RDP") { model.addProfile(connectionType: .rdp) }
                        Button("Telnet") { model.addProfile(connectionType: .telnet) }
                        Button("Serial") { model.addProfile(connectionType: .serial) }
                    }
                    Picker(UpdateLocalization.text(ru: "Вид", en: "View"), selection: $model.profileCollectionDisplayMode) {
                        ForEach(ProfileCollectionDisplayMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"), selection: $model.profileSortMode) {
                        ForEach(ProfileSortMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .help(UpdateLocalization.text(ru: "Действия с хостами", en: "Host actions"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func showsPersonalHostSelection(
        on surface: PersonalHostCollectionSurface
    ) -> Bool {
        switch surface {
        case .sidebar:
            return true
        case .navigator:
            return true
        }
    }

    private var personalHostNavigatorFooter: some View {
        HStack(spacing: 8) {
            Label(
                "\(model.profiles.count)",
                systemImage: "internaldrive"
            )
            .help(UpdateLocalization.text(
                ru: "Личных хостов: \(model.profiles.count)",
                en: "Personal Hosts: \(model.profiles.count)"
            ))

            Spacer()

            Menu {
                Button(
                    UpdateLocalization.text(
                        ru: "Новая папка для выбранного Host…",
                        en: "New Folder for Selected Host…"
                    ),
                    systemImage: "folder.badge.plus"
                ) {
                    preparePersonalFolderCreator()
                }

                Divider()

                Button(
                    UpdateLocalization.text(ru: "Без папки", en: "No Folder")
                ) {
                    model.moveProfile(
                        profileID: model.selectedProfile.id,
                        toFolder: ""
                    )
                }
                ForEach(model.profileGroupNames, id: \.self) { groupName in
                    Button(groupName) {
                        model.moveProfile(
                            profileID: model.selectedProfile.id,
                            toFolder: groupName
                        )
                    }
                }
            } label: {
                Label(
                    UpdateLocalization.text(ru: "Папка", en: "Folder"),
                    systemImage: "folder"
                )
            }
            .disabled(model.selectedProfileOrNil == nil)
            .help(UpdateLocalization.text(
                ru: "Создать папку или переместить выбранный Host",
                en: "Create a folder or move the selected Host"
            ))

            Menu {
                Button(
                    UpdateLocalization.text(ru: "Новый RDP", en: "New RDP"),
                    systemImage: "desktopcomputer"
                ) {
                    model.addProfile(connectionType: .rdp)
                }
                Button(
                    UpdateLocalization.text(ru: "Новый SSH", en: "New SSH"),
                    systemImage: "terminal"
                ) {
                    model.addProfile(connectionType: .ssh)
                }
                Button(
                    UpdateLocalization.text(ru: "Новый Telnet", en: "New Telnet"),
                    systemImage: "network"
                ) {
                    model.addProfile(connectionType: .telnet)
                }
                Button(
                    UpdateLocalization.text(ru: "Новый Serial", en: "New Serial"),
                    systemImage: "cable.connector"
                ) {
                    model.addProfile(connectionType: .serial)
                }
            } label: {
                Label(
                    UpdateLocalization.text(ru: "Добавить Host", en: "Add Host"),
                    systemImage: "plus"
                )
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(10)
    }

    private func personalHostsPresentationID(
        for surface: PersonalHostCollectionSurface
    ) -> UUID {
        switch surface {
        case .sidebar:
            personalHostSidebarPresentationID
        case .navigator:
            personalHostNavigatorPresentationID
        }
    }

    private func activeTunnelCount(for profileID: UUID) -> Int {
        model.sshTunnels.values.filter { $0.profileID == profileID }.count
    }

    @MainActor
    private func refreshCloudSessionAvailability(
        userInitiated: Bool = false,
        completion: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        let request = UUID()
        cloudSessionAvailabilityRequest = request
        let address = cloudEndpoint
        let endpoint = try? SelectiveRemoteCloudEndpoint.normalized(address)
        Task { @MainActor in
            let available: Bool
            if let endpoint {
                available = await CloudSessionAvailability.shared.check(
                    endpoint: endpoint, deviceID: cloudDeviceID, client: cloudClient, userInitiated: userInitiated
                )
            } else {
                available = false
            }
            guard cloudSessionAvailabilityRequest == request, cloudEndpoint == address else { return }
            cloudSessionAvailable = available
            if !available {
                if endpoint == nil || teamHosts.hosts.isEmpty {
                    hostScope = .personal
                }
                notificationAccountID = nil
                notificationCenter.setAccount(nil)
            }
            completion(available)
        }
    }

    private func openCloudManagement() {
        refreshCloudSessionAvailability(userInitiated: true) { available in
            if available { openWindow(id: SelectiveRemoteWindowID.teams) }
            else { showsCloudOnboarding = true }
        }
    }

    @MainActor
    private func refreshNotificationSources() async {
        guard cloudSessionAvailable,
              let endpoint = try? SelectiveRemoteCloudEndpoint.normalized(cloudEndpoint)
        else {
            notificationAccountID = nil
            notificationCenter.setAccount(nil)
            return
        }
        guard !Task.isCancelled else { return }
        let sourceEndpoint = cloudEndpoint
        if notificationAccountEndpoint != endpoint.absoluteString {
            notificationCenter.setAccount(nil)
            notificationAccountID = nil
            notificationAccountEndpoint = endpoint.absoluteString
        }
        let sourceRevision = notificationCenter.sessionRevision
        let poll = CloudNotificationPoll(client: cloudClient, endpoint: endpoint)
        guard let user = try? await poll.currentUser(),
              cloudEndpoint == sourceEndpoint, cloudSessionAvailable,
              notificationCenter.sessionRevision == sourceRevision
        else { return }
        let sameAccount = notificationAccountID == user.id
        notificationCenter.setAccount(user.id)
        notificationAccountID = user.id
        let accountRevision = notificationCenter.sessionRevision
        if sameAccount {
            notificationCenter.applySyncSnapshot(syncPresentation.personal)
            notificationCenter.applySyncSnapshot(syncPresentation.team)
        }
        if let invitations = try? await poll.pendingTeamInvitations(),
           cloudEndpoint == sourceEndpoint, cloudSessionAvailable,
           notificationAccountID == user.id,
           notificationCenter.currentAccountID == user.id,
           notificationCenter.sessionRevision == accountRevision {
            notificationCenter.reconcileInvitations(invitations.map {
                (id: $0.id, teamID: $0.teamID)
            })
        }
        // A denial on the legacy list must stop the signed-list read before another prompt.
        let devices = try? await poll.pendingDeviceIDs()
        guard let signed = try? await poll.deviceTrustRequests(),
              !Task.isCancelled, cloudEndpoint == sourceEndpoint, cloudSessionAvailable,
              notificationAccountID == user.id,
              notificationCenter.currentAccountID == user.id,
              notificationCenter.sessionRevision == accountRevision
        else { return }

        let ownID = UUID(uuidString: cloudDeviceID)
        async let ownDeviceProof: Void = { @MainActor [cloudClient, notificationCenter] in
            guard !Task.isCancelled, notificationCenter.sessionRevision == accountRevision,
                  let ownID, let offered = signed.first(where: {
                      $0.deviceID == ownID && $0.keyVersion == 1
                          && $0.status == "challenged" && $0.challengeState == "offered"
                  }),
                  let challengeID = offered.challengeID,
                  self.pairedDeviceProofsInFlight.insert(challengeID).inserted
            else { return }
            defer { self.pairedDeviceProofsInFlight.remove(challengeID) }
            let trust = SelectiveRemoteCloudDeviceTrustCoordinator(endpoint: endpoint,
                client: cloudClient, accountID: user.id, deviceID: ownID)
            // A locally paired Mac can prove possession of its own key in the background.
            // Only the custodian can sign a new device into the directory.
            try? await trust.answerPairedDeviceChallenge(offered)
        }()

        guard !Task.isCancelled, cloudEndpoint == sourceEndpoint, cloudSessionAvailable,
              notificationCenter.sessionRevision == accountRevision,
              UUID(uuidString: cloudDeviceID) == ownID
        else { return }

        let secured = Set(signed.map(\.deviceID))
        let actionable = signed.filter {
            $0.deviceID != ownID && ["pending", "challenged", "answered"].contains($0.status)
        }
        notificationCenter.reconcileDevices(
            actionable.map(\.requestID) + (devices ?? []).filter { $0 != ownID && !secured.contains($0) },
            complete: devices != nil
        )
        await ownDeviceProof
    }

    private func openCloudDevices() {
        refreshCloudSessionAvailability(userInitiated: true) { available in
            if available {
                showsDeviceTrust = true
                return
            }
            guard let endpoint = try? SelectiveRemoteCloudEndpoint.normalized(cloudEndpoint),
                  let url = SelectiveRemoteCloudPortalURL.devices(endpoint: endpoint)
            else { return }
            NSWorkspace.shared.open(url)
        }
    }

    private func openNotification(_ item: NotificationItem) {
        showsNotifications = false
        switch item.kind {
        case .deviceApproval:
            openCloudDevices()
        case .invitation:
            openCloudManagement()
        case .syncError, .conflict:
            showsSyncCenter = true
        case .failClosed, .wrapperIssue, .accessGained, .accessLost:
            refreshCloudSessionAvailability(userInitiated: true) { available in
                if available { openWindow(id: SelectiveRemoteWindowID.teams) }
                else { showsSyncCenter = true }
            }
        case .hostIdentity:
            guard let id = UUID(uuidString: item.sourceID) else { return }
            if model.profiles.contains(where: { $0.id == id }) {
                model.selectProfile(id)
                openPersonalHosts()
                selectedTab = .security
                model.connect()
            } else if let host = teamHosts.hosts.first(where: { $0.id == id }) {
                openTeamHostCard(host)
                openTeamTerminal(host, username: host.profile.username,
                                 temporaryPassword: host.credentials.password)
            }
        }
    }

    private func openProfile(_ profileID: UUID) {
        guard SelectiveRemoteHostSelectionTransition.needsTransition(
            currentID: model.selectedProfileID?.uuidString,
            requestedID: profileID.uuidString,
            detailsVisible: personalHostDetailVisible,
            alreadyInHosts: hostScope == .personal && mainArea == .hosts
        ) else { return }
        model.selectProfile(profileID)
        personalHostDetailVisible = true
        openPersonalHosts()
    }

    private func preparePersonalFolderCreator() {
        newPersonalFolderName = ""
        newPersonalFolderParent = SelectiveRemoteHostFolderPath.normalize(
            model.selectedProfile.group
        )
        showsPersonalFolderCreator = true
    }

    private func movePersonalProfile(
        _ values: [String],
        toFolder folder: String,
        before targetID: UUID? = nil,
        beforeFolder: String? = nil
    ) -> Bool {
        guard let value = values.first else { return false }
        if value.hasPrefix("personal-folder:") {
            let source = String(value.dropFirst("personal-folder:".count))
            let parent: String
            if beforeFolder != nil {
                parent = folder.split(separator: "/").dropLast().joined(separator: "/")
            } else {
                parent = folder
            }
            return model.moveProfileFolder(source, toParent: parent, before: beforeFolder)
        }
        guard value.hasPrefix("personal-host:"),
              let profileID = UUID(uuidString: String(value.dropFirst("personal-host:".count)))
        else { return false }
        model.moveProfile(profileID: profileID, toFolder: folder, before: targetID)
        return true
    }

    @ViewBuilder
    private func personalHostInsertionIndicator(for profileID: UUID) -> some View {
        if personalHostDropTargetID == profileID {
            Capsule()
                .fill(Color.accentColor)
                .frame(height: 3)
                .padding(.horizontal, 4)
                .shadow(color: Color.accentColor.opacity(0.45), radius: 3)
                .transition(.opacity.combined(with: .scale(scale: 0.82, anchor: .center)))
                .accessibilityHidden(true)
        }
    }

    private func setPersonalHostDropTarget(_ profileID: UUID?) {
        guard personalHostDropTargetID != profileID else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            personalHostDropTargetID = profileID
        }
    }

    private var personalFolderPaths: [String] {
        var paths = Set<String>()
        for profile in model.profiles {
            let components = SelectiveRemoteHostFolderPath.components(profile.group)
            guard !components.isEmpty else { continue }
            for depth in 1...components.count {
                paths.insert(components.prefix(depth).joined(separator: "/"))
            }
        }
        return paths.sorted { lhs, rhs in
            lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    private var personalFolderCreator: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(
                UpdateLocalization.text(ru: "Новая папка", en: "New Folder"),
                systemImage: "folder.badge.plus"
            )
            .font(.title2.bold())

            Text(UpdateLocalization.text(
                ru: "Выбранный Host будет перемещён в новую папку. Чтобы создать папку внутри папки, выберите родительскую.",
                en: "The selected Host will move into the new folder. Choose a parent to create a nested folder."
            ))
            .foregroundStyle(.secondary)

            Picker(
                UpdateLocalization.text(ru: "Родительская папка", en: "Parent Folder"),
                selection: $newPersonalFolderParent
            ) {
                Text(UpdateLocalization.text(ru: "Корень", en: "Root")).tag("")
                ForEach(personalFolderPaths, id: \.self) { path in
                    Text(path).tag(path)
                }
            }

            TextField(
                UpdateLocalization.text(ru: "Название папки", en: "Folder Name"),
                text: $newPersonalFolderName
            )
            .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), role: .cancel) {
                    showsPersonalFolderCreator = false
                }
                Button(UpdateLocalization.text(ru: "Создать и переместить", en: "Create and Move")) {
                    let component = SelectiveRemoteHostFolderPath.normalize(newPersonalFolderName)
                    let path = SelectiveRemoteHostFolderPath.normalize(
                        [newPersonalFolderParent, component]
                            .filter { !$0.isEmpty }
                            .joined(separator: "/")
                    )
                    guard !component.isEmpty, !path.isEmpty else { return }
                    model.moveProfile(profileID: model.selectedProfile.id, toFolder: path)
                    showsPersonalFolderCreator = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(SelectiveRemoteHostFolderPath.normalize(newPersonalFolderName).isEmpty)
            }
        }
        .padding(24)
        .frame(minWidth: 480)
    }

    @ViewBuilder
    private func profileContextMenu(_ item: ConnectionProfile) -> some View {
        if model.isSessionRunning(profileID: item.id)
            || model.isSSHTerminalRunning(profileID: item.id) {
            Button("Отключить", systemImage: "stop.fill", role: .destructive) {
                model.disconnect(profileID: item.id)
            }
        } else {
            Button(
                item.connectionType == .rdp
                    ? UpdateLocalization.text(ru: "Подключить RDP", en: "Connect RDP")
                    : UpdateLocalization.text(ru: "Подключить \(item.connectionType.title)", en: "Connect \(item.connectionType.title)"),
                systemImage: item.connectionType == .rdp ? "play.fill" : "terminal"
            ) {
                model.selectProfile(item.id)
                openPersonalHosts()
                if item.connectionType != .rdp {
                    selectedTab = .terminal
                }
                model.connect()
            }
        }

        if item.connectionType != .rdp {
            Button("Открыть терминал", systemImage: "terminal") {
                model.selectProfile(item.id)
                openPersonalHosts()
                selectedTab = .terminal
            }
        }

        if item.connectionType == .ssh {
            Button("Открыть SFTP", systemImage: "folder.badge.gearshape") {
                model.selectProfile(item.id)
                openPersonalHosts()
                selectedTab = .sftp
            }
            Button("Открыть туннели", systemImage: "arrow.left.arrow.right") {
                model.selectProfile(item.id)
                openPersonalHosts()
                selectedTab = .forwarding
            }
        }

        Button("Изменить", systemImage: "pencil") {
            model.selectProfile(item.id)
            openPersonalHosts()
            selectedTab = .general
        }

        Divider()
        Button(
            item.isFavorite ? "Убрать из избранного" : "В избранное",
            systemImage: item.isFavorite ? "star.slash" : "star"
        ) {
            model.toggleFavorite(profileID: item.id)
        }
        Menu("Теги", systemImage: "tag") {
            ForEach(model.profileTagNames, id: \.self) { tag in
                let assigned = item.tags.contains {
                    $0.compare(
                        tag,
                        options: [.caseInsensitive, .diacriticInsensitive]
                    ) == .orderedSame
                }
                Button(assigned
                    ? UpdateLocalization.text(ru: "Убрать «\(tag)»", en: "Remove ‘\(tag)’")
                    : UpdateLocalization.text(ru: "Добавить «\(tag)»", en: "Add ‘\(tag)’")) {
                    if assigned {
                        model.removeProfileTag(tag, from: item.id)
                    } else {
                        model.addProfileTag(tag, to: item.id)
                    }
                }
            }
            if model.profileTagNames.isEmpty {
                Text("Создайте тег в настройках профиля")
            }
        }
        Menu(
            UpdateLocalization.text(ru: "Переместить в папку", en: "Move to Folder"),
            systemImage: "folder"
        ) {
            Button(UpdateLocalization.text(ru: "Без папки", en: "No Folder")) {
                model.moveProfile(profileID: item.id, toFolder: "")
            }
            if !model.profileGroupNames.isEmpty { Divider() }
            ForEach(model.profileGroupNames, id: \.self) { groupName in
                Button(groupName) {
                    model.moveProfile(profileID: item.id, toFolder: groupName)
                }
            }
        }
        Button("Создать копию", systemImage: "doc.on.doc") {
            model.selectProfile(item.id)
            model.duplicateSelectedProfile()
        }
        Button(
            UpdateLocalization.text(ru: "Поделиться с командой…", en: "Share with Team…"),
            systemImage: "person.2.badge.plus"
        ) {
            do {
                guard let deviceID = UUID(uuidString: cloudDeviceID), deviceID.isSelectiveRemoteCloudUUID
                else { throw SelectiveRemoteCloudError.authenticationRequired }
                let delivery = try SelectiveRemoteTeamMutationDelivery(endpoint: cloudEndpoint, deviceID: deviceID)
                guard let current = model.profiles.first(where: { $0.id == item.id })
                else { throw SelectiveRemoteCloudError.invalidRequest }
                try delivery.check(currentEndpoint: cloudEndpoint, currentDeviceID: deviceID)
                profileToShare = .init(profile: current, delivery: delivery)
            } catch { model.errorMessage = error.localizedDescription }
        }
        Divider()
        Button("Удалить", systemImage: "trash", role: .destructive) {
            personalHostPendingDeletion = item
        }
    }

    private var detail: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [
                    SelectiveRemoteWorkspaceChrome.accent.opacity(0.075),
                    Color(nsColor: .windowBackgroundColor),
                    Color(nsColor: .windowBackgroundColor)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            switch mainArea {
            case .connectionCenter:
                connectionCenterDetail
            case .worksets:
                WorksetsView(
                    store: model.worksets,
                    profiles: model.profiles,
                    runningRDP: Set(model.sessions.keys),
                    openHosts: openPersonalHosts,
                    openEntry: openWorksetEntry
                )
            case .hosts:
                if hostScope == .personal {
                    personalHostsManagementDetail
                        .id("personal-host-detail-\(hostScopePresentationID)")
                } else {
                    VStack(spacing: 0) {
                        if let route = teamHostsRoute {
                            HStack {
                                Label(route.title, systemImage: "person.3")
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Button(UpdateLocalization.text(ru: "Все команды", en: "All Teams")) {
                                    clearTeamHostsRoute()
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            Divider()
                        }
                        SelectiveRemoteTeamHostsView(
                            store: teamHosts,
                            model: model,
                            selectedHostID: $selectedTeamHostID,
                            requestedAction: $requestedTeamHostAction,
                            searchText: $teamHostSearchText,
                            route: teamHostsRoute,
                            onOpenTerminal: openTeamTerminal,
                            onOpenSFTP: openTeamSFTP,
                            onShowPersonal: {
                                hostScope = .personal
                                refreshHostPresentations()
                            }
                        )
                        .id("team-host-detail-\(hostScopePresentationID)")
                    }
                }
            case .snippets:
                TerminalSnippetsLibraryView(
                    store: snippets,
                    teamStore: teamSnippets,
                    model: model
                )
            case .activity:
                ConnectionActivityView(store: model.connectionActivity)
            case .sessionLogs:
                TerminalSessionLogsView(store: model.terminalSessionLogs)
            case .ssh:
                globalTerminalDetail
            case .terminal:
                localTerminalDetail
            case .sftp:
                globalSFTPDetail
            case .diagnostics:
                DiagnosticsCenterView(
                    model: model,
                    onOpenCloudManagement: {
                        openCloudManagement()
                    },
                    onOpenSyncCenter: { showsSyncCenter = true },
                    cloudSyncRequestID: diagnosticsCloudSyncRequestID
                )
            case .keychain:
                credentialVaultDetail
            case .forwarding:
                ForwardingManagerView(
                    model: model,
                    onOpenTerminal: openForwardingTerminal,
                    onOpenProfile: openForwardingProfile
                )
            }
        }
    }

    private var connectionCenterDetail: some View {
        ConnectionCenterView(
            model: model,
            sftpWorkspace: model.sftpWorkspace,
            onOpen: openConnectionCenterSource,
            onReconnect: model.reconnectConnectionCenterSource,
            onDisconnect: model.disconnectConnectionCenterSource,
            onRefresh: model.refreshConnectionCenterRuntimeState,
            openWorksets: { setMainArea(.worksets) }
        )
    }

    private var profileDetail: some View {
        Group {
            if model.selectedProfileOrNil == nil {
                ContentUnavailableView {
                    Label(
                        UpdateLocalization.text(ru: "Нет подключений", en: "No Connections"),
                        systemImage: "rectangle.stack.badge.questionmark"
                    )
                }
            } else if profile.connectionType == .rdp {
                rdpProfileWorkspace
            } else if profile.connectionType == .ssh {
                sshProfileWorkspace
            } else {
                terminalTransportProfileWorkspace
            }
        }
    }

    private var terminalTransportProfileWorkspace: some View {
        VStack(spacing: 0) {
            if selectedTab == .terminal {
                VStack(spacing: 0) {
                    HStack {
                        Button(
                            UpdateLocalization.text(
                                ru: "Настройки подключения",
                                en: "Connection Settings"
                            ),
                            systemImage: "chevron.left"
                        ) {
                            selectedTab = .general
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Text(profile.friendlyName)
                            .font(.headline)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 14)

                    terminalPanel
                        .id(profile.id)
                        .padding(18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 14) {
                            Image(systemName: profile.connectionType.systemImage)
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 48, height: 48)
                                .background(
                                    Color.accentColor.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                                )
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.friendlyName)
                                    .font(.title2.bold())
                                Text(
                                    profile.connectionType == .telnet
                                        ? UpdateLocalization.text(
                                            ru: "Telnet-подключение без шифрования",
                                            en: "Unencrypted Telnet connection"
                                        )
                                        : UpdateLocalization.text(
                                            ru: "Последовательное подключение к устройству",
                                            en: "Serial device connection"
                                        )
                                )
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(
                                UpdateLocalization.text(ru: "Открыть терминал", en: "Open Terminal"),
                                systemImage: "terminal"
                            ) {
                                selectedTab = .terminal
                                model.connect()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.canConnect)
                        }

                        generalSettings
                    }
                    .frame(maxWidth: 1100, alignment: .leading)
                    .padding(24)
                }
                connectionBar
            }
        }
        .groupBoxStyle(ModernGroupBoxStyle())
        .controlSize(.large)
    }

    private var sshProfileWorkspace: some View {
        VStack(spacing: 0) {
            if sshWorkspaceTabs.contains(selectedTab) {
                sshRuntimeWorkspace
            } else {
                GeometryReader { proxy in
                    VStack(alignment: .leading, spacing: 18) {
                        sshWorkspaceHeader

                        if AdaptiveWorkspaceLayout.usesSingleColumnProfileEditor(
                            width: proxy.size.width
                        ) {
                            VStack(alignment: .leading, spacing: 12) {
                                compactProfileSectionPicker
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 18) {
                                        sshSectionHeading
                                        sshQuickFacts
                                        selectedSettingsContent
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.bottom, 20)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        } else {
                            HStack(alignment: .top, spacing: 16) {
                                sshSectionRail
                                    .frame(width: 205)
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 18) {
                                        sshSectionHeading
                                        sshQuickFacts
                                        selectedSettingsContent
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.bottom, 20)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                if AdaptiveWorkspaceLayout.showsProfileInspector(
                                    width: proxy.size.width
                                ) {
                                    sshProfileInspector
                                        .frame(width: 270)
                                }
                            }
                            .frame(maxWidth: 1380, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }

                connectionBar
            }
        }
        .groupBoxStyle(ModernGroupBoxStyle())
        .controlSize(.large)
    }

    private var sshWorkspaceTabs: [ProfileTab] {
        [.terminal, .sftp, .forwarding]
    }

    private var sshRuntimeWorkspace: some View {
        VStack(spacing: 0) {
            if !terminalFocusMode {
                sshCompactWorkspaceHeader
            } else if selectedTab != .terminal {
                focusExitBar
            }

            sshRuntimeContent
                .padding(.horizontal, terminalFocusMode ? 10 : 18)
                .padding(.top, terminalFocusMode ? 4 : 0)
                .padding(.bottom, terminalFocusMode ? 10 : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var focusExitBar: some View {
        HStack {
            Spacer()
            Button {
                setTerminalFocusMode(false)
            } label: {
                Label(
                    UpdateLocalization.text(ru: "Выйти из фокуса", en: "Exit Focus"),
                    systemImage: "arrow.down.right.and.arrow.up.left"
                )
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var sshRuntimeContent: some View {
        switch selectedTab {
        case .terminal:
            terminalPanel
                .id(profile.id)
        case .sftp:
            SFTPWorkspaceView(workspace: model.sftpWorkspace)
                .task(id: [profile.id, profileTabs.sftpSelectionID]) { [profileID = profile.id] in
                    guard !Task.isCancelled, profileID == profile.id else { return }
                    // Manual requests from Terminal Smart Links or "Open SFTP"
                    // must win over the default profile request.
                    if model.sftpWorkspace.pendingOpenRequest == nil {
                        model.sftpWorkspace.requestOpen(
                            connection: .savedProfile(profile.id),
                            path: nil
                        )
                    }
                }
                .layoutPriority(1)
        case .forwarding:
            PortForwardingView(profile: profile)
                .layoutPriority(1)
        default:
            EmptyView()
        }
    }

    private var sshCompactWorkspaceHeader: some View {
        ViewThatFits(in: .horizontal) {
            SelectiveRemoteMeasuredHeaderRow(minimumIdentityWidth: 220, spacing: 12) {
                sshHeaderIdentity(showsBadge: true)
            } trailing: {
                HStack(spacing: 12) {
                    sshWorkspaceSwitcher.frame(width: 260)
                    sshHeaderActions
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SelectiveRemoteMeasuredHeaderRow(minimumIdentityWidth: 220) {
                    sshHeaderIdentity(showsBadge: false)
                } trailing: {
                    sshHeaderActions
                }
                sshWorkspaceSwitcher
            }

            VStack(alignment: .leading, spacing: 8) {
                SelectiveRemoteMeasuredHeaderRow(minimumIdentityWidth: 180) {
                    sshHeaderIdentity(showsBadge: false)
                } trailing: {
                    sshHeaderActions
                }
                Menu {
                    ForEach(sshWorkspaceTabs) { tab in
                        Button {
                            selectedTab = tab
                        } label: {
                            Label(rdpTabTitle(tab), systemImage: tab.systemImage)
                        }
                    }
                } label: {
                    Label(rdpTabTitle(selectedTab), systemImage: selectedTab.systemImage)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel(UpdateLocalization.text(ru: "Рабочая область", en: "Workspace"))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 1)
        }
    }

    private func sshHeaderIdentity(showsBadge: Bool) -> some View {
        SelectiveRemoteSSHHeaderIdentity(
            title: profile.friendlyName.isEmpty ? "SSH" : profile.friendlyName,
            endpoint: sshEndpointLabel,
            showsBadge: showsBadge
        )
    }

    private var sshHeaderActions: some View {
        HStack(spacing: 7) {
            Button {
                selectedTab = .general
            } label: {
                Label(
                    UpdateLocalization.text(ru: "Настройки", en: "Settings"),
                    systemImage: "slider.horizontal.3"
                )
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .help(UpdateLocalization.text(ru: "Настройки профиля", en: "Profile Settings"))

            Button {
                setTerminalFocusMode(true)
            } label: {
                Label(
                    UpdateLocalization.text(ru: "Фокус", en: "Focus"),
                    systemImage: "arrow.up.left.and.arrow.down.right"
                )
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .help(
                UpdateLocalization.text(
                    ru: "Скрыть навигацию и отдать рабочей области максимум места",
                    en: "Hide navigation and maximize the workspace"
                )
            )
        }
    }

    private var sshWorkspaceSwitcher: some View {
        Picker(
            UpdateLocalization.text(ru: "Рабочая область", en: "Workspace"),
            selection: Binding(get: { selectedTab }, set: { selectedTab = $0 })
        ) {
            ForEach(sshWorkspaceTabs) { tab in
                Label(rdpTabTitle(tab), systemImage: tab.systemImage)
                    .tag(tab)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(maxWidth: .infinity)
    }

    private var sshWorkspaceHeader: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.indigo, Color.purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "terminal.fill")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 56, height: 56)
            .shadow(color: Color.indigo.opacity(0.20), radius: 9, y: 4)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(
                        profile.friendlyName.isEmpty
                            ? UpdateLocalization.text(
                                ru: "Новое SSH-подключение",
                                en: "New SSH connection"
                            )
                            : profile.friendlyName
                    )
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .lineLimit(1)

                    Text("SSH")
                        .font(.caption2.bold())
                        .foregroundStyle(Color.indigo)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.indigo.opacity(0.10), in: Capsule())
                }

                HStack(spacing: 9) {
                    Label(sshEndpointLabel, systemImage: "network")

                    Label(
                        profile.sshAuthenticationMode.title,
                        systemImage: profile.sshAuthenticationMode.systemImage
                    )

                    if sshJumpHostProfile != nil {
                        Label("Jump Host", systemImage: "server.rack")
                    }

                    if model.selectedProfileHasActiveTunnels {
                        Label(
                            UpdateLocalization.text(ru: "Туннель активен", en: "Tunnel active"),
                            systemImage: "arrow.left.arrow.right"
                        )
                        .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button { model.toggleFavorite() } label: {
                Image(systemName: profile.isFavorite ? "star.fill" : "star")
            }
            .buttonStyle(.bordered)
            .help(UpdateLocalization.text(ru: "Избранное", en: "Favorite"))
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.075))
        }
    }

    private var sshSectionRail: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(UpdateLocalization.text(ru: "НАСТРОЙКА И РАБОТА", en: "SETTINGS & WORK"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)

            ForEach(availableTabs) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.systemImage)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(rdpTabTitle(tab))
                                .font(.subheadline.weight(.semibold))
                            Text(rdpTabSubtitle(tab))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 0)

                        if selectedTab == tab {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                        }
                    }
                    .foregroundStyle(selectedTab == tab ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(
                    selectedTab == tab ? Color.accentColor.opacity(0.11) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }

            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 7) {
                Label(
                    UpdateLocalization.text(ru: "Автосохранение", en: "Auto Save"),
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)

                Text(
                    UpdateLocalization.text(
                        ru: "Настройки применяются при следующем подключении.",
                        en: "Settings apply to the next connection."
                    )
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.065))
        }
    }

    private var sshSectionHeading: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.accentColor.opacity(0.10))
                Image(systemName: selectedTab.systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(rdpTabTitle(selectedTab))
                    .font(.title2.bold())
                Text(rdpTabDescription(selectedTab))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }

    private var sshQuickFacts: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 155), spacing: 10)],
            alignment: .leading,
            spacing: 10
        ) {
            rdpFactCard(
                UpdateLocalization.text(ru: "SSH-сервер", en: "SSH server"),
                value: profile.host.isEmpty ? "—" : profile.host,
                systemImage: "server.rack"
            )
            rdpFactCard(
                UpdateLocalization.text(ru: "Пользователь", en: "User"),
                value: profile.username.isEmpty ? "—" : profile.username,
                systemImage: "person"
            )
            rdpFactCard(
                UpdateLocalization.text(ru: "Порт", en: "Port"),
                value: "\(profile.sshPort)",
                systemImage: "number"
            )
            rdpFactCard(
                UpdateLocalization.text(ru: "Маршрут", en: "Route"),
                value: sshJumpHostProfile.map {
                    $0.friendlyName.isEmpty
                        ? ($0.host.isEmpty ? "Jump Host" : $0.host)
                        : $0.friendlyName
                } ?? UpdateLocalization.text(ru: "Прямое", en: "Direct"),
                systemImage: "point.3.connected.trianglepath.dotted"
            )
        }
    }

    private var sshProfileInspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(UpdateLocalization.text(ru: "Сводка", en: "Summary"))
                    .font(.headline)
                Spacer()
                Circle()
                    .fill(model.canConnect ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
            }

            VStack(spacing: 8) {
                rdpRouteNode(
                    title: UpdateLocalization.text(ru: "Ваш Mac", en: "Your Mac"),
                    subtitle: "Selective Remote",
                    systemImage: "macbook"
                )
                Image(systemName: "arrow.down")
                    .foregroundStyle(.secondary)

                if let jump = sshJumpHostProfile {
                    rdpRouteNode(
                        title: jump.friendlyName.isEmpty ? "Jump Host" : jump.friendlyName,
                        subtitle: sshEndpointLabel(for: jump),
                        systemImage: "server.rack"
                    )
                    Image(systemName: "arrow.down")
                        .foregroundStyle(.secondary)
                }

                rdpRouteNode(
                    title: profile.friendlyName.isEmpty ? "SSH" : profile.friendlyName,
                    subtitle: sshEndpointLabel,
                    systemImage: "terminal"
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 13))

            Divider()

            rdpSummaryLine(
                UpdateLocalization.text(ru: "Аутентификация", en: "Authentication"),
                value: profile.sshAuthenticationMode.title
            )
            rdpSummaryLine(
                "Terminal",
                value: profile.sshTerminalProtocol.title
            )
            rdpSummaryLine(
                UpdateLocalization.text(ru: "Host key", en: "Host key"),
                value: profile.sshHostKeyPolicy.title
            )
            rdpSummaryLine(
                UpdateLocalization.text(ru: "Keepalive", en: "Keepalive"),
                value: "\(profile.sshKeepAliveSeconds) s"
            )
            rdpSummaryLine(
                UpdateLocalization.text(ru: "Сжатие", en: "Compression"),
                value: profile.sshCompression
                    ? UpdateLocalization.text(ru: "Вкл.", en: "On")
                    : UpdateLocalization.text(ru: "Выкл.", en: "Off")
            )

            Divider()

            Text(UpdateLocalization.text(ru: "Рабочие области", en: "Workspaces"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            sshWorkspaceSummaryRow(
                .terminal,
                status: model.isSelectedSSHTerminalRunning
                    ? UpdateLocalization.text(ru: "Активен", en: "Active")
                    : UpdateLocalization.text(ru: "Готов", en: "Ready")
            )
            sshWorkspaceSummaryRow(
                .sftp,
                status: selectedProfileSFTPWorkspaceConnected
                    ? UpdateLocalization.text(ru: "Подключён", en: "Connected")
                    : UpdateLocalization.text(ru: "Готов", en: "Ready")
            )
            sshWorkspaceSummaryRow(
                .forwarding,
                status: model.selectedProfileHasActiveTunnels
                    ? UpdateLocalization.text(ru: "Активны", en: "Active")
                    : UpdateLocalization.text(ru: "Готов", en: "Ready")
            )

            Spacer(minLength: 0)
        }
        .padding(15)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.065))
        }
    }

    private func sshWorkspaceSummaryRow(_ tab: ProfileTab, status: String) -> some View {
        Button {
            selectedTab = tab
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.systemImage)
                    .frame(width: 18)
                Text(rdpTabTitle(tab))
                    .font(.caption)
                Spacer()
                Text(status)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sshJumpHostProfile: ConnectionProfile? {
        guard let jumpID = profile.sshJumpHostProfileID else { return nil }
        return model.profiles.first(where: { $0.id == jumpID })
    }

    private var sshEndpointLabel: String {
        sshEndpointLabel(for: profile)
    }

    private var selectedProfileSFTPWorkspaceConnected: Bool {
        model.sftpWorkspace.tabs.contains { tab in
            [tab.left, tab.right].contains { pane in
                pane.kind == .remote
                    && pane.connection?.profileID == profile.id
                    && pane.isReady
            }
        }
    }

    private func sshEndpointLabel(for profile: ConnectionProfile) -> String {
        let host = profile.host.isEmpty
            ? UpdateLocalization.text(ru: "сервер не указан", en: "server not set")
            : profile.host
        let endpoint = "\(host):\(profile.sshPort)"
        return profile.username.isEmpty ? endpoint : "\(profile.username)@\(endpoint)"
    }


    private var compactProfileSectionPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(availableTabs) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Label(rdpTabTitle(tab), systemImage: tab.systemImage)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .foregroundStyle(
                                selectedTab == tab ? Color.accentColor : Color.primary
                            )
                            .background(
                                selectedTab == tab
                                    ? Color.accentColor.opacity(0.12)
                                    : Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var rdpProfileWorkspace: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                VStack(alignment: .leading, spacing: 18) {
                    rdpWorkspaceHeader

                    if AdaptiveWorkspaceLayout.usesSingleColumnProfileEditor(
                        width: proxy.size.width
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            compactProfileSectionPicker
                            ScrollView {
                                VStack(alignment: .leading, spacing: 18) {
                                    rdpSectionHeading
                                    rdpQuickFacts
                                    selectedSettingsContent
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 20)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        HStack(alignment: .top, spacing: 16) {
                            rdpSectionRail
                                .frame(width: 205)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 18) {
                                    rdpSectionHeading
                                    rdpQuickFacts
                                    selectedSettingsContent
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 20)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            if AdaptiveWorkspaceLayout.showsProfileInspector(
                                width: proxy.size.width
                            ) {
                                rdpProfileInspector
                                    .frame(width: 270)
                            }
                        }
                        .frame(maxWidth: 1380, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }

            connectionBar
        }
        .groupBoxStyle(ModernGroupBoxStyle())
        .controlSize(.large)
    }

    private var rdpWorkspaceHeader: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.blue, Color.indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 56, height: 56)
            .shadow(color: Color.blue.opacity(0.20), radius: 9, y: 4)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(
                        profile.friendlyName.isEmpty
                            ? UpdateLocalization.text(
                                ru: "Новое RDP-подключение",
                                en: "New RDP connection"
                            )
                            : profile.friendlyName
                    )
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .lineLimit(1)

                    Text("RDP")
                        .font(.caption2.bold())
                        .foregroundStyle(Color.blue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.10), in: Capsule())
                }

                HStack(spacing: 9) {
                    Label(
                        profile.host.isEmpty
                            ? UpdateLocalization.text(
                                ru: "Компьютер не указан",
                                en: "Computer not set"
                            )
                            : profile.host,
                        systemImage: "network"
                    )

                    if model.selectedProfileHasSavedPassword {
                        Label(
                            UpdateLocalization.text(
                                ru: "Пароль в Keychain",
                                en: "Password in Keychain"
                            ),
                            systemImage: "key.fill"
                        )
                        .foregroundStyle(.green)
                    }

                    if !profile.gatewayHost.isEmpty {
                        Label("RD Gateway", systemImage: "building.2")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button { model.toggleFavorite() } label: {
                Image(systemName: profile.isFavorite ? "star.fill" : "star")
            }
            .buttonStyle(.bordered)
            .help(UpdateLocalization.text(ru: "Избранное", en: "Favorite"))
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.075))
        }
    }

    private var rdpSectionRail: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(UpdateLocalization.text(ru: "НАСТРОЙКА", en: "SETTINGS"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)

            ForEach(availableTabs) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.systemImage)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(rdpTabTitle(tab))
                                .font(.subheadline.weight(.semibold))
                            Text(rdpTabSubtitle(tab))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 0)

                        if selectedTab == tab {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                        }
                    }
                    .foregroundStyle(selectedTab == tab ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(
                    selectedTab == tab ? Color.accentColor.opacity(0.11) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }

            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 7) {
                Label(
                    UpdateLocalization.text(ru: "Автосохранение", en: "Auto Save"),
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)

                Text(
                    UpdateLocalization.text(
                        ru: "Изменения профиля сохраняются сразу.",
                        en: "Profile changes are saved immediately."
                    )
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 12)
            )
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.065))
        }
    }

    private var rdpSectionHeading: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.accentColor.opacity(0.10))
                Image(systemName: selectedTab.systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(rdpTabTitle(selectedTab))
                    .font(.title2.bold())
                Text(rdpTabDescription(selectedTab))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }

    private var rdpQuickFacts: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 155), spacing: 10)],
            alignment: .leading,
            spacing: 10
        ) {
            rdpFactCard(
                UpdateLocalization.text(ru: "Компьютер", en: "Computer"),
                value: profile.host.isEmpty ? "—" : profile.host,
                systemImage: "desktopcomputer"
            )
            rdpFactCard(
                UpdateLocalization.text(ru: "Пользователь", en: "User"),
                value: profile.username.isEmpty ? "—" : profile.username,
                systemImage: "person"
            )
            rdpFactCard(
                UpdateLocalization.text(ru: "Мониторы", en: "Displays"),
                value: "\(model.effectiveSelectedDisplayIDs.count)",
                systemImage: "display.2"
            )
            rdpFactCard(
                "Gateway",
                value: profile.gatewayHost.isEmpty
                    ? UpdateLocalization.text(ru: "Прямое", en: "Direct")
                    : profile.gatewayHost,
                systemImage: "point.3.connected.trianglepath.dotted"
            )
        }
    }

    private func rdpFactCard(
        _ title: String,
        value: String,
        systemImage: String
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
        .padding(11)
        .background(
            Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.055))
        }
    }

    private var rdpProfileInspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(UpdateLocalization.text(ru: "Сводка", en: "Summary"))
                    .font(.headline)
                Spacer()
                Circle()
                    .fill(
                        model.canConnect || model.isSelectedSessionRunning
                            ? Color.green
                            : Color.orange
                    )
                    .frame(width: 8, height: 8)
            }

            VStack(spacing: 8) {
                rdpRouteNode(
                    title: UpdateLocalization.text(ru: "Ваш Mac", en: "Your Mac"),
                    subtitle: "Selective Remote",
                    systemImage: "macbook"
                )
                Image(systemName: "arrow.down")
                    .foregroundStyle(.secondary)

                if !profile.gatewayHost.isEmpty {
                    rdpRouteNode(
                        title: "RD Gateway",
                        subtitle: profile.gatewayHost,
                        systemImage: "building.2"
                    )
                    Image(systemName: "arrow.down")
                        .foregroundStyle(.secondary)
                }

                rdpRouteNode(
                    title: "Windows",
                    subtitle: profile.host.isEmpty ? "—" : profile.host,
                    systemImage: "desktopcomputer"
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(
                Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 13)
            )

            Divider()

            rdpSummaryLine(
                UpdateLocalization.text(ru: "Режим окна", en: "Window mode"),
                value: profile.rdpWindowMode.title
            )
            rdpSummaryLine(
                UpdateLocalization.text(ru: "Масштаб", en: "Scale"),
                value: profile.windowsScale.title
            )
            rdpSummaryLine(
                UpdateLocalization.text(ru: "Качество", en: "Quality"),
                value: profile.rdpQuality.title
            )
            rdpSummaryLine(
                UpdateLocalization.text(ru: "Мониторы", en: "Displays"),
                value: "\(model.effectiveSelectedDisplayIDs.count)"
            )

            Divider()

            Text(UpdateLocalization.text(ru: "Перенаправления", en: "Redirection"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            rdpFeatureRow(
                UpdateLocalization.text(ru: "Микрофон", en: "Microphone"),
                enabled: profile.redirectMicrophone,
                systemImage: "mic"
            )
            rdpFeatureRow(
                UpdateLocalization.text(ru: "Камера", en: "Camera"),
                enabled: profile.redirectCamera,
                systemImage: "video"
            )
            rdpFeatureRow(
                UpdateLocalization.text(ru: "Принтеры", en: "Printers"),
                enabled: profile.redirectPrinters,
                systemImage: "printer"
            )

            Spacer(minLength: 0)
        }
        .padding(15)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.065))
        }
    }

    private func rdpRouteNode(
        title: String,
        subtitle: String,
        systemImage: String
    ) -> some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color.accentColor.opacity(0.10))
                Image(systemName: systemImage)
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(subtitle)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private func rdpSummaryLine(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    private func rdpFeatureRow(
        _ title: String,
        enabled: Bool,
        systemImage: String
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .frame(width: 18)
                .foregroundStyle(enabled ? Color.green : Color.secondary)
            Text(title)
                .font(.caption)
            Spacer()
            Text(
                enabled
                    ? UpdateLocalization.text(ru: "Вкл.", en: "On")
                    : UpdateLocalization.text(ru: "Выкл.", en: "Off")
            )
            .font(.caption2.weight(.semibold))
            .foregroundStyle(enabled ? Color.green : Color.secondary)
        }
    }

    private func rdpTabTitle(_ tab: ProfileTab) -> String {
        switch tab {
        case .general:
            UpdateLocalization.text(ru: "Основное", en: "General")
        case .authentication:
            UpdateLocalization.text(ru: "Аутентификация", en: "Authentication")
        case .route:
            UpdateLocalization.text(ru: "Маршрут", en: "Route")
        case .display:
            UpdateLocalization.text(ru: "Экран", en: "Display")
        case .devices:
            UpdateLocalization.text(ru: "Устройства", en: "Devices")
        case .folders:
            UpdateLocalization.text(ru: "Папки", en: "Folders")
        case .security:
            UpdateLocalization.text(ru: "Безопасность", en: "Security")
        case .terminal:
            UpdateLocalization.text(ru: "Терминал", en: "Terminal")
        case .automation:
            UpdateLocalization.text(ru: "Автоматизация", en: "Automation")
        case .sftp:
            "SFTP"
        case .forwarding:
            UpdateLocalization.text(ru: "Туннели", en: "Forwarding")
        }
    }

    private func rdpTabSubtitle(_ tab: ProfileTab) -> String {
        switch tab {
        case .general:
            UpdateLocalization.text(
                ru: "Адрес и учётная запись",
                en: "Address and account"
            )
        case .authentication:
            UpdateLocalization.text(
                ru: "Пароль, ключ или Touch ID",
                en: "Password, key, or Touch ID"
            )
        case .route:
            UpdateLocalization.text(
                ru: "Jump Host, proxy, OpenSSH",
                en: "Jump Host, proxy, OpenSSH"
            )
        case .display:
            UpdateLocalization.text(
                ru: "Мониторы и качество",
                en: "Displays and quality"
            )
        case .devices:
            UpdateLocalization.text(
                ru: "Звук, камера, клавиатура",
                en: "Audio, camera, keyboard"
            )
        case .folders:
            UpdateLocalization.text(
                ru: "Локальные ресурсы",
                en: "Local resources"
            )
        case .security:
            UpdateLocalization.text(
                ru: "Доверие и хранение",
                en: "Trust and storage"
            )
        case .terminal:
            UpdateLocalization.text(ru: "Командная строка", en: "Command line")
        case .automation:
            UpdateLocalization.text(ru: "Startup Snippets и группы", en: "Startup Snippets & groups")
        case .sftp:
            UpdateLocalization.text(ru: "Файлы и серверы", en: "Files & servers")
        case .forwarding:
            UpdateLocalization.text(ru: "Проброс портов", en: "Port forwarding")
        }
    }

    private func rdpTabDescription(_ tab: ProfileTab) -> String {
        switch tab {
        case .general:
            profile.connectionType == .ssh
                ? UpdateLocalization.text(
                    ru: "Название, адрес SSH-сервера, пользователь и порт.",
                    en: "Name, SSH server address, user, and port."
                )
                : UpdateLocalization.text(
                    ru: "Компьютер, пользователь, Keychain и RD Gateway.",
                    en: "Computer, user, Keychain, and RD Gateway."
                )
        case .authentication:
            UpdateLocalization.text(
                ru: "Выберите способ входа, пароль, SSH ID или ключ с Touch ID.",
                en: "Choose a sign-in method, password, SSH ID, or Touch ID key."
            )
        case .route:
            UpdateLocalization.text(
                ru: "Настройте Jump Host, HTTP/SOCKS proxy и параметры OpenSSH.",
                en: "Configure Jump Host, HTTP/SOCKS proxy, and OpenSSH options."
            )
        case .display:
            UpdateLocalization.text(
                ru: "Мониторы Mac, виртуальная схема Windows, масштаб и качество изображения.",
                en: "Mac displays, Windows virtual layout, scale, and image quality."
            )
        case .devices:
            UpdateLocalization.text(
                ru: "Звук, буфер обмена, клавиатура, микрофон, камера и принтеры.",
                en: "Audio, clipboard, keyboard, microphone, camera, and printers."
            )
        case .folders:
            UpdateLocalization.text(
                ru: "Папки Mac, которые будут доступны внутри Windows.",
                en: "Mac folders that will be available inside Windows."
            )
        case .security:
            UpdateLocalization.text(
                ru: "Доверие, Keychain, импорт и экспорт профиля.",
                en: "Trust, Keychain, profile import, and export."
            )
        case .terminal:
            UpdateLocalization.text(
                ru: "Полноразмерный Terminal Workspace этого SSH-профиля.",
                en: "Full-size Terminal Workspace for this SSH profile."
            )
        case .automation:
            UpdateLocalization.text(
                ru: "Startup Snippet, переменные и наследование настроек SSH-группы.",
                en: "Startup Snippet, variables, and SSH group inheritance."
            )
        case .sftp:
            UpdateLocalization.text(
                ru: "SFTP Workspace этого SSH-профиля: соседняя панель может быть этим Mac или другим сервером.",
                en: "SFTP Workspace for this SSH profile; the opposite pane can be this Mac or another server."
            )
        case .forwarding:
            UpdateLocalization.text(
                ru: "Локальные, удалённые и динамические SSH-туннели.",
                en: "Local, remote, and dynamic SSH tunnels."
            )
        }
    }


    private var globalTerminalDetail: some View {
        VStack(spacing: 0) {
            if !terminalFocusMode {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("SSH")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                        Text("SSH, Mosh, Telnet и Serial · вкладки и разделённые панели")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .padding(.bottom, 16)
            }

            globalTerminalPanel
                .padding(.horizontal, terminalFocusMode ? 10 : 28)
                .padding(.bottom, terminalFocusMode ? 10 : 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .groupBoxStyle(ModernGroupBoxStyle())
        .controlSize(.large)
    }

    private var localTerminalDetail: some View {
        VStack(spacing: 0) {
            if !terminalFocusMode {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Терминал")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                        Text("Локальный shell этого Mac · вкладки, история и сниппеты")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .padding(.bottom, 10)
            }

            LocalTerminalView(
                workspace: model.localTerminalWorkspace(),
                appearance: terminalAppearance,
                appAppearance: appAppearance,
                sshProfiles: sortedSSHProfiles,
                isFocusMode: terminalFocusMode,
                connect: { tab in
                    model.connectLocalTerminal(
                        connection: tab.connection,
                        tabID: tab.id,
                        session: tab.session
                    )
                },
                toggleFocusMode: {
                    setTerminalFocusMode(!terminalFocusMode)
                },
                executeSnippet: model.runTerminalSnippet
            )
            .padding(.horizontal, terminalFocusMode ? 0 : 10)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .controlSize(.large)
    }

    private var globalSFTPDetail: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(UpdateLocalization.text(ru: "Файлы SFTP", en: "SFTP"))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("Несколько SFTP-вкладок · Local ↔ Server · Server ↔ Server")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.top, 28)
            .padding(.bottom, 16)

            SFTPWorkspaceView(workspace: model.sftpWorkspace)
                .padding(.horizontal, 28)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .groupBoxStyle(ModernGroupBoxStyle())
        .controlSize(.large)
    }

    private var credentialVaultDetail: some View {
        CredentialVaultView(presentation: .embedded) { profileID in
            model.selectProfile(profileID)
            openPersonalHosts()
            selectedTab = .general
        }
        .environmentObject(model)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sortedSSHProfiles: [ConnectionProfile] {
        model.profiles
            .filter { $0.connectionType == .ssh }
            .sorted {
                $0.friendlyName.localizedStandardCompare($1.friendlyName)
                    == .orderedAscending
            }
    }

    private var sortedRemoteTerminalProfiles: [ConnectionProfile] {
        model.profiles
            .filter { $0.connectionType != .rdp }
            .sorted {
                $0.friendlyName.localizedStandardCompare($1.friendlyName)
                    == .orderedAscending
            }
    }

    @ViewBuilder
    private var selectedSettingsContent: some View {
        switch selectedTab {
        case .general: generalSettings
        case .authentication: sshAuthenticationSettings
        case .route: sshRouteSettings
        case .display: displaySettings
        case .devices: deviceSettings
        case .folders: folderSettings
        case .terminal: EmptyView()
        case .automation:
            SSHAutomationSettingsView(
                profile: profileBinding,
                sshProfiles: model.profiles.filter { $0.connectionType == .ssh }
            )
        case .sftp: EmptyView()
        case .forwarding: EmptyView()
        case .security: securitySettings
        }
    }

    private var terminalPanel: some View {
        SSHTerminalView(
            workspace: model.terminalWorkspace(profileID: profile.id),
            appearance: terminalAppearance,
            appAppearance: appAppearance,
            workspaceTitle: profile.friendlyName,
            defaultProfileID: profile.id,
            locksPrimaryConnection: true,
            sshProfiles: sortedRemoteTerminalProfiles,
            hasInstallableKey: profile.connectionType == .ssh
                && model.selectedSSHKey?.publicKeyPath != nil,
            isFocusMode: terminalFocusMode,
            connect: { tab, temporaryPassword in
                model.connectTerminal(
                    connection: tab.connection,
                    tabID: tab.id,
                    session: tab.session,
                    temporaryPassword: temporaryPassword
                )
            },
            installKey: model.installSelectedSSHPublicKey,
            toggleFocusMode: {
                setTerminalFocusMode(!terminalFocusMode)
            },
            openSFTP: { tab in
                model.sftpWorkspace.requestOpen(
                    connection: tab.connection,
                    path: nil
                )
                selectedTab = .sftp
            },
            openSFTPPath: { tab, path in
                model.sftpWorkspace.requestOpen(
                    connection: tab.connection,
                    path: path
                )
                selectedTab = .sftp
            },
            openSnippetLibrary: {
                setMainArea(.snippets)
            },
            executeSnippet: model.runTerminalSnippet,
            discoverContext: { tab in
                try await model.discoverTerminalContext(
                    connection: tab.connection,
                    tabID: tab.id
                )
            }
        )
    }

    private var globalTerminalPanel: some View {
        let profiles = sortedRemoteTerminalProfiles
        return SSHTerminalView(
            workspace: model.globalTerminalWorkspace(),
            appearance: terminalAppearance,
            appAppearance: appAppearance,
            workspaceTitle: "SSH",
            defaultProfileID: profiles.first?.id,
            locksPrimaryConnection: false,
            sshProfiles: profiles,
            hasInstallableKey: false,
            isFocusMode: terminalFocusMode,
            connect: { tab, temporaryPassword in
                model.connectTerminal(
                    connection: tab.connection,
                    tabID: tab.id,
                    session: tab.session,
                    temporaryPassword: temporaryPassword
                )
            },
            installKey: {},
            toggleFocusMode: {
                setTerminalFocusMode(!terminalFocusMode)
            },
            openSFTP: { tab in
                model.sftpWorkspace.requestOpen(
                    connection: tab.connection,
                    path: nil
                )
                setMainArea(.sftp)
            },
            openSFTPPath: { tab, path in
                model.sftpWorkspace.requestOpen(
                    connection: tab.connection,
                    path: path
                )
                setMainArea(.sftp)
            },
            openSnippetLibrary: {
                setMainArea(.snippets)
            },
            executeSnippet: model.runTerminalSnippet,
            discoverContext: { tab in
                try await model.discoverTerminalContext(
                    connection: tab.connection,
                    tabID: tab.id
                )
            }
        )
    }


    private func restoreProfileTab() {
        profileTabs.restore(profile.id, type: profile.connectionType, defaults: NativeCloudWorkspace.current.defaults)
    }

    private func openQuickConnectSSH(_ request: QuickConnectSSHRequest) {
        let connection: TerminalTabConnection
        let temporaryPassword: String?

        if request.saveAsProfile {
            guard let profileID = model.saveQuickConnectSSHProfile(request) else { return }
            connection = .savedProfile(profileID)
            temporaryPassword = nil
        } else {
            connection = .custom(
                host: request.target.host,
                username: request.target.username,
                port: request.target.port,
                authenticationMode: request.authenticationMode,
                identityID: request.identityID,
                jumpHostProfileID: request.jumpHostProfileID
            )
            temporaryPassword = request.password.isEmpty ? nil : request.password
        }
        openSSHTab(connection, temporaryPassword: temporaryPassword)
    }

    private func openWorksetEntry(_ entry: WorksetEntry) {
        // Resolve at click time. The regular editor falls back to the first profile
        // if its selection goes away, which would be unsafe for a stale workset.
        guard let profile = entry.resolve(in: model.profiles) else {
            model.errorMessage = UpdateLocalization.text(
                ru: "Профиль недоступен. Измените рабочий набор.",
                en: "Profile unavailable. Edit the workset."
            )
            return
        }
        switch entry.kind {
        case .rdp:
            if model.isSessionRunning(profileID: profile.id) {
                model.activateRDP(profileID: profile.id)
                return
            }
            // Assigning selectedProfileID clears credentials, even when the ID is unchanged.
            if model.selectedProfileID != profile.id { model.selectProfile(profile.id) }
            personalHostDetailVisible = true
            openPersonalHosts()
            guard model.selectedProfileID == profile.id, !model.isSessionRunning(profileID: profile.id) else { return }
            model.connect()
        case .ssh:
            openSSHTab(.savedProfile(profile.id), temporaryPassword: nil)
        case .sftp:
            model.sftpWorkspace.requestOpen(connection: .savedProfile(profile.id), path: nil)
            setMainArea(.sftp)
        }
    }

    private func openSSHTab(_ connection: TerminalTabConnection, temporaryPassword: String?) {
        let workspace = model.globalTerminalWorkspace()
        guard let tab = workspace.addTab(
            connection: connection,
            title: connection.displayLabel(profiles: sortedSSHProfiles)
        ) else {
            model.errorMessage = UpdateLocalization.text(
                ru: "Достигнут лимит вкладок Terminal Workspace",
                en: "Terminal Workspace tab limit reached"
            )
            return
        }
        model.connectSSHTerminal(
            connection: connection,
            tabID: tab.id,
            session: tab.session,
            temporaryPassword: temporaryPassword
        )
        setMainArea(.ssh)
    }

    private func openTeamTerminal(
        _ host: SelectiveRemoteTeamHost,
        username: String,
        temporaryPassword: String?
    ) {
        let profile = host.profile
        let connection: TerminalTabConnection
        switch profile.connectionType {
        case .rdp:
            return
        case .ssh:
            connection = .custom(
                host: profile.host,
                username: username,
                port: profile.sshPort,
                authenticationMode: temporaryPassword == nil ? .automatic : .password,
                identityID: nil,
                jumpHostProfileID: nil
            )
        case .telnet:
            connection = .telnet(host: profile.host, port: profile.sshPort)
        case .serial:
            connection = .serial(
                devicePath: profile.serialDevicePath,
                baudRate: profile.serialBaudRate,
                dataBits: profile.serialDataBits,
                parity: profile.serialParity,
                stopBits: profile.serialStopBits,
                flowControl: profile.serialFlowControl
            )
        }

        let workspace = model.globalTerminalWorkspace()
        guard let tab = workspace.addTab(
            connection: connection,
            title: "\(host.teamName) · \(profile.friendlyName)",
            ephemeral: true
        ) else {
            model.errorMessage = UpdateLocalization.text(
                ru: "Достигнут лимит вкладок Terminal Workspace",
                en: "The Terminal Workspace tab limit has been reached"
            )
            return
        }
        model.connectTerminal(
            connection: connection,
            tabID: tab.id,
            session: tab.session,
            temporaryPassword: temporaryPassword
        )
        setMainArea(.ssh)
    }

    private func openTeamSFTP(
        _ host: SelectiveRemoteTeamHost,
        username: String,
        temporaryPassword: String?
    ) {
        guard host.profile.connectionType == .ssh else { return }
        let connection = TerminalTabConnection.custom(
            host: host.profile.host,
            username: username,
            port: host.profile.sshPort,
            authenticationMode: temporaryPassword == nil ? .automatic : .password,
            identityID: nil,
            jumpHostProfileID: nil
        )
        model.sftpWorkspace.requestOpen(
            connection: connection,
            temporaryPassword: temporaryPassword
        )
        setMainArea(.sftp)
    }

    private func openForwardingTerminal(_ connection: TerminalTabConnection) {
        let workspace = model.globalTerminalWorkspace()
        if let existing = workspace.tabs.first(where: { $0.connection == connection }) {
            workspace.selectedTabID = existing.id
        } else {
            _ = workspace.addTab(
                connection: connection,
                title: connection.displayLabel(profiles: sortedSSHProfiles)
            )
        }
        setMainArea(.ssh)
    }

    private func openForwardingProfile(_ profileID: UUID) {
        model.selectProfile(profileID)
        selectedTab = .forwarding
        openPersonalHosts()
    }

    private func openNewLocalTerminalTab() {
        let workspace = model.localTerminalWorkspace()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tab = workspace.tabForNewLocalTerminalCommand(workingDirectory: home)
        if let tab {
            model.connectLocalTerminal(
                connection: tab.connection,
                tabID: tab.id,
                session: tab.session
            )
        }
        setMainArea(.terminal)
    }

    private func openConnectionCenterSource(_ source: ConnectionCenterSource) {
        switch source {
        case let .rdp(profileID):
            model.activateRDP(profileID: profileID)
        case let .terminal(scope, tabID):
            _ = model.selectConnectionCenterTerminal(scope: scope, tabID: tabID)
            switch scope {
            case let .profile(profileID):
                model.selectProfile(profileID)
                selectedTab = .terminal
                openPersonalHosts()
            case .global:
                setMainArea(.ssh)
            }
        case let .sftp(.pane(paneID)):
            model.sftpWorkspace.revealPane(id: paneID)
            setMainArea(.sftp)
        case let .profileTunnel(profileID, _):
            model.selectProfile(profileID)
            selectedTab = .forwarding
            openPersonalHosts()
        case .independentTunnel:
            setMainArea(.forwarding)
        }
    }

    private func setMainArea(_ area: MainArea) {
        if area != .ssh {
            setTerminalFocusMode(false)
        }
        if area == .hosts, mainArea != .hosts {
            refreshHostPresentations()
        }
        mainArea = area
    }

    private func refreshHostPresentations() {
        hostScopePresentationID = UUID()
        personalHostSidebarPresentationID = UUID()
        personalHostNavigatorPresentationID = UUID()
        personalHostDropTargetID = nil
    }

    private func openPersonalHosts() {
        hostScope = .personal
        setMainArea(.hosts)
    }

    private func restoreOrInitializePersonalFolderExpansion() {
        let defaults = NativeCloudWorkspace.current.defaults
        let key = "SelectiveRemote.personal-host.expanded-folders.v1"
        guard defaults.object(forKey: key) == nil else {
            sanitizePersonalFolderExpansion()
            return
        }
        expandedPersonalFolderIDs = Set(personalFolderIDs(model.profileOutlineItems))
    }

    private func sanitizePersonalFolderExpansion() {
        let valid = Set(personalFolderIDs(model.profileOutlineItems))
        expandedPersonalFolderIDs.formIntersection(valid)
    }

    private func personalFolderIDs(
        _ items: [SelectiveRemoteProfileOutlineItem]
    ) -> [String] {
        items.flatMap { item -> [String] in
            guard let children = item.children else { return [] }
            return [item.id] + personalFolderIDs(children)
        }
    }

    private func setTerminalFocusMode(_ enabled: Bool) {
        terminalFocusMode = enabled
        columnVisibility = enabled ? .detailOnly : .all
        if enabled, mainArea == .hosts, hostScope == .personal {
            personalHostNavigatorVisible = false
        }
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox(UpdateLocalization.text(ru: "Тип подключения", en: "Connection Type")) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(UpdateLocalization.text(ru: "Протокол", en: "Protocol"), selection: profileBinding.connectionType) {
                        ForEach(ConnectionType.allCases) { type in
                            Label(type.title, systemImage: type.systemImage).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(
                        model.isSelectedSessionRunning || model.selectedProfileHasActiveTunnels
                    )
                    Text(connectionTypeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox(endpointGroupTitle) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                    GridRow {
                        Text(UpdateLocalization.text(ru: "Название", en: "Name"))
                        TextField(profileNamePlaceholder, text: profileBinding.friendlyName)
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text(UpdateLocalization.text(ru: "Папка", en: "Folder"))
                        TextField(
                            UpdateLocalization.text(
                                ru: "Например: Работа/Серверы/Linux",
                                en: "For example: Work/Servers/Linux"
                            ),
                            text: profileBinding.group
                        )
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Text(UpdateLocalization.text(
                            ru: "Символ / создаёт вложенный уровень папки.",
                            en: "Use / to create a nested folder level."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    GridRow(alignment: .top) {
                        Text(UpdateLocalization.text(ru: "Теги", en: "Tags"))
                            .padding(.top, 7)
                        ProfileTagsEditor(
                            model: model,
                            profileID: profile.id
                        )
                    }
                    GridRow {
                        Text(UpdateLocalization.text(ru: "Описание", en: "Description"))
                        TextField(
                            UpdateLocalization.text(
                                ru: "Например: назначение или заметка",
                                en: "For example: purpose or note"
                            ),
                            text: profileBinding.profileDescription
                        )
                            .textFieldStyle(.roundedBorder)
                    }
                    endpointSpecificSettings
                }
                .padding(8)
            }

            if profile.connectionType == .rdp {
                GroupBox("RD Gateway — необязательно") {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                        GridRow {
                            Text("Gateway")
                            TextField("gateway.example.local", text: profileBinding.gatewayHost)
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("Пользователь")
                            TextField("DOMAIN\\username", text: profileBinding.gatewayUsername)
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("Пароль")
                            credentialEditor(
                                value: $model.gatewayPassword,
                                kind: .gateway,
                                hasSavedValue: model.selectedProfileHasSavedGatewayPassword,
                                placeholder: UpdateLocalization.text(ru: "Отдельный пароль RD Gateway", en: "Separate RD Gateway password"),
                                savedText: UpdateLocalization.text(
                                    ru: "Пароль RD Gateway сохранён отдельно в Keychain",
                                    en: "RD Gateway password saved separately in Keychain"
                                ),
                                onSave: model.saveGatewayPassword,
                                onDelete: model.deleteSavedGatewayPassword
                            )
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private var connectionTypeDescription: String {
        switch profile.connectionType {
        case .rdp:
            UpdateLocalization.text(
                ru: "Удалённый рабочий стол через встроенный FreeRDP.",
                en: "Remote desktop through the bundled FreeRDP client."
            )
        case .ssh:
            UpdateLocalization.text(
                ru: "Terminal, SFTP и туннели используют системный OpenSSH macOS.",
                en: "Terminal, SFTP, and forwarding use the macOS OpenSSH client."
            )
        case .telnet:
            UpdateLocalization.text(
                ru: "Telnet передаёт весь трафик без шифрования. Используйте только в доверенной сети.",
                en: "Telnet sends all traffic without encryption. Use it only on a trusted network."
            )
        case .serial:
            UpdateLocalization.text(
                ru: "Serial подключается напрямую к локальному устройству /dev/cu.*.",
                en: "Serial connects directly to a local /dev/cu.* device."
            )
        }
    }

    private var endpointGroupTitle: String {
        switch profile.connectionType {
        case .rdp: UpdateLocalization.text(ru: "Компьютер", en: "Computer")
        case .ssh: UpdateLocalization.text(ru: "SSH-сервер", en: "SSH Server")
        case .telnet: UpdateLocalization.text(ru: "Telnet-сервер", en: "Telnet Server")
        case .serial: UpdateLocalization.text(ru: "Serial-устройство", en: "Serial Device")
        }
    }

    private var profileNamePlaceholder: String {
        switch profile.connectionType {
        case .rdp: UpdateLocalization.text(ru: "Рабочий компьютер", en: "Work Computer")
        case .ssh: UpdateLocalization.text(ru: "SSH-сервер", en: "SSH Server")
        case .telnet: UpdateLocalization.text(ru: "Telnet-сервер", en: "Telnet Server")
        case .serial: UpdateLocalization.text(ru: "Serial-консоль", en: "Serial Console")
        }
    }

    private var serialDevicePaths: [String] {
        let discovered = TerminalTransportService.availableSerialDevices()
        guard !profile.serialDevicePath.isEmpty,
              !discovered.contains(profile.serialDevicePath) else {
            return discovered
        }
        return [profile.serialDevicePath] + discovered
    }

    @ViewBuilder
    private var endpointSpecificSettings: some View {
        switch profile.connectionType {
        case .rdp:
            GridRow {
                Text("Hostname")
                TextField("server.example.local", text: profileBinding.host)
                    .textFieldStyle(.roundedBorder)
            }
            GridRow {
                Text(UpdateLocalization.text(ru: "Пользователь", en: "Username"))
                TextField("DOMAIN\\username", text: profileBinding.username)
                    .textFieldStyle(.roundedBorder)
            }
            GridRow {
                Text(UpdateLocalization.text(ru: "Пароль", en: "Password"))
                credentialEditor(
                    value: $model.password,
                    kind: .rdp,
                    hasSavedValue: model.selectedProfileHasSavedPassword,
                    placeholder: UpdateLocalization.text(ru: "Введите пароль RDP", en: "Enter RDP password"),
                    savedText: UpdateLocalization.text(ru: "RDP-пароль сохранён в Keychain", en: "RDP password saved in Keychain"),
                    onSave: model.savePassword,
                    onDelete: model.deleteSavedPassword
                )
            }
        case .ssh:
            sshEndpointSettings
        case .telnet:
            GridRow {
                Text("Hostname")
                TextField("router.example.local", text: profileBinding.host)
                    .textFieldStyle(.roundedBorder)
            }
            GridRow {
                Text(UpdateLocalization.text(ru: "Порт", en: "Port"))
                TextField("23", value: profileBinding.sshPort, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130, alignment: .leading)
            }
            GridRow {
                Text("")
                Label(
                    UpdateLocalization.text(
                        ru: "Логин и пароль вводятся непосредственно в терминале и не сохраняются.",
                        en: "Enter the username and password directly in the terminal; they are not saved."
                    ),
                    systemImage: "exclamationmark.shield"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        case .serial:
            GridRow {
                Text(UpdateLocalization.text(ru: "Устройство", en: "Device"))
                if serialDevicePaths.isEmpty {
                    TextField("/dev/cu.usbserial…", text: profileBinding.serialDevicePath)
                        .textFieldStyle(.roundedBorder)
                } else {
                    Picker("", selection: profileBinding.serialDevicePath) {
                        Text(UpdateLocalization.text(ru: "Выберите устройство", en: "Select a device"))
                            .tag("")
                        ForEach(serialDevicePaths, id: \.self) { path in
                            Text(path).tag(path)
                        }
                    }
                    .labelsHidden()
                }
            }
            GridRow {
                Text(UpdateLocalization.text(ru: "Скорость (бод)", en: "Baud rate"))
                Picker("", selection: profileBinding.serialBaudRate) {
                    ForEach([300, 1_200, 2_400, 4_800, 9_600, 19_200, 38_400, 57_600, 115_200], id: \.self) {
                        Text("\($0)").tag($0)
                    }
                }
                .labelsHidden()
                .frame(width: 160)
            }
            GridRow {
                Text(UpdateLocalization.text(ru: "Формат", en: "Format"))
                HStack(spacing: 10) {
                    Picker(UpdateLocalization.text(ru: "Биты данных", en: "Data bits"), selection: profileBinding.serialDataBits) {
                        ForEach([5, 6, 7, 8], id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker(UpdateLocalization.text(ru: "Чётность", en: "Parity"), selection: profileBinding.serialParity) {
                        ForEach(SerialParity.allCases) { Text($0.localizedTitle()).tag($0) }
                    }
                    Picker(UpdateLocalization.text(ru: "Стоп-биты", en: "Stop bits"), selection: profileBinding.serialStopBits) {
                        ForEach([1, 2], id: \.self) { Text("\($0)").tag($0) }
                    }
                }
            }
            GridRow {
                Text(UpdateLocalization.text(ru: "Управление потоком", en: "Flow control"))
                Picker("", selection: profileBinding.serialFlowControl) {
                    ForEach(SerialFlowControl.allCases) { Text($0.localizedTitle()).tag($0) }
                }
                .labelsHidden()
            }
        }
    }

    @ViewBuilder
    private var sshEndpointSettings: some View {
        GridRow {
            Text("Hostname")
            TextField("server.example.com или Host из ~/.ssh/config", text: profileBinding.host)
                .textFieldStyle(.roundedBorder)
        }
        GridRow {
            Text(UpdateLocalization.text(ru: "Пользователь", en: "Username"))
            TextField("username", text: profileBinding.username)
                .textFieldStyle(.roundedBorder)
        }
        GridRow {
            Text(UpdateLocalization.text(ru: "Порт", en: "Port"))
            TextField("22", value: profileBinding.sshPort, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 130, alignment: .leading)
        }
        GridRow(alignment: .top) {
            Text("Terminal").padding(.top, 7)
            VStack(alignment: .leading, spacing: 9) {
                Picker(
                    UpdateLocalization.text(ru: "Протокол терминала", en: "Terminal protocol"),
                    selection: profileBinding.sshTerminalProtocol
                ) {
                    ForEach(SSHTerminalProtocol.allCases) { terminalProtocol in
                        Label(terminalProtocol.title, systemImage: terminalProtocol.systemImage)
                            .tag(terminalProtocol)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)

                if profileBinding.wrappedValue.sshTerminalProtocol == .mosh {
                    HStack(spacing: 10) {
                        TextField(
                            "UDP-порт: 0 — автоматически",
                            value: profileBinding.moshUDPPort,
                            format: .number.grouping(.never)
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                        TextField("Путь к mosh-server (необязательно)", text: profileBinding.moshServerPath)
                            .textFieldStyle(.roundedBorder)
                    }
                        Text(UpdateLocalization.text(
                            ru: "Mosh использует SSH для входа, затем UDP для устойчивой Terminal-сессии. На Mac и сервере должен быть установлен Mosh; SFTP и туннели остаются на SSH.",
                            en: "Mosh uses SSH to sign in and then UDP for a resilient Terminal session. Mosh must be installed on both the Mac and server; SFTP and forwarding continue to use SSH."
                        ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var availableSSHIdentityKeys: [SSHKeyRecord] {
        if profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey {
            return model.sshKeys.filter(SSHKeyService.isTouchIDCompatible)
        }
        return model.sshKeys
    }

    private func normalizeTouchIDIdentitySelection() {
        guard profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey else { return }
        let selectedID = profileBinding.wrappedValue.sshIdentityID
        let selectedIsCompatible = selectedID.flatMap { id in
            model.sshKeys.first(where: { $0.id == id })
        }.map(SSHKeyService.isTouchIDCompatible) ?? false
        guard !selectedIsCompatible else { return }
        profileBinding.wrappedValue.sshIdentityID = availableSSHIdentityKeys.first?.id
    }

    private var authModeHint: String {
        switch profileBinding.wrappedValue.sshAuthenticationMode {
        case .automatic:
            UpdateLocalization.key("hosts.auth.automatic.help")
        case .password:
            UpdateLocalization.key("hosts.auth.password.help")
        case .key:
            UpdateLocalization.key("hosts.auth.key.help")
        case .touchIDKey:
            UpdateLocalization.key("hosts.auth.touch_id.help")
        case .agent:
            UpdateLocalization.key("hosts.auth.agent.help")
        }
    }

    private var sshAuthenticationSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                        Image(systemName: "key.viewfinder")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SSH-аутентификация")
                            .font(.title3.bold())
                        Text("Один способ входа используется Terminal, SFTP и Forwarding")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Диагностика", systemImage: "stethoscope") {
                        showsSSHDiagnostics = true
                    }
                    Button("Keychain", systemImage: "lock.shield") {
                        setMainArea(.keychain)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Способ входа")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Способ входа", selection: profileBinding.sshAuthenticationMode) {
                        ForEach(SSHAuthenticationMode.allCases) { mode in
                            Label(LocalizedStringKey(mode.title), systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .modernMenuPicker()
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(authModeHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if profileBinding.wrappedValue.sshAuthenticationMode == .automatic
                    || profileBinding.wrappedValue.sshAuthenticationMode == .password {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Пароль", systemImage: "ellipsis.rectangle.fill")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if model.selectedProfileHasSavedSSHPassword {
                                Label("Сохранён в Keychain", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                        }
                        HStack(spacing: 8) {
                            CredentialDisclosureField(
                                draftValue: $model.sshPassword,
                                hasSavedValue: model.selectedProfileHasSavedSSHPassword,
                                placeholder: "Пароль SSH-сервера",
                                savedPlaceholder: "Сохранён — введите новый для замены",
                                identity: "\(profile.id.uuidString):ssh",
                                reveal: { await model.revealSelectedCredential(kind: .ssh) }
                            )
                            Button("Сохранить") { model.saveSSHPassword() }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.sshPassword.isEmpty)
                            Button(role: .destructive) { model.deleteSavedSSHPassword() } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(!model.selectedProfileHasSavedSSHPassword)
                        }
                        if model.selectedProfileHasSavedSSHPassword {
                            Toggle(
                                isOn: Binding(
                                    get: { model.selectedSSHPasswordRequiresUserPresence },
                                    set: { model.setSelectedSSHPasswordUserPresence($0) }
                                )
                            ) {
                                Label("Touch ID перед использованием пароля", systemImage: "touchid")
                            }
                            .toggleStyle(.switch)
                        }
                    }
                    .padding(14)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                if profileBinding.wrappedValue.sshAuthenticationMode == .automatic
                    || profileBinding.wrappedValue.sshAuthenticationMode == .key
                    || profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(
                                profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey ? "Touch ID Key" : "SSH ID",
                                systemImage: profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey ? "touchid" : "key.horizontal.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            Spacer()
                            if profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey {
                                Label("Touch ID обязателен", systemImage: "checkmark.shield.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                        }

                        Picker("Ключ", selection: profileBinding.sshIdentityID) {
                            Text("Выберите ключ…").tag(nil as UUID?)
                            ForEach(availableSSHIdentityKeys) { key in
                                Text("\(key.name) · \(key.algorithm)").tag(Optional(key.id))
                            }
                        }
                        .labelsHidden()
                        .onChange(of: profileBinding.wrappedValue.sshAuthenticationMode) { _, _ in
                            normalizeTouchIDIdentitySelection()
                        }

                        if profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey {
                            if availableSSHIdentityKeys.isEmpty {
                                Label(
                                    "Нет ECDSA Touch ID Key. Создайте новый ключ — обычные Ed25519/RSA здесь намеренно не предлагаются.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            } else {
                                Text("Для Touch ID Key доступны только ECDSA-ключи. Ed25519, RSA и FIDO2/SK остаются отдельными SSH ID.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 8) {
                            Button(
                                profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey
                                    ? "Создать Touch ID Key"
                                    : "Создать SSH ID",
                                systemImage: profileBinding.wrappedValue.sshAuthenticationMode == .touchIDKey ? "touchid" : "plus.circle.fill"
                            ) { showsSSHKeyGenerator = true }
                            .buttonStyle(.borderedProminent)
                            Button("Импортировать", systemImage: "square.and.arrow.down") { model.importSSHKey() }
                            Button("Установить на сервер", systemImage: "arrow.up.to.line") {
                                model.installSelectedSSHPublicKey()
                            }
                            .disabled(model.selectedSSHKey?.publicKeyPath == nil || model.isSelectedSSHTerminalRunning)
                        }

                        if profileBinding.wrappedValue.sshAuthenticationMode == .key {
                            Toggle(
                                isOn: Binding(
                                    get: { model.selectedSSHKeyRequiresUserPresence },
                                    set: { model.setSelectedSSHKeyUserPresence($0) }
                                )
                            ) {
                                Label("Дополнительно подтверждать использование ключа через Touch ID", systemImage: "touchid")
                            }
                            .toggleStyle(.switch)
                            .disabled(model.selectedSSHKey == nil)
                        }

                        if let key = model.selectedSSHKey {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(key.name).font(.caption.weight(.semibold))
                                    Text(key.fingerprint)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                if profileBinding.wrappedValue.sshAuthenticationMode == .agent {
                    Label(
                        UpdateLocalization.key("hosts.auth.agent.detail"),
                        systemImage: "terminal.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            }

        }
    }

    private var sshRouteSettings: some View {
        VStack(alignment: .leading, spacing: 18) {

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Маршрут SSH", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.headline)
                    Spacer()
                    Text(
                        profileBinding.wrappedValue.sshJumpHostProfileID == nil
                            ? UpdateLocalization.text(ru: "Прямое подключение", en: "Direct Connection")
                            : "Jump Host"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Jump Host", selection: profileBinding.sshJumpHostProfileID) {
                    Text("Прямое подключение").tag(UUID?.none)
                    ForEach(sortedSSHProfiles.filter {
                        $0.id != profile.id && $0.sshAuthenticationMode != .password
                    }) { jump in
                        Text(jump.friendlyName.isEmpty ? jump.host : jump.friendlyName)
                            .tag(Optional(jump.id))
                    }
                }
                .modernMenuPicker()

                if let jumpID = profileBinding.wrappedValue.sshJumpHostProfileID,
                   let jump = model.profiles.first(where: { $0.id == jumpID }) {
                    HStack(spacing: 12) {
                        routeNode(title: "Mac", subtitle: "Этот Mac", systemImage: "laptopcomputer")
                        Image(systemName: "arrow.right").foregroundStyle(Color.accentColor)
                        routeNode(
                            title: jump.friendlyName.isEmpty ? "Jump Host" : jump.friendlyName,
                            subtitle: jump.username.isEmpty ? "\(jump.host):\(jump.sshPort)" : "\(jump.username)@\(jump.host):\(jump.sshPort)",
                            systemImage: "server.rack"
                        )
                        Image(systemName: "arrow.right").foregroundStyle(Color.accentColor)
                        routeNode(
                            title: profile.friendlyName.isEmpty ? "Target" : profile.friendlyName,
                            subtitle: profile.username.isEmpty ? "\(profile.host):\(profile.sshPort)" : "\(profile.username)@\(profile.host):\(profile.sshPort)",
                            systemImage: "terminal"
                        )
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(Color.accentColor.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Label(
                        "Подключение через Jump Host использует отдельный SSH-процесс. Настройки HTTP/SOCKS proxy целевого профиля при этом не применяются.",
                        systemImage: "info.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text("Для bastion-сценария выберите другой сохранённый SSH-профиль. Его адрес и пользователь используются как ProxyJump.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Proxy", systemImage: "arrow.triangle.branch")
                        .font(.headline)
                    Spacer()
                    Text(profileBinding.wrappedValue.sshProxyMode.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("Proxy", selection: profileBinding.sshProxyMode) {
                    ForEach(SSHProxyMode.allCases) { mode in Text(LocalizedStringKey(mode.title)).tag(mode) }
                }
                .pickerStyle(.segmented)
                .disabled(profileBinding.wrappedValue.sshJumpHostProfileID != nil)

                if profileBinding.wrappedValue.sshProxyMode != .none
                    && profileBinding.wrappedValue.sshJumpHostProfileID == nil {
                    HStack(spacing: 10) {
                        TextField("proxy.example.com", text: profileBinding.sshProxyHost)
                            .textFieldStyle(.roundedBorder)
                        TextField(
                            "Порт",
                            value: profileBinding.sshProxyPort,
                            format: .number.grouping(.never)
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                    }
                    TextField("Имя пользователя прокси (необязательно)", text: profileBinding.sshProxyUsername)
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 10) {
                        CredentialDisclosureField(
                            draftValue: $model.proxyPassword,
                            hasSavedValue: model.selectedProfileHasSavedProxyPassword,
                            placeholder: "Пароль прокси (необязательно)",
                            savedPlaceholder: "Сохранён в Keychain — введите новый для замены",
                            identity: "\(profile.id.uuidString):proxy",
                            reveal: { await model.revealSelectedCredential(kind: .proxy) }
                        )
                        Button("Сохранить") { model.saveProxyPassword() }
                            .disabled(model.proxyPassword.isEmpty)
                        if model.selectedProfileHasSavedProxyPassword {
                            Button(role: .destructive) { model.deleteSavedProxyPassword() } label: {
                                Image(systemName: "trash")
                            }
                            .help("Удалить пароль прокси из Keychain")
                        }
                    }
                    Label(
                        profileBinding.wrappedValue.sshProxyMode == .http
                            ? UpdateLocalization.key("hosts.proxy.http.help")
                            : UpdateLocalization.key("hosts.proxy.socks.help"),
                        systemImage: "lock.shield"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            }

            GroupBox("Параметры OpenSSH") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                    GridRow {
                        Text("Начальная папка SFTP")
                        TextField(".", text: profileBinding.sshInitialDirectory)
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Проверка host key")
                        Picker("", selection: profileBinding.sshHostKeyPolicy) {
                            ForEach(SSHHostKeyPolicy.allCases) { policy in
                                Text(policy.title).tag(policy)
                            }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Keepalive, секунд")
                        TextField(
                            "30",
                            value: profileBinding.sshKeepAliveSeconds,
                            format: .number
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130, alignment: .leading)
                    }
                    GridRow {
                        Text("Сжатие")
                        Toggle("Включить SSH compression", isOn: profileBinding.sshCompression)
                    }
                }
                .padding(8)
            }

            GroupBox("SSH Agent Forwarding") {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle(
                        "Разрешить Terminal перенаправлять локальный ssh-agent",
                        isOn: profileBinding.sshAgentForwarding
                    )
                    Text(UpdateLocalization.text(
                        ru: "Позволяет подключаться с этого сервера дальше по SSH или к Git, используя ключи из ssh-agent на Mac без копирования приватного ключа на сервер.",
                        en: "Allows onward SSH or Git connections from this server using keys from the Mac ssh-agent without copying a private key to the server."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Label(
                        "Включайте только для доверенных серверов. Опция применяется только к интерактивному Terminal; SFTP и Forwarding её не используют.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
                .padding(8)
            }

        }
    }

    private func credentialEditor(
        value: Binding<String>,
        kind: KeychainCredentialKind,
        hasSavedValue: Bool,
        placeholder: String,
        savedText: String,
        onSave: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                CredentialDisclosureField(
                    draftValue: value,
                    hasSavedValue: hasSavedValue,
                    placeholder: placeholder,
                    savedPlaceholder: UpdateLocalization.text(
                        ru: "Пустое поле использует сохранённый пароль",
                        en: "Leave blank to use the saved password"
                    ),
                    identity: "\(profile.id.uuidString):\(kind.rawValue)",
                    reveal: { await model.revealSelectedCredential(kind: kind) }
                )
                Button(UpdateLocalization.text(ru: "Сохранить", en: "Save"), action: onSave)
                    .disabled(value.wrappedValue.isEmpty)
                Button(UpdateLocalization.text(ru: "Удалить", en: "Delete"), role: .destructive, action: onDelete)
                    .disabled(!hasSavedValue)
            }
            Label(
                hasSavedValue ? savedText : UpdateLocalization.text(ru: "Сохранённый пароль отсутствует", en: "No saved password"),
                systemImage: hasSavedValue ? "checkmark.circle.fill" : "circle"
            )
            .font(.caption)
            .foregroundStyle(hasSavedValue ? Color.green : Color.gray)
        }
    }

    private var displaySettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("Дисплеи macOS") {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Физические мониторы")
                                .font(.headline)
                            Text("Поддерживаются любые дисплеи, которые обнаруживает macOS и SDL-FreeRDP.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Показать номера", systemImage: "number.square") {
                            model.showNumbers()
                        }
                        Button("Обновить", systemImage: "arrow.clockwise") {
                            model.refreshDisplays()
                        }
                    }

                    MonitorMapView(
                        displays: model.displays,
                        selectedIDs: model.effectiveSelectedDisplayIDs,
                        primaryID: model.effectivePrimaryDisplayID,
                        onToggle: model.toggleSelection,
                        onPrimary: model.setPrimary
                    )
                    .frame(height: 245)
                }
                .padding(8)
            }

            GroupBox("Виртуальная схема для Windows") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Picker(
                            "Расстановка",
                            selection: Binding(
                                get: { profile.displayLayoutMode },
                                set: { model.setDisplayLayoutMode($0) }
                            )
                        ) {
                            ForEach(DisplayLayoutMode.allCases) { mode in
                                Text(LocalizedStringKey(mode.title)).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 340)
                        Spacer()
                        if profile.displayLayoutMode == .custom {
                            Button("Горизонтально") { model.arrangeVirtualDisplays(.horizontal) }
                            Button("Вертикально") { model.arrangeVirtualDisplays(.vertical) }
                            Button("Сбросить") { model.resetVirtualLayout() }
                        }
                    }

                    if model.placements.isEmpty {
                        Text("Выберите хотя бы один доступный дисплей")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        VirtualMonitorLayoutEditor(
                            displays: model.displays,
                            placements: model.placements,
                            editable: profile.displayLayoutMode == .custom,
                            onMove: model.moveVirtualDisplay
                        )
                        .frame(height: 285)
                        Text(
                            profile.displayLayoutMode == .custom
                                ? UpdateLocalization.text(
                                    ru: "Перетаскивайте мониторы. Координаты привязываются к сетке 20 px; основной экран всегда нормализуется к x:0, y:0.",
                                    en: "Drag displays to arrange them. Coordinates snap to a 20 px grid; the primary display is always normalized to x:0, y:0."
                                )
                                : UpdateLocalization.text(
                                    ru: "Автоматический режим удаляет промежутки между выбранными физическими дисплеями.",
                                    en: "Automatic mode removes gaps between the selected physical displays."
                                )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    if model.hasOverlappingPlacements {
                        Label(
                            "Мониторы перекрываются — подключение заблокировано",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.red)
                    }

                    ForEach(model.placements, id: \.id) { placement in
                        let display = model.displays.first(where: { $0.id == placement.id })
                        HStack {
                            Text(RDPDisplayLabels.name(for: display))
                            if placement.isPrimary {
                                Label("Основной", systemImage: "star.fill")
                                    .font(.caption)
                                    .foregroundStyle(.yellow)
                            }
                            Spacer()
                            Text(
                                "x: \(Int(placement.virtualFrame.minX)), y: \(Int(placement.virtualFrame.minY)), "
                                    + "\(Int(placement.virtualFrame.width)) × \(Int(placement.virtualFrame.height))"
                            )
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
            }

            GroupBox("Масштаб и окно") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Масштаб Windows", selection: profileBinding.windowsScale) {
                        ForEach(WindowsScale.allCases) { scale in
                            Text(scale.title).tag(scale)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 380)
                    Picker("Режим окна", selection: rdpWindowModeBinding) {
                        ForEach(RDPWindowMode.allCases) { mode in
                            Text(LocalizedStringKey(mode.title)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 700)
                    if profile.rdpWindowMode != .fullScreen {
                        HStack {
                            TextField("Ширина", value: profileBinding.windowWidth, format: .number)
                                .frame(width: 110)
                            Text("×")
                            TextField("Высота", value: profileBinding.windowHeight, format: .number)
                                .frame(width: 110)
                            Text("px")
                                .foregroundStyle(.secondary)
                        }
                        Text(
                            profile.rdpWindowMode == .dynamicWindow
                                ? UpdateLocalization.text(
                                    ru: "При изменении размера окна Windows получает новое разрешение, а не растягивается.",
                                    en: "Resizing the window changes the Windows resolution instead of stretching the image."
                                )
                                : UpdateLocalization.text(
                                    ru: "Разрешение остаётся фиксированным; изображение масштабируется внутри окна.",
                                    en: "The resolution stays fixed; the image scales inside the window."
                                )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
            }

            GroupBox("Качество RDP-сессии") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Профиль сети", selection: profileBinding.rdpQuality) {
                        ForEach(RDPQualityPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 640)

                    Text(profile.rdpQuality.details)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Label(
                        "Новый профиль применяется при следующем подключении.",
                        systemImage: "arrow.trianglehead.clockwise"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("Управление полноэкранной RDP-сессией") {
                VStack(alignment: .leading, spacing: 9) {
                    Label("Правый Shift + Enter — переключить полный экран / окно", systemImage: "rectangle.inset.filled")
                    Label("Правый Shift + D — отключить RDP", systemImage: "xmark.circle")
                    if model.isSelectedSessionRunning {
                        Button("Открыть панель управления", systemImage: "switch.2") {
                            model.showRDPControlPanel()
                        }
                        Button("Отключить эту сессию", role: .destructive) { model.disconnect() }
                    }
                }
                .padding(8)
            }
        }
    }

    private var deviceSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("Проверка перед подключением") {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Проверьте выбранную камеру и разрешения macOS")
                            .font(.headline)
                        Text("Предпросмотр работает локально и не запускает RDP-сессию.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Проверить устройства…", systemImage: "waveform.and.magnifyingglass") {
                        showsCaptureDiagnostics = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isSessionRunning)
                    .help(
                        model.isSessionRunning
                            ? "Сначала завершите активные RDP-сессии, чтобы не делить камеру с FreeRDP"
                            : "Проверить разрешения, микрофон и выбранную камеру"
                    )
                }
                .padding(8)
            }

            GroupBox("Звук") {
                Picker("Воспроизводить звук", selection: profileBinding.audioMode) {
                    ForEach(AudioMode.allCases) { mode in
                        Text(LocalizedStringKey(mode.title)).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .padding(8)
            }

            GroupBox("Буфер обмена") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Направление", selection: profileBinding.clipboardMode) {
                        ForEach(ClipboardMode.allCases) { mode in
                            Text(LocalizedStringKey(mode.title)).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)

                }
                .padding(8)
            }

            GroupBox("Клавиатура") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        "Левый Command работает как Ctrl (⌘C/⌘V)",
                        isOn: profileBinding.mapCommandToControl
                    )
                    Toggle(
                        "Правый Command остаётся клавишей Windows",
                        isOn: profileBinding.mapRightCommandToWindows
                    )
                    .disabled(!profile.mapCommandToControl)
                    Toggle(
                        "Левый Option работает как клавиша Windows",
                        isOn: profileBinding.mapOptionToWindows
                    )
                    Toggle(
                        "Fn переключает язык Windows",
                        isOn: profileBinding.fnSwitchesWindowsLanguage
                    )
                    Text(UpdateLocalization.text(
                        ru: "Одиночное нажатие Fn отправляет Win+Space. Fn в сочетании с другими клавишами не переключает язык.",
                        en: "Pressing Fn alone sends Win+Space. Fn used with other keys does not switch the language."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Divider()
                    HStack {
                        Text("Собственные переназначения").font(.headline)
                        Spacer()
                        Button("Добавить", systemImage: "plus") {
                            model.mutateSelectedProfile {
                                $0.customKeyMappings.append(
                                    RDPKeyMapping(source: .capsLock, target: .escape)
                                )
                            }
                        }
                    }
                    if profile.customKeyMappings.isEmpty {
                        Text("Можно переназначить отдельные служебные клавиши без установки драйверов.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(profileBinding.customKeyMappings) { $mapping in
                            HStack {
                                Toggle("", isOn: $mapping.isEnabled)
                                    .labelsHidden()
                                Picker("Из", selection: $mapping.source) {
                                    ForEach(RDPRemappableKey.allCases) { key in
                                        Text(key.title).tag(key)
                                    }
                                }
                                Text("→")
                                Picker("В", selection: $mapping.target) {
                                    ForEach(RDPRemappableKey.allCases) { key in
                                        Text(key.title).tag(key)
                                    }
                                }
                                Button("Удалить", systemImage: "trash", role: .destructive) {
                                    let id = mapping.id
                                    model.mutateSelectedProfile {
                                        $0.customKeyMappings.removeAll { $0.id == id }
                                    }
                                }
                                .labelStyle(.iconOnly)
                            }
                        }
                    }
                }
                .padding(8)
            }

            GroupBox("Перенаправление устройств") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Микрофон", isOn: profileBinding.redirectMicrophone)
                    Toggle("Принтеры", isOn: profileBinding.redirectPrinters)
                    if profile.redirectMicrophone {
                        Text("При первом использовании macOS покажет в запросе «Selective Remote» или «Selective Remote Session». Если отказать, RDP всё равно подключится — не будет передаваться только микрофон.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
            }

            GroupBox("Камера") {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Toggle("Передавать камеру в Windows", isOn: profileBinding.redirectCamera)
                            .disabled(!FreeRDPService.cameraRedirectionAvailable)
                        Spacer()
                        Button("Обновить", systemImage: "arrow.clockwise") {
                            model.refreshCameras()
                        }
                        .help("Повторно найти встроенные, USB- и Continuity-камеры")
                    }

                    Picker("Источник", selection: cameraSelectionBinding) {
                        Text("Встроенная камера Mac (рекомендуется)")
                            .tag(CameraSelectionToken.builtIn)
                        Text("Автоматически (выбор macOS)")
                            .tag(CameraSelectionToken.automatic)
                        ForEach(model.cameras) { camera in
                            Label(camera.displayName, systemImage: camera.kind.systemImage)
                                .tag(CameraSelectionToken.device(camera.id))
                        }
                        if model.selectedCameraUnavailable,
                           let id = profile.cameraDeviceID {
                            Text(
                                "\(profile.cameraDeviceName ?? UpdateLocalization.text(ru: "Сохранённая камера", en: "Saved camera")) · "
                                    + UpdateLocalization.text(ru: "недоступна", en: "unavailable")
                            )
                                .tag(CameraSelectionToken.device(id))
                        }
                    }
                    .modernMenuPicker()
                    .disabled(!profile.redirectCamera || !FreeRDPService.cameraRedirectionAvailable)

                    Label(
                        model.cameraSelectionDescription,
                        systemImage: model.selectedCameraUnavailable
                            ? "video.slash.fill"
                            : "video.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(model.selectedCameraUnavailable ? Color.orange : Color.secondary)

                    Picker("Качество", selection: profileBinding.cameraQuality) {
                        ForEach(CameraQualityPreset.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!profile.redirectCamera || !FreeRDPService.cameraRedirectionAvailable)

                    Text(profile.cameraQuality.details)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if profile.cameraQuality != .automatic {
                        Text("Битрейт является целью кодировщика FreeRDP; фактический трафик может отличаться в зависимости от изображения и сервера.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if profile.redirectCamera && FreeRDPService.cameraRedirectionAvailable {
                        Text("Выбранное устройство и качество сохраняются в этом профиле. Если конкретная камера недоступна при запуске, RDPECAM безопасно перейдёт на встроенную камеру Mac, а затем — на системную.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("При первом подключении macOS запросит доступ для «Selective Remote Session». После изменения разрешения полностью переподключите RDP-сессию.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Отказ в доступе к камере не блокирует RDP: подключение продолжится без видео.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !FreeRDPService.cameraRedirectionAvailable {
                        Text("В этой копии приложения не найден изолированный RDPECAM addin. Соберите полный пакет через scripts/build_app.sh — обычный запуск через swift run камеру не включает.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(8)
            }

            GroupBox("Поведение подключения") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Автоматически переподключаться при сетевом сбое", isOn: profileBinding.autoReconnect)
                    Toggle("Восстанавливать после сна Mac", isOn: profileBinding.reconnectAfterWake)
                    Text("Автовосстановление после сна возможно только с сохранённым RDP-паролем и подключёнными выбранными мониторами.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Подключаться к административной сессии", isOn: profileBinding.adminSession)
                }
                .padding(8)
            }
        }
    }

    private var folderSettings: some View {
        GroupBox("Папки, доступные в удалённой Windows") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Добавляйте только те папки, которые действительно нужны в удалённой сессии.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Недоступная macOS папка будет пропущена; сама RDP-сессия продолжит запуск.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(profile.redirectedFolders, id: \.self) { path in
                    HStack {
                        Image(systemName: "folder")
                        Text(path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(role: .destructive) { model.removeFolder(path) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button("Добавить папку…", systemImage: "plus") { model.chooseFolder() }
            }
            .padding(8)
        }
    }

    private var securitySettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            if profile.connectionType == .rdp {
                GroupBox("Сертификат сервера") {
                    Picker("Проверка сертификата", selection: profileBinding.certificatePolicy) {
                        ForEach(CertificatePolicy.allCases) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .padding(8)
                }

                if profile.certificatePolicy == .ignore {
                    Label(
                        "Проверка сертификата отключена. Используйте этот режим только для диагностики.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                }
            } else {
                GroupBox("Проверка SSH-сервера") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker(
                            UpdateLocalization.text(ru: "Ключ хоста", en: "Host key"),
                            selection: profileBinding.sshHostKeyPolicy
                        ) {
                            ForEach(SSHHostKeyPolicy.allCases) { policy in
                                Text(policy.title).tag(policy)
                            }
                        }
                        .pickerStyle(.radioGroup)
                        Label(
                            "Новые и известные ключи хранятся системным OpenSSH в ~/.ssh/known_hosts",
                            systemImage: "checkmark.shield"
                        )
                        .font(.caption)
                        Text(UpdateLocalization.text(
                            ru: "Режим «принимать новые» добавляет только ранее неизвестный ключ, но всегда отклоняет изменившийся ключ сервера.",
                            en: "Accept-new mode adds only previously unknown keys and always rejects a changed server key."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }
            }

            GroupBox("Хранение и перенос данных") {
                VStack(alignment: .leading, spacing: 10) {
                    if profile.connectionType == .rdp {
                        Label(
                            "RDP и RD Gateway используют отдельные записи Keychain",
                            systemImage: "key.fill"
                        )
                    } else {
                        Label(
                            "Passphrase SSH-ключей хранится только в системном Keychain",
                            systemImage: "key.fill"
                        )
                        Label(
                            "SSH-пароли профилей хранятся только в системном Keychain",
                            systemImage: "eye.slash"
                        )
                    }
                    Label(
                        "Пароли и passphrase не попадают в профиль или экспорт",
                        systemImage: "lock.doc"
                    )
                    HStack {
                        Button("Импортировать…") { model.importProfiles() }
                        Button("Экспортировать все профили…") { model.exportAllProfiles() }
                        if profile.connectionType == .rdp {
                            Button("Экспортировать .rdp…") { model.exportSelectedRDP() }
                        }
                        Button("Keychain и ключи…", systemImage: "key.viewfinder") {
                            setMainArea(.keychain)
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    private var connectionStatus: HostConnectionStatus {
        if let phase = model.sessions[profile.id]?.phase {
            return .rdp(phase, detail: model.statusMessage)
        }
        let terminal = model.isSelectedSSHTerminalRunning
        let tunnel = model.selectedProfileHasActiveTunnels
        let title: String
        if terminal {
            title = UpdateLocalization.text(
                ru: "\(profile.connectionType.title)-терминал активен",
                en: "\(profile.connectionType.title) Terminal Active"
            )
        } else if profile.connectionType == .ssh {
            title = tunnel
                ? UpdateLocalization.text(ru: "SSH-туннель активен", en: "SSH Tunnel Active")
                : UpdateLocalization.text(ru: "Готово к SSH", en: "Ready for SSH")
        } else {
            title = UpdateLocalization.text(ru: "Готово к подключению", en: "Ready to Connect")
        }
        return HostConnectionStatus(
            symbol: terminal ? "terminal.fill" : tunnel ? "arrow.left.arrow.right" : "info.circle.fill",
            color: terminal ? .green : tunnel ? .orange : .blue,
            title: title,
            detail: model.statusMessage
        )
    }

    private var connectionBar: some View {
        HStack(spacing: 13) {
            connectionStatus
            if model.sessionLogURL != nil {
                Button(UpdateLocalization.text(ru: "Показать журнал в Finder", en: "Show Log in Finder"), systemImage: "doc.text.magnifyingglass") {
                    model.revealSessionLog()
                }
                    .buttonStyle(.link)
            }
            let connectedCount = RDPSessionSummary.connectedCount(in: model.sessions.values)
            if connectedCount > 1 {
                Text(
                    UpdateLocalization.text(
                        ru: "\(connectedCount) активных",
                        en: "\(connectedCount) active"
                    )
                )
                    .font(.caption.bold())
                    .foregroundStyle(Color.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }
            Spacer()
            if model.isSelectedSessionRunning || model.isSelectedSSHTerminalRunning {
                Button("Отключиться", systemImage: "stop.fill", role: .destructive) {
                    model.disconnect()
                }
                .buttonStyle(.bordered)
            } else if model.canReconnectSelectedProfile {
                Button("Восстановить", systemImage: "arrow.clockwise") {
                    model.reconnectSelectedProfile()
                }
                    .buttonStyle(.borderedProminent)
            } else {
                Button {
                    if profile.connectionType != .rdp {
                        selectedTab = .terminal
                    }
                    model.connect()
                } label: {
                    Label(
                        profile.connectionType == .rdp
                            ? UpdateLocalization.text(ru: "Подключиться", en: "Connect")
                            : UpdateLocalization.text(ru: "Открыть \(profile.connectionType.title)", en: "Open \(profile.connectionType.title)"),
                        systemImage: profile.connectionType != .rdp
                            ? "terminal"
                            : "arrow.right.circle.fill"
                    )
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(!model.canConnect)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 1)
        }
    }
}

struct HostConnectionStatus: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String

    static func rdp(
        _ phase: RDPSessionPhase,
        detail: String,
        english: Bool = UpdateLocalization.usesEnglish
    ) -> Self {
        switch phase {
        case .starting:
            Self(symbol: "hourglass", color: .blue, title: phase.localizedTitle(english: english), detail: detail)
        case .connected:
            Self(symbol: "bolt.fill", color: .green, title: english ? "Session Active" : "Сессия активна", detail: detail)
        case .disconnecting:
            Self(symbol: "stop.circle", color: .orange, title: phase.localizedTitle(english: english), detail: detail)
        }
    }

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(color == .blue ? 0.12 : 0.14), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text(detail)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ProfileTagsEditor: View {
    @ObservedObject var model: AppModel
    let profileID: UUID
    @State private var newTag = ""
    @State private var renamingTag: String?
    @State private var renamedTag = ""

    private var profile: ConnectionProfile? {
        model.profiles.first(where: { $0.id == profileID })
    }

    private var availableTags: [String] {
        let assigned = profile?.tags ?? []
        return model.profileTagNames.filter { candidate in
            !assigned.contains {
                $0.compare(
                    candidate,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ) == .orderedSame
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let tags = profile?.tags, !tags.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 5) {
                            Image(systemName: "tag.fill")
                            Text(tag).lineLimit(1)
                            Button {
                                model.removeProfileTag(tag, from: profileID)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .help("Убрать тег из профиля")
                        }
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.11), in: Capsule())
                        .contextMenu {
                            Button("Переименовать везде…", systemImage: "pencil") {
                                renamingTag = tag
                                renamedTag = tag
                            }
                            Button(
                                "Удалить из всех профилей",
                                systemImage: "trash",
                                role: .destructive
                            ) {
                                model.deleteProfileTag(tag)
                            }
                        }
                    }
                }
            } else {
                Text("Теги не назначены")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 7) {
                TextField("Создать свой тег", text: $newTag)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addNewTag)
                Button("Добавить", systemImage: "plus", action: addNewTag)
                    .disabled(
                        AppModel.normalizedProfileTagName(newTag).isEmpty
                    )
                if !availableTags.isEmpty {
                    Menu("Существующие", systemImage: "tag") {
                        ForEach(availableTags, id: \.self) { tag in
                            Button(tag) {
                                model.addProfileTag(tag, to: profileID)
                            }
                        }
                    }
                }
            }
            Text("До 32 символов. Один профиль может иметь несколько пользовательских тегов.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: Binding(
            get: { renamingTag != nil },
            set: { if !$0 { renamingTag = nil } }
        )) {
            if let oldTag = renamingTag {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Переименовать тег")
                        .font(.title2.bold())
                    Text("Название изменится во всех профилях.")
                        .foregroundStyle(.secondary)
                    TextField("Новое название", text: $renamedTag)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { rename(oldTag) }
                    HStack {
                        Spacer()
                        Button("Отмена") { renamingTag = nil }
                        Button("Переименовать") { rename(oldTag) }
                            .buttonStyle(.borderedProminent)
                            .disabled(
                                AppModel.normalizedProfileTagName(renamedTag).isEmpty
                            )
                    }
                }
                .padding(24)
                .frame(width: 390)
            }
        }
    }

    private func addNewTag() {
        guard model.addProfileTag(newTag, to: profileID) else { return }
        newTag = ""
    }

    private func rename(_ oldTag: String) {
        let normalized = AppModel.normalizedProfileTagName(renamedTag)
        guard !normalized.isEmpty else { return }
        model.renameProfileTag(oldTag, to: normalized)
        renamingTag = nil
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        layout(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let result = layout(
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
            subviews: subviews
        )
        for (index, point) in result.points.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                anchor: .topLeading,
                proposal: .unspecified
            )
        }
    }

    private func layout(
        proposal: ProposedViewSize,
        subviews: Subviews
    ) -> (size: CGSize, points: [CGPoint]) {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var points: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (
            CGSize(
                width: proposal.width ?? max(0, x - spacing),
                height: y + lineHeight
            ),
            points
        )
    }
}

private struct SelectiveRemoteCloudOnboardingSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "cloud.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 5) {
                    Text(UpdateLocalization.text(
                        ru: "Подключите Selective Remote Cloud",
                        en: "Connect Selective Remote Cloud"
                    ))
                    .font(.title2.bold())
                    Text(UpdateLocalization.text(
                        ru: "Локальный режим останется доступен. Аккаунт добавляет E2EE-синхронизацию, команды, Team Vaults и общий доступ к хостам.",
                        en: "Local mode remains available. An account adds E2EE sync, Teams, Team Vaults, and shared Hosts."
                    ))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(UpdateLocalization.text(ru: "Готово", en: "Done")) { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(20)

            Divider()
            CloudSettingsView(model: model)
        }
        .frame(minWidth: 720, idealWidth: 820, minHeight: 680, idealHeight: 780)
    }
}

private struct ProfileRow: View {
    let profile: ConnectionProfile
    let isSelected: Bool
    let session: RDPSessionSummary?
    let hasActiveSSH: Bool
    let activeTunnelCount: Int
    let compact: Bool

    @ViewBuilder
    var body: some View {
        if compact {
            rowContent
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    isSelected
                        ? SelectiveRemoteWorkspaceChrome.accent.opacity(0.14)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                SelectiveRemoteWorkspaceChrome.accent.opacity(0.48),
                                lineWidth: 1
                            )
                    }
                }
                .contentShape(Rectangle())
        } else {
            rowContent
                .frame(maxWidth: .infinity, minHeight: profile.tags.isEmpty ? 48 : 64, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .selectiveRemoteWorkspaceSurface(cornerRadius: 11, selected: isSelected)
                .contentShape(Rectangle())
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            ProfileOperatingSystemBadge(
                profile: profile,
                connectionActive: session != nil || hasActiveSSH,
                tunnelActive: activeTunnelCount > 0
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(
                        profile.friendlyName.isEmpty
                            ? UpdateLocalization.text(ru: "Без названия", en: "Untitled")
                            : profile.friendlyName
                    )
                        .lineLimit(1)
                    if profile.isFavorite {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                            .font(.caption)
                    }
                }
                Text(
                    session?.phase.localizedTitle()
                        ?? (hasActiveSSH
                            ? UpdateLocalization.text(ru: "SSH-сессия активна", en: "SSH session active")
                            : activeTunnelCount > 0
                            ? UpdateLocalization.text(ru: "Туннелей: \(activeTunnelCount)", en: "Tunnels: \(activeTunnelCount)")
                            : inactiveProfileSubtitle)
                )
                    .font(.caption)
                .foregroundStyle(
                    session != nil || hasActiveSSH
                        ? Color.green
                        : activeTunnelCount > 0 ? Color.orange : Color.secondary
                )
                    .lineLimit(1)
                if !profile.tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(profile.tags.prefix(2)), id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.11), in: Capsule())
                                .lineLimit(1)
                        }
                        if profile.tags.count > 2 {
                            Text("+\(profile.tags.count - 2)")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var inactiveProfileSubtitle: String {
        if profile.connectionType == .serial {
            return profile.serialDevicePath.isEmpty
                ? UpdateLocalization.text(ru: "Устройство не выбрано", en: "No device selected")
                : profile.serialDevicePath
        }
        guard !profile.host.isEmpty else {
            return UpdateLocalization.key("hosts.hostname.unset")
        }
        guard profile.connectionType == .ssh,
              !profile.detectedOperatingSystem.isEmpty
        else { return profile.host }
        return "\(profile.host) · \(profile.detectedOperatingSystem)"
    }
}

private struct ProfileGridCard: View {
    let profile: ConnectionProfile
    let isSelected: Bool
    let session: RDPSessionSummary?
    let hasActiveSSH: Bool
    let activeTunnelCount: Int

    private var connectionActive: Bool { session != nil || hasActiveSSH }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top) {
                ProfileOperatingSystemBadge(
                    profile: profile,
                    connectionActive: connectionActive,
                    tunnelActive: activeTunnelCount > 0
                )
                Spacer()
                if profile.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
            }
            Text(
                profile.friendlyName.isEmpty
                    ? UpdateLocalization.text(ru: "Без названия", en: "Untitled")
                    : profile.friendlyName
            )
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(
                profile.connectionType == .serial
                    ? (profile.serialDevicePath.isEmpty
                        ? UpdateLocalization.text(ru: "Устройство не выбрано", en: "No device selected")
                        : profile.serialDevicePath)
                    : (profile.host.isEmpty
                        ? UpdateLocalization.key("hosts.hostname.unset")
                        : profile.host)
            )
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if !profile.tags.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "tag.fill")
                    Text(profile.tags.prefix(2).joined(separator: ", "))
                        .lineLimit(1)
                }
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(
                        connectionActive
                            ? Color.green
                            : activeTunnelCount > 0 ? Color.orange : Color.secondary.opacity(0.45)
                    )
                    .frame(width: 6, height: 6)
                Text(
                    connectionActive
                        ? UpdateLocalization.text(ru: "Подключено", en: "Connected")
                        : activeTunnelCount > 0
                            ? UpdateLocalization.text(ru: "Туннель активен", en: "Tunnel Active")
                            : profile.connectionType.title
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .selectiveRemoteWorkspaceSurface(cornerRadius: 13, selected: isSelected)
    }
}

private func routeNode(title: String, subtitle: String, systemImage: String) -> some View {
    VStack(spacing: 6) {
        Image(systemName: systemImage)
            .font(.title3.weight(.semibold))
            .foregroundStyle(Color.accentColor)
        Text(title)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
        Text(subtitle)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
    .frame(maxWidth: .infinity)
}

private struct ModernGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            configuration.label
                .font(.headline)
                .foregroundStyle(.primary)
            configuration.content
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.075))
        }
        .shadow(color: Color.black.opacity(0.035), radius: 12, y: 5)
    }
}
