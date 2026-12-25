import AppKit
import SwiftUI

enum SelectiveRemoteWindowID {
    static let main = "selective-remote-main"
    static let teams = "selective-remote-teams"
}

struct SelectiveRemoteMainWindowReference: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> WindowReference {
        let view = WindowReference()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: WindowReference, context: Context) {}

    final class WindowReference: NSView {
        weak var model: AppModel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { model?.mainWorkspaceWindow = window }
        }
    }
}

struct SelectiveRemoteTeamHostsRoute: Equatable {
    let teamID: UUID
    let title: String
    var vaultID: UUID?
    var hostID: UUID?

    func contains(_ host: SelectiveRemoteTeamHost) -> Bool {
        includes(teamID: host.teamID, vaultID: host.vaultID)
    }

    func includes(teamID: UUID, vaultID: UUID) -> Bool {
        self.teamID == teamID && (self.vaultID == nil || self.vaultID == vaultID)
    }
}

struct SelectiveRemoteCloudTeamManagementWindow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var sessionScope: SessionScope?
    @AppStorage("SelectiveRemote.cloud.endpoint.v1", store: NativeCloudWorkspace.current.defaults)
    private var address = SelectiveRemoteCloudEndpoint.production

    private struct SessionScope: Hashable {
        let endpoint: URL
        let epoch: UUID

        init(endpoint: URL) {
            self.endpoint = endpoint
            epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        }
    }

    private let client = SelectiveRemoteCloudAPIClient()
    private var endpoint: URL? { try? SelectiveRemoteCloudEndpoint.normalized(address) }

    var body: some View {
        Group {
            if model.cloudSignInPresentation != nil {
                ProgressView(UpdateLocalization.text(ru: "Вход в Cloud…", en: "Signing in to Cloud…"))
            } else if let endpoint {
                SelectiveRemoteCloudTeamManagementView(
                    endpoint: endpoint,
                    client: client,
                    onInventoryChanged: {
                        NotificationCenter.default.post(name: .selectiveRemoteCloudTeamMembershipChanged, object: nil)
                        NotificationCenter.default.post(name: .selectiveRemoteTeamVaultSyncNow, object: nil)
                    },
                    onOpenHosts: openHosts
                )
                .id(sessionScope?.endpoint == endpoint ? sessionScope : SessionScope(endpoint: endpoint))
            } else {
                ContentUnavailableView(
                    UpdateLocalization.text(ru: "Адрес Cloud недоступен", en: "Cloud Address Unavailable"),
                    systemImage: "cloud.slash"
                )
            }
        }
        .onChange(of: address, initial: true) { _, _ in updateSessionScope() }
        .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionChanged)) { _ in
            updateSessionScope()
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionLost)) { _ in
            updateSessionScope()
        }
    }

    private func updateSessionScope() {
        sessionScope = endpoint.map(SessionScope.init)
    }

    private func openHosts(_ route: SelectiveRemoteTeamHostsRoute) {
        model.requestedTeamHostsRoute = route
        if model.mainWorkspaceWindow == nil {
            openWindow(id: SelectiveRemoteWindowID.main)
        } else {
            model.showMainWindow()
        }
    }
}

enum SelectiveRemoteTeamHostDirectory: Equatable {
    case loading
    case available([SelectiveRemoteCloudSharedVault])
    case denied
    case unavailable

    static func failure(_ error: Error) -> Self {
        switch error as? SelectiveRemoteCloudError {
        case .authenticationRequired, .serviceError(403, _):
            .denied
        default:
            .unavailable
        }
    }

    func hosts(in teamID: UUID, from hosts: [SelectiveRemoteTeamHost]) -> [SelectiveRemoteTeamHost] {
        guard case let .available(vaults) = self else { return [] }
        let accessibleVaultIDs = Set(vaults.lazy.filter { $0.teamID == teamID && !$0.rotationRequired }.map(\.id))
        return hosts.filter { $0.teamID == teamID && accessibleVaultIDs.contains($0.vaultID) }
    }
}

extension SelectiveRemoteTeamHost {
    func directoryContext(showsFolder: Bool) -> String {
        showsFolder && !profile.group.isEmpty ? "\(vaultName) · \(profile.group)" : vaultName
    }
}

struct SelectiveRemoteCloudTeamHostDirectoryView: View {
    let team: SelectiveRemoteCloudTeam
    let directory: SelectiveRemoteTeamHostDirectory
    let onOpenHosts: (SelectiveRemoteTeamHostsRoute) -> Void
    let onRetry: () -> Void

    @ObservedObject private var store = SelectiveRemoteTeamHostStore.shared
    @ObservedObject private var sync = SyncPresentationStore.shared
    @State private var search = ""
    @State private var selection: String?

    private var hosts: [SelectiveRemoteTeamHost] { directory.hosts(in: team.id, from: store.hosts) }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matches: [SelectiveRemoteTeamHost] { hosts.filter { $0.matchesSearch(query) } }

