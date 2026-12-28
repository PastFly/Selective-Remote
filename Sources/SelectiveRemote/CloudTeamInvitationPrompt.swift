import SwiftUI

extension SelectiveRemoteCloudTeamInvitation {
    func displayTeamName(english: Bool = UpdateLocalization.usesEnglish) -> String {
        teamName ?? (english ? "Team" : "Команда")
    }
}

struct SelectiveRemoteCloudTeamInvitationPrompt: ViewModifier {
    @AppStorage("SelectiveRemote.cloud.endpoint.v1", store: NativeCloudWorkspace.current.defaults)
    private var endpoint = SelectiveRemoteCloudEndpoint.production
    @AppStorage("SelectiveRemote.cloud.device-id.v1", store: NativeCloudWorkspace.current.defaults)
    private var deviceID = ""

    @State private var invitation: SelectiveRemoteCloudTeamInvitation?
    @State private var dismissedInvitationIDs: Set<UUID> = []
    @State private var isAccepting = false
    @State private var errorMessage: String?

    private let client = SelectiveRemoteCloudAPIClient()

    func body(content: Content) -> some View {
        content
            .task(id: endpoint) { await pollForInvitations() }
            .onChange(of: endpoint) { _, _ in
                invitation = nil
                dismissedInvitationIDs.removeAll()
            }
            .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionChanged)) { _ in
                invitation = nil
                dismissedInvitationIDs.removeAll()
                Task { await refreshInvitation() }
            }
            .sheet(item: $invitation) { value in
                invitationSheet(value)
            }
    }

    @ViewBuilder
    private func invitationSheet(_ value: SelectiveRemoteCloudTeamInvitation) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Label {
                Text(UpdateLocalization.text(
                    ru: "Приглашение в команду",
                    en: "Team invitation"
                ))
                .font(.title2.bold())
            } icon: {
                Image(systemName: "person.3.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(value.displayTeamName())
                    .font(.headline)
                Text(UpdateLocalization.text(
                    ru: "Вас пригласили с ролью «\(roleTitle(value.role))». После принятия общие хосты и Vaults появятся в приложении автоматически.",
                    en: "You were invited as \(roleTitle(value.role)). Shared hosts and Vaults will appear automatically after you accept."
                ))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }

            HStack {
                Button(UpdateLocalization.text(ru: "Позже", en: "Later")) {
                    dismissedInvitationIDs.insert(value.id)
                    invitation = nil
                    errorMessage = nil
                }
                .disabled(isAccepting)
                Spacer()
                Button(UpdateLocalization.text(ru: "Принять", en: "Accept")) {
                    accept(value)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAccepting)
            }
        }
        .padding(28)
        .frame(width: 470)
        .interactiveDismissDisabled()
    }

    @MainActor
    private func pollForInvitations() async {
        while !Task.isCancelled {
            await refreshInvitation()
            try? await Task.sleep(for: .seconds(60))
        }
    }

    @MainActor
    private func refreshInvitation() async {
        let configuredEndpoint = endpoint
        let revision = MacNotificationCenter.shared.sessionRevision
        guard let url = try? SelectiveRemoteCloudEndpoint.normalized(configuredEndpoint),
              await CloudSessionAvailability.shared.check(endpoint: url, deviceID: deviceID, client: client)
        else {
            if endpoint == configuredEndpoint &&
                MacNotificationCenter.shared.sessionRevision == revision {
                invitation = nil
                MacNotificationCenter.shared.setAccount(nil)
            }
            return
        }
        do {
            let poll = CloudNotificationPoll(client: client, endpoint: url)
            let user = try await poll.currentUser()
            let pending = try await poll.pendingTeamInvitations()
            guard let confirmed = try? await poll.currentUser(),
                  confirmed.id == user.id,
                  await client.hasPollingSession(endpoint: url, epoch: poll.epoch),
                  !Task.isCancelled,
                  endpoint == configuredEndpoint,
                  MacNotificationCenter.shared.sessionRevision == revision else { return }
            MacNotificationCenter.shared.setAccount(user.id)
            MacNotificationCenter.shared.reconcileInvitations(pending.map {
                (id: $0.id, teamID: $0.teamID)
            })
            if let current = invitation, !pending.contains(where: { $0.id == current.id }) {
                invitation = nil
            }
            if invitation == nil {
                invitation = pending.first { !dismissedInvitationIDs.contains($0.id) }
            }
        } catch {
            // A missing or expired Cloud session must not interrupt local-only work.
        }
    }

    private func accept(_ value: SelectiveRemoteCloudTeamInvitation) {
        guard let url = try? SelectiveRemoteCloudEndpoint.normalized(endpoint) else { return }
        isAccepting = true
        errorMessage = nil
        Task { @MainActor in
            do {
                _ = try await client.acceptTeamInvitation(endpoint: url, invitationID: value.id)
                if (try? SelectiveRemoteCloudEndpoint.normalized(endpoint)) == url {
                    invitation = nil
                    await refreshInvitation()
                    NotificationCenter.default.post(
                        name: .selectiveRemoteCloudTeamMembershipChanged,
                        object: nil
                    )
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            isAccepting = false
        }
    }

    private func roleTitle(_ role: SelectiveRemoteCloudTeamRole) -> String {
        role.displayRoleTitle()
    }
}