    var body: some View {
        VStack(spacing: 0) {
            if case .available = directory {
                HStack(spacing: 10) {
                    TextField(UpdateLocalization.text(ru: "Найти хост", en: "Search Hosts"), text: $search)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            guard !query.isEmpty else { return }
                            let results = matches
                            if results.count == 1, let only = results.first { openHost(only) }
                        }
                        .accessibilityIdentifier("team-management-host-search")
                    Button(UpdateLocalization.text(ru: "Открыть в Хостах", en: "Open in Hosts"),
                           systemImage: "arrow.up.forward.app") {
                        onOpenHosts(.init(teamID: team.id, title: team.name))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("team-management-open-team-hosts")
                }
                .padding(12)
                Divider()
            }
            directoryContent
                .onChange(of: query) { selection = nil }
                .onKeyPress(.return) {
                    guard let selection, let host = matches.first(where: { $0.id.uuidString == selection }) else {
                        return .ignored
                    }
                    openHost(host)
                    return .handled
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var directoryContent: some View {
        switch directory {
        case .loading:
            ProgressView(UpdateLocalization.text(ru: "Загрузка хостов…", en: "Loading Hosts…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .denied:
            ContentUnavailableView(
                UpdateLocalization.text(ru: "Нет доступа к хостам", en: "No Access to Hosts"),
                systemImage: "lock"
            )
        case .unavailable:
            ContentUnavailableView {
                Label(
                    UpdateLocalization.text(ru: "Не удалось загрузить хосты", en: "Unable to Load Hosts"),
                    systemImage: "wifi.exclamationmark"
                )
            } description: {
                Text(UpdateLocalization.text(
                    ru: "Проверьте соединение с Cloud и повторите попытку.",
                    en: "Check your Cloud connection and try again."
                ))
            } actions: {
                Button(UpdateLocalization.text(ru: "Повторить", en: "Retry"), action: onRetry)
            }
        case let .available(vaults):
            hostList(vaults: vaults)
        }
    }

    @ViewBuilder
    private func hostList(vaults: [SelectiveRemoteCloudSharedVault]) -> some View {
        let materialized = Set(store.vaults.lazy.filter { $0.teamID == team.id }.map(\.vaultID))
        if hosts.isEmpty {
            if vaults.contains(where: { $0.rotationRequired }) {
                ContentUnavailableView(
                    UpdateLocalization.text(ru: "Vault требует ротации ключа", en: "Vault Key Rotation Required"),
                    systemImage: "lock.rotation"
                )
            } else if vaults.contains(where: { $0.revision > 0 && !materialized.contains($0.id) }) {
                awaitingVaults
            } else {
                ContentUnavailableView(
                    UpdateLocalization.text(ru: "В команде пока нет хостов", en: "This Team Has No Hosts Yet"),
                    systemImage: "server.rack"
                )
            }
        } else if query.isEmpty {
            List(selection: $selection) {
                OutlineGroup(SelectiveRemoteTeamHostOutlineItem.roots(teamID: team.id, hosts: hosts),
                             children: \.children) { item in
                    switch item.kind {
                    case let .folder(_, name):
                        Label(name, systemImage: "folder")
                    case let .host(host):
                        hostRow(host, showsFolder: false)
                    }
                }
            }
            .listStyle(.inset)
        } else {
            let matches = self.matches
            if matches.isEmpty {
                ContentUnavailableView(
                    UpdateLocalization.text(ru: "Хосты не найдены", en: "No Matching Hosts"),
                    systemImage: "magnifyingglass"
                )
            } else {
                List(matches, selection: $selection) { host in
                    hostRow(host, showsFolder: true)
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder
    private var awaitingVaults: some View {
        switch sync.team.lifecycle {
        case .synced, .security, .pending:
            ContentUnavailableView(
                UpdateLocalization.text(ru: "Хосты пока недоступны на этом Mac", en: "Hosts Are Not Yet Available on This Mac"),
                systemImage: "lock",
                description: Text(UpdateLocalization.text(
                    ru: "Проверьте доступ этого устройства к Team Vault.",
                    en: "Check this device’s access to Team Vault."
                ))
            )
        case .error, .offline, .conflict:
            ContentUnavailableView(
                UpdateLocalization.text(ru: "Team Vault не синхронизирован", en: "Team Vault Has Not Synchronized"),
                systemImage: "exclamationmark.triangle"
            )
        default:
            ProgressView(UpdateLocalization.text(ru: "Ожидание Team Vault…", en: "Waiting for Team Vault…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func openHost(_ host: SelectiveRemoteTeamHost) {
        onOpenHosts(.init(teamID: team.id, title: team.name, hostID: host.id))
    }

    private func hostRow(_ host: SelectiveRemoteTeamHost, showsFolder: Bool) -> some View {
        let context = host.directoryContext(showsFolder: showsFolder)
        return Button {
            openHost(host)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: host.profile.connectionType.systemImage)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.profile.friendlyName).lineLimit(1)
                    Text(context)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(host.profile.connectionType.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.up.forward.app")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tag(host.id.uuidString)
        .help(UpdateLocalization.text(ru: "Открыть в Хостах", en: "Open in Hosts"))
        .accessibilityLabel("\(host.profile.friendlyName), \(context), \(host.profile.connectionType.title)")
        .accessibilityHint(UpdateLocalization.text(ru: "Открыть в Хостах", en: "Open in Hosts"))
    }
}
