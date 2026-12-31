import CryptoKit
import SwiftUI

@MainActor
enum SelectiveRemoteCloudSessionTransition {
    enum Event: Equatable, Sendable {
        case signingIn
        case accountObserved
    }

    static func notify(_ event: Event) {
        NotificationCenter.default.post(name: .selectiveRemoteCloudSessionChanged, object: event)
    }

    nonisolated static func invalidatesTeamManagement(_ notification: Notification) -> Bool {
        (notification.object as? Event) != .accountObserved
    }
}

struct CloudSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var syncPresentation = SyncPresentationStore.shared
    @ObservedObject private var language = AppLanguageStore.shared

    @AppStorage("SelectiveRemote.cloud.endpoint.v1", store: NativeCloudWorkspace.current.defaults)
    private var endpoint = SelectiveRemoteCloudEndpoint.production
    @AppStorage("SelectiveRemote.cloud.device-id.v1", store: NativeCloudWorkspace.current.defaults)
    private var storedDeviceID = ""
    @AppStorage(SelectiveRemotePersonalVaultSyncStatus.enabledKey, store: NativeCloudWorkspace.current.defaults)
    private var personalVaultSyncEnabled = true
    @AppStorage(SelectiveRemotePersonalVaultSyncStatus.lastSuccessKey, store: NativeCloudWorkspace.current.defaults)
    private var personalVaultLastSuccess = 0.0
    @AppStorage(SelectiveRemotePersonalVaultSyncStatus.revisionKey, store: NativeCloudWorkspace.current.defaults)
    private var personalVaultSyncedRevision = 0
    @AppStorage(SelectiveRemotePersonalVaultSyncStatus.errorKey, store: NativeCloudWorkspace.current.defaults)
    private var personalVaultSyncError = ""
    @AppStorage(SelectiveRemotePersonalVaultSyncStatus.isSyncingKey, store: NativeCloudWorkspace.current.defaults)
    private var personalVaultIsSyncing = false

    @State private var phase = Phase.idle
    @State private var metadata: SelectiveRemoteCloudMetadata?
    @State private var accountPhase = AccountPhase.signedOut
    @State private var accountUser: SelectiveRemoteCloudUser?
    @State private var accountSession: SelectiveRemoteCloudSessionBinding?
    @State private var accountPresentationGeneration = UUID()
    @State private var signInPriorSessionLoss: SelectiveRemoteCloudSessionLoss?
    @State private var teams: [SelectiveRemoteCloudTeam] = []
    @State private var vaultsByTeam: [UUID: [SelectiveRemoteCloudSharedVault]] = [:]
    @State private var accountIssue: CloudConnectionIssue?
    @State private var registrationErrorMessage: String?
    @State private var registeredEmail: String?
    @State private var inventoryErrorMessage: String?
    @State private var personalVaultLoadErrorMessage: String?
    @State private var accountEndpoint: String?
    @State private var showsAccountSheet = false
    @State private var accountSheetMode = AccountSheetMode.signIn
    @State private var showsConflictReview = false
    @State private var showsInitialVaultDifferences = false
    @State private var initialVaultReview: SelectiveRemotePersonalVaultConflictReview?
    @State private var initialVaultChoices: [UUID: SelectiveRemoteVaultConflictChoice] = [:]
    @State private var initialVaultReviewError: String?
    @State private var loadingInitialVaultReview = false
    @State private var resolvingInitialVaultReview = false
    @State private var conflictReviewMessage: String?
    @State private var personalVaultRevision: Int?
    @State private var personalVaultMessage: String?
    @State private var personalVaultMessageIsError = false
    @State private var personalVaultUploading = false
    @State private var showsPersonalVaultUpload = false
    @State private var showsPersonalVaultUnlock = false
    @State private var personalVaultUnlockError: String?
    @Environment(\.openWindow) private var openWindow
    @State private var showsDeviceTrust = false
    @State private var personalVaultRecoveryPhrase = ""
    @State private var personalVaultRecoveryConfirmation = ""
    @State private var includePersonalVaultCredentials = false
    @State private var personalVaultSetup = PersonalVaultSetup.checking
    @State private var localProfiles: [NativeCloudWorkspace.Profile] = []
    @State private var nextLocalProfile = NativeCloudWorkspace.current.profile.id
    @State private var localProfileName = ""
    @State private var showsCreateLocalProfile = false
    @State private var localProfileError: String?
    @State private var localOwner = NativeCloudWorkspace.current.profile.owner

    private var personalVaultAutoSyncConfigured: Bool { personalVaultSetup == .connected }
    private var initialVaultDifferences: [PersonalVaultImportDifference] {
        guard personalVaultSetup == .initialDownload, syncPresentation.personal.lifecycle == .conflict,
              let session = accountSession,
              syncPresentation.matchesAccount(endpoint: session.endpoint.absoluteString, deviceID: storedDeviceID)
        else { return [] }
        return syncPresentation.personalImportDifferences
    }
    private var initialVaultReviewMessage: String? {
        let count = initialVaultDifferences.count
        return count == 0 ? nil : SelectiveRemotePersonalVaultImportError.reviewMessage(count: count)
    }
    private var personalVaultEnrollmentPending: Bool {
        guard let epoch = accountSession?.epoch else { return false }
        return model.pendingPersonalVaultEnrollmentEpoch == epoch
    }

    private let client = SelectiveRemoteCloudAPIClient()
    private let identityManager = SelectiveRemoteTeamDeviceIdentityManager()
    private let personalVaultKeyStore = SelectiveRemotePersonalVaultKeychainStore()

    var body: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Selective Remote Cloud")
                            .font(.headline)
                        Text(UpdateLocalization.text(
                            ru: "Необязательная сквозная синхронизация. Локальный режим продолжает работать без аккаунта.",
                            en: "Optional end-to-end encrypted sync. Local mode continues to work without an account."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "cloud.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                }
            }

            if NativeCloudWorkspace.hasWorkspaceRegistry {
                localProfileSection
            }

            Section(UpdateLocalization.text(ru: "Сервер", en: "Server")) {
                TextField(
                    UpdateLocalization.text(ru: "Адрес сервера", en: "Server URL"),
                    text: $endpoint,
                    prompt: Text(verbatim: SelectiveRemoteCloudEndpoint.production)
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit { checkConnection() }
                .disabled(localOwner != nil || phase == .checking)

                if case .failed = phase {
                    statusLabel
                    connectionCheckButton
                } else {
                    HStack {
                        statusLabel
                        Spacer()
                        connectionCheckButton
                    }
                }

                Text(UpdateLocalization.text(
                    ru: "Адрес сохраняется только на этом Mac. В production разрешён только HTTPS.",
                    en: "The address is stored only on this Mac. Production endpoints must use HTTPS."
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Section(UpdateLocalization.text(ru: "Аккаунт Cloud", en: "Cloud Account")) {
                LabeledContent(UpdateLocalization.text(ru: "Сеанс Cloud", en: "Cloud session")) {
                    accountStatus
                }
                LabeledContent("API") {
                    Text(metadata.map { "v\($0.apiVersion)" } ?? "—")
                        .monospacedDigit()
                }
                LabeledContent(UpdateLocalization.text(ru: "Схема Vault", en: "Vault Schema")) {
                    Text(metadata.map { "v\($0.vaultSchemaVersion)" } ?? "—")
                        .monospacedDigit()
                }

                if let accountUser {
                    LabeledContent(UpdateLocalization.text(ru: "Пользователь", en: "User")) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(accountUser.displayName)
                            Text(accountUser.email)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    Button(UpdateLocalization.text(ru: "Доверие устройств…", en: "Device Trust…"),
                           systemImage: "checkmark.shield") {
                        showsDeviceTrust = true
                    }

                    Button(
                        UpdateLocalization.text(ru: "Выйти из Cloud", en: "Sign Out of Cloud"),
                        systemImage: "rectangle.portrait.and.arrow.right",
                        role: .destructive
                    ) {
                        signOut()
                    }
                    .disabled(accountPhase.isBusy)
                } else {
                    Button(
                        UpdateLocalization.text(
                            ru: "Войти в Selective Remote Cloud…",
                            en: "Sign In to Selective Remote Cloud…"
                        ),
                        systemImage: "person.crop.circle.badge.checkmark"
                    ) {
                        accountIssue = nil
                        registrationErrorMessage = nil
                        registeredEmail = nil
                        accountSheetMode = .signIn
                        showsAccountSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(accountPhase.isBusy)

                    if let registrationURL {
                        Link(
                            UpdateLocalization.text(
                                ru: "Регистрация на сайте…",
                                en: "Register on the Website…"
                            ),
                            destination: registrationURL
                        )
                    }

                    if metadata?.registrationEnabled == true {
                        Button(
                            UpdateLocalization.text(ru: "Создать аккаунт…", en: "Create Account…"),
                            systemImage: "person.crop.circle.badge.plus"
                        ) {
                            registrationErrorMessage = nil
                            registeredEmail = nil
                            accountSheetMode = .registration
                            showsAccountSheet = true
                        }
                        .disabled(accountPhase.isBusy)
                    } else if metadata?.registrationEnabled == false {
                        Label(
                            UpdateLocalization.text(
                                ru: "Регистрация новых аккаунтов на этом сервере отключена. Войти можно только с уже созданным и подтверждённым аккаунтом.",
                                en: "New-account registration is disabled on this server. You can only sign in with an existing verified account."
                            ),
                            systemImage: "person.crop.circle.badge.exclamationmark"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if let accountIssue {
                    Label(accountIssue.message(english: language.selection.usesEnglish),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(UpdateLocalization.text(
                    ru: "Токен сессии и закрытый ключ устройства хранятся в Keychain только на этом Mac. Пароль аккаунта не сохраняется и не используется как ключ Vault.",
                    en: "The session token and device private key are stored in Keychain on this Mac only. The account password is not saved and is not used as the Vault key."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if accountUser != nil {
                Section(UpdateLocalization.text(ru: "Личный Vault", en: "Personal Vault")) {
                    LabeledContent(UpdateLocalization.text(ru: "Ревизия в Cloud", en: "Cloud revision")) {
                        Text(personalVaultRevision.map { "r\($0)" } ?? "—")
                            .monospacedDigit()
                    }
                    LabeledContent(UpdateLocalization.text(ru: "Локальные данные", en: "Local data")) {
                        Text(localPersonalVaultSummary)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent(UpdateLocalization.text(ru: "Состояние Vault", en: "Vault status")) {
                        Text(personalVaultSetupTitle)
                            .foregroundStyle(initialVaultReviewMessage != nil ? Color.orange :
                                (personalVaultAutoSyncConfigured ? Color.green : Color.secondary))
                    }

                    if initialVaultReviewMessage != nil {
                        Button(UpdateLocalization.text(ru: "Посмотреть расхождения…", en: "View differences…"),
                               systemImage: "list.bullet") {
                            showsInitialVaultDifferences = true
                        }
                        .buttonStyle(.borderedProminent)
                        Button(UpdateLocalization.text(ru: "Проверить снова", en: "Check again")) {
                            connectPersonalVault()
                        }
                        .disabled(accountPhase.isBusy)
                    } else if !personalVaultEnrollmentPending, personalVaultSetup != .connected, personalVaultSetup != .checking {
                        Button(
                            personalVaultSetupAction,
                            systemImage: "key.fill"
                        ) {
                            personalVaultLoadErrorMessage = nil
                            switch personalVaultSetup {
                            case .needsUnlock:
                                personalVaultUnlockError = nil
                                showsPersonalVaultUnlock = true
                            case .initialDownload:
                                connectPersonalVault()
                            case .empty:
                                showsPersonalVaultUpload = true
                            case .checking, .connected:
                                break
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(accountPhase.isBusy)
                    }

                    if let folder = try? SelectiveRemotePersonalVaultConflictCopies.folder(),
                       FileManager.default.fileExists(atPath: folder.path) {
                        Button(UpdateLocalization.text(ru: "Показать сохранённые копии…", en: "Show saved copies…"),
                               systemImage: "folder") {
                            NSWorkspace.shared.open(folder)
                        }
                    }

                    Toggle(
                        UpdateLocalization.text(
                            ru: "Синхронизировать Personal Vault",
                            en: "Sync Personal Vault"
                        ),
                        isOn: $personalVaultSyncEnabled
                    )

                    LabeledContent(UpdateLocalization.text(
                        ru: "Последняя синхронизация",
                        en: "Last synchronization"
                    )) {
                        Text(personalVaultLastSuccessText)
                            .foregroundStyle(.secondary)
                    }

                    if personalVaultSyncedRevision > 0 {
                        LabeledContent(UpdateLocalization.text(
                            ru: "Применённая ревизия",
                            en: "Applied revision"
                        )) {
                            Text("r\(personalVaultSyncedRevision)")
                                .monospacedDigit()
                        }
                    }

                    Button(
                        UpdateLocalization.text(
                            ru: "Синхронизировать сейчас",
                            en: "Synchronize Now"
                        ),
                        systemImage: "arrow.triangle.2.circlepath"
                    ) {
                        NotificationCenter.default.post(
                            name: .selectiveRemotePersonalVaultSyncNow,
                            object: nil
                        )
                    }
                    .disabled(
                        !personalVaultSyncEnabled
                            || !personalVaultAutoSyncConfigured
                            || personalVaultIsSyncing
                    )

                    if personalVaultIsSyncing {
                        Label(
                            UpdateLocalization.text(ru: "Синхронизация…", en: "Synchronizing…"),
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .foregroundStyle(.secondary)
                    } else if !personalVaultSyncError.isEmpty {
                        Label(
                            SelectiveRemotePersonalVaultSyncStatus.message(for: personalVaultSyncError),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                            .foregroundStyle(.orange)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let personalVaultMessage {
                        Label(
                            personalVaultMessage,
                            systemImage: personalVaultMessageIsError
                                ? "exclamationmark.triangle.fill"
                                : "checkmark.circle.fill"
                        )
                        .foregroundStyle(personalVaultMessageIsError ? Color.orange : Color.green)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if let personalVaultLoadErrorMessage, personalVaultLoadErrorMessage != initialVaultReviewMessage {
                        Label(personalVaultLoadErrorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let initialVaultReviewMessage {
                        Label(initialVaultReviewMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text(UpdateLocalization.text(
                        ru: "После входа Hosts, Snippets, Forwarding и сохранённые пароли синхронизируются автоматически. macOS может запросить доступ к Keychain. В Cloud хранятся только зашифрованные данные.",
                        en: "After sign-in, Hosts, Snippets, Forwarding, and saved passwords sync automatically. macOS may ask for Keychain access. Cloud stores only end-to-end encrypted data."
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                SelectiveRemoteCloudTeamInventoryView(
                    teams: teams,
                    vaultsByTeam: vaultsByTeam,
                    isRefreshing: accountPhase == .refreshing,
                    errorMessage: inventoryErrorMessage,
                    onRefresh: refreshInventory,
                    onManage: { openWindow(id: SelectiveRemoteWindowID.teams) }
                )
            }

            Section(UpdateLocalization.text(ru: "Конфиденциальность", en: "Privacy")) {
                Label(
                    UpdateLocalization.text(
                        ru: "Шифрование выполняется на устройстве до отправки.",
                        en: "Encryption happens on the device before upload."
                    ),
                    systemImage: "lock.shield.fill"
                )
                Label(
                    UpdateLocalization.text(
                        ru: "Сервер хранит только ciphertext и историю ревизий.",
                        en: "The server stores only ciphertext and revision history."
                    ),
                    systemImage: "server.rack"
                )
            }

            Section(UpdateLocalization.text(ru: "Ручная проверка", en: "Manual Test")) {
                Button(
                    UpdateLocalization.text(
                        ru: "Открыть тестовый конфликт…",
                        en: "Open Test Conflict…"
                    ),
                    systemImage: "arrow.triangle.branch"
                ) {
                    conflictReviewMessage = nil
                    showsConflictReview = true
                }

                if let conflictReviewMessage {
                    Label(conflictReviewMessage, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                }

                Text(UpdateLocalization.text(
                    ru: "Офлайн-сценарий использует только синтетические записи. Он проверяет полный выбор версий, скрытие секретов и итоговое объединение, но ничего не отправляет в Cloud.",
                    en: "This offline scenario uses synthetic records only. It checks complete choices, secret redaction and the final merge, but sends nothing to Cloud."
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if NativeCloudWorkspace.hasWorkspaceRegistry { reloadLocalProfiles() }
        }
        .alert(UpdateLocalization.text(ru: "Новый локальный профиль", en: "New Local Profile"), isPresented: $showsCreateLocalProfile) {
            TextField(UpdateLocalization.text(ru: "Название профиля", en: "Profile Name"), text: $localProfileName)
            Button(UpdateLocalization.text(ru: "Создать", en: "Create")) { createLocalProfile() }
            Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), role: .cancel) {}
        }
        .task {
            await loadCloudStateIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionChanged)) { _ in
            guard phase == .available, accountPhase == .signedOut else { return }
            Task { await loadCloudStateIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudSessionLost)) { notification in
            guard let loss = notification.object as? SelectiveRemoteCloudSessionLoss,
                  let session = accountSession, loss.matches(session) else { return }
            let priorSessionLost = accountPhase == .signingIn && signInPriorSessionLoss == loss
            if personalVaultEnrollmentPending { model.cancelPersonalVaultEnrollment() }
            resetAccountPresentation(endpoint: session.endpoint, preservingSignIn: priorSessionLost)
            if !priorSessionLost { accountIssue = .cloud(.authenticationRequired) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectiveRemoteCloudTeamMembershipChanged)) { _ in
            refreshInventory()
        }
        .onChange(of: accountUser?.id) { _, _ in
            SelectiveRemoteCloudSessionTransition.notify(.accountObserved)
        }
        .onChange(of: endpoint) { previous, current in
            let url = try? SelectiveRemoteCloudEndpoint.normalized(current)
            if url == nil || url != (try? SelectiveRemoteCloudEndpoint.normalized(previous)) {
                metadata = nil
                if phase != .checking { phase = .idle }
            }
            if personalVaultEnrollmentPending, url != accountSession?.endpoint {
                model.cancelPersonalVaultEnrollment()
            }
        }
        .onChange(of: personalVaultEnrollmentPending) { wasPending, isPending in
            guard wasPending, !isPending, let session = accountSession, !accountPhase.isBusy else { return }
            Task { await loadInventory(endpoint: session.endpoint) }
        }
        .onChange(of: personalVaultSyncedRevision) { _, revision in
            guard revision > 0, let session = accountSession else { return }
            if personalVaultSetup == .connected {
                personalVaultRevision = max(revision, personalVaultRevision ?? 0)
            } else if personalVaultSetup == .initialDownload {
                Task { await loadInventory(endpoint: session.endpoint) }
            }
        }
        .onChange(of: personalVaultSyncEnabled) { _, _ in
            NotificationCenter.default.post(name: .selectiveRemotePersonalVaultSyncNow, object: nil)
        }
        .sheet(isPresented: $showsAccountSheet) {
            accountSheet
        }
        .sheet(isPresented: $showsPersonalVaultUnlock) {
            PersonalVaultUnlockView(
                isUnlocking: accountPhase == .connectingPersonalVault,
                errorMessage: personalVaultUnlockError,
                onCancel: { showsPersonalVaultUnlock = false },
                onUnlock: { secret, method in connectPersonalVault(unlock: (secret, method)) }
            )
        }
        .sheet(isPresented: $showsPersonalVaultUpload) {
            personalVaultUploadSheet
                .interactiveDismissDisabled(personalVaultUploading)
        }
        .sheet(isPresented: $showsInitialVaultDifferences, onDismiss: resetInitialVaultReview) {
            initialVaultDifferencesSheet
                .task { await loadInitialVaultReview() }
                .interactiveDismissDisabled(resolvingInitialVaultReview)
        }
        .sheet(isPresented: $showsConflictReview) {
            conflictReviewSheet
        }
        .sheet(isPresented: $showsDeviceTrust) {
            if let url = try? SelectiveRemoteCloudEndpoint.normalized(endpoint) {
                SelectiveRemoteCloudDeviceTrustView(endpoint: url, client: client)
            }
        }
    }

    private var localProfileSection: some View {
        Section(UpdateLocalization.text(ru: "Локальные профили", en: "Local Profiles")) {
            LabeledContent(
                UpdateLocalization.text(ru: "Открыт сейчас", en: "Currently Open"),
                value: localProfileTitle(NativeCloudWorkspace.current.profile)
            )
            if !localProfiles.isEmpty {
                Picker(UpdateLocalization.text(ru: "При следующем запуске", en: "On Next Launch"), selection: $nextLocalProfile) {
                    ForEach(localProfiles) { profile in
                        Text(localProfileTitle(profile)).tag(profile.id)
                    }
                }
                .onChange(of: nextLocalProfile) { _, id in
                    guard (try? NativeCloudWorkspace.registry.selectedID()) != id else { return }
                    selectLocalProfile(id)
                }
            }
            Button(UpdateLocalization.text(ru: "Добавить профиль…", en: "Add Profile…"), systemImage: "plus") {
                localProfileName = ""
                showsCreateLocalProfile = true
            }
            if nextLocalProfile != NativeCloudWorkspace.current.profile.id {
                Text(UpdateLocalization.text(ru: "Закройте и снова откройте приложение, чтобы перейти в выбранный профиль.", en: "Quit and reopen the app to use the selected profile."))
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
            if let localProfileError {
                Text(localProfileError).foregroundStyle(.red)
            }
        }
    }

    private func localProfileTitle(_ profile: NativeCloudWorkspace.Profile) -> String {
        profile.name ?? UpdateLocalization.text(ru: "Основной профиль", en: "Main Profile")
    }

    private func reloadLocalProfiles() {
        do {
            localProfiles = try NativeCloudWorkspace.registry.profiles()
            nextLocalProfile = try NativeCloudWorkspace.registry.selectedID()
            localOwner = try NativeCloudWorkspace.currentOwner()
            localProfileError = nil
        } catch { localProfileError = error.localizedDescription }
    }

    private func selectLocalProfile(_ id: UUID) {
        do {
            try NativeCloudWorkspace.registry.select(id)
            reloadLocalProfiles()
        } catch {
            nextLocalProfile = (try? NativeCloudWorkspace.registry.selectedID()) ?? NativeCloudWorkspace.current.profile.id
            localProfileError = error.localizedDescription
        }
    }

    private func createLocalProfile() {
        do {
            let profile = try NativeCloudWorkspace.registry.createProfile(name: localProfileName)
            selectLocalProfile(profile.id)
        } catch { localProfileError = error.localizedDescription }
    }

    @ViewBuilder
    private var accountStatus: some View {
        switch accountPhase {
        case .signedOut:
            Text(UpdateLocalization.text(ru: "Не подключён", en: "Not connected"))
                .foregroundStyle(.secondary)
        case .restoring:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(UpdateLocalization.text(ru: "Восстановление сессии…", en: "Restoring session…"))
            }
            .foregroundStyle(.secondary)
        case .signingIn:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(UpdateLocalization.text(ru: "Вход…", en: "Signing in…"))
            }
            .foregroundStyle(.secondary)
        case .registering:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(UpdateLocalization.text(ru: "Создание аккаунта…", en: "Creating account…"))
            }
            .foregroundStyle(.secondary)
        case .signedIn, .connectingPersonalVault:
            Label(UpdateLocalization.text(ru: "Вход выполнен", en: "Signed in"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .refreshing:
            Label(UpdateLocalization.text(ru: "Обновление…", en: "Refreshing…"), systemImage: "arrow.clockwise")
                .foregroundStyle(.secondary)
        case .signingOut:
            Text(UpdateLocalization.text(ru: "Выход…", en: "Signing out…"))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch phase {
        case .idle:
            Label(UpdateLocalization.text(ru: "Не проверено", en: "Not checked"), systemImage: "circle")
                .foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(UpdateLocalization.text(ru: "Проверка…", en: "Checking…"))
            }
            .foregroundStyle(.secondary)
        case .available:
            Label(UpdateLocalization.text(ru: "Сервис доступен", en: "Service available"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let issue):
            Label(issue.message(english: language.selection.usesEnglish),
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("cloud.connection.error")
        }
    }

    private var connectionCheckButton: some View {
        let title = if case .failed = phase {
            UpdateLocalization.text(ru: "Повторить проверку", en: "Check Again")
        } else {
            UpdateLocalization.text(ru: "Проверить соединение", en: "Check Connection")
        }
        return Button(title, systemImage: "network", action: checkConnection)
            .disabled(phase == .checking)
            .accessibilityIdentifier("cloud.connection.check")
    }

    private func checkConnection() {
        Task { @MainActor in
            _ = await refreshCloudMetadata()
        }
    }

    @MainActor
    private func loadCloudStateIfNeeded() async {
        guard accountPhase == .signedOut else { return }
        let generation = accountPresentationGeneration
        let url: URL?
        switch phase {
        case .idle:
            url = await refreshCloudMetadata()
        case .available:
            url = try? SelectiveRemoteCloudEndpoint.normalized(endpoint)
        default:
            return
        }
        guard let url, accountPresentationGeneration == generation, accountPhase == .signedOut else { return }
        await restoreStoredSession(at: url)
    }

    @MainActor
    private func refreshCloudMetadata() async -> URL? {
        guard phase != .checking else { return nil }
        let enteredEndpoint = endpoint
        phase = .checking
        do {
            let url = try SelectiveRemoteCloudEndpoint.normalized(enteredEndpoint)
            let result = try await client.metadata(endpoint: url)
            guard endpoint == enteredEndpoint, !Task.isCancelled else {
                phase = .idle
                return nil
            }
            endpoint = url.absoluteString
            metadata = result
            phase = .available
            return url
        } catch {
            if endpoint != enteredEndpoint || Task.isCancelled || error is CancellationError
                || (error as? URLError)?.code == .cancelled {
                phase = .idle
            } else {
                phase = .failed(CloudConnectionIssue(error))
            }
            return nil
        }
    }

    @ViewBuilder
    private var accountSheet: some View {
        if let url = try? SelectiveRemoteCloudEndpoint.normalized(endpoint) {
            switch accountSheetMode {
            case .signIn:
                SelectiveRemoteCloudSignInView(
                    endpoint: url,
                    registrationEnabled: metadata?.registrationEnabled,
                    isSigningIn: accountPhase == .signingIn,
                    errorMessage: accountIssue?.message(english: language.selection.usesEnglish),
                    onCancel: closeAccountSheet,
                    onCreateAccount: {
                        registrationErrorMessage = nil
                        registeredEmail = nil
                        accountSheetMode = .registration
                    },
                    onSignIn: { email, password in
                        signIn(email: email, password: password, endpoint: url)
                    },
                    requiresLocalDataConsent: needsLegacyDataConsent
                )
            case .registration:
                if let registeredEmail {
                    SelectiveRemoteCloudRegistrationConfirmationView(
                        email: registeredEmail,
                        onDone: closeAccountSheet
                    )
                } else {
                    SelectiveRemoteCloudRegistrationView(
                        endpoint: url,
                        isRegistering: accountPhase == .registering,
                        errorMessage: registrationErrorMessage,
                        onBack: {
                            guard accountPhase != .registering else { return }
                            registrationErrorMessage = nil
                            accountSheetMode = .signIn
                        },
                        onCancel: closeAccountSheet,
                        onCheckUsername: { username in
                            try await client.registrationUsernameAvailable(
                                endpoint: url,
                                username: username
                            )
                        },
                        onRegister: { displayName, username, email, password in
                            register(
                                displayName: displayName,
                                username: username,
                                email: email,
                                password: password,
                                endpoint: url
                            )
                        }
                    )
                }
            }
        } else {
            ContentUnavailableView(
                UpdateLocalization.text(ru: "Некорректный адрес Cloud", en: "Invalid Cloud Address"),
                systemImage: "exclamationmark.triangle"
            )
            .frame(width: 500, height: 300)
        }
    }

    private func closeAccountSheet() {
        guard !accountPhase.isBusy else { return }
        showsAccountSheet = false
        accountIssue = nil
        registrationErrorMessage = nil
        registeredEmail = nil
    }

    @MainActor
    private var needsLegacyDataConsent: Bool {
        guard NativeCloudWorkspace.hasWorkspaceRegistry, NativeCloudWorkspace.current.isLegacy, localOwner == nil else { return false }
        return model.profiles.contains { !$0.host.isEmpty || !$0.serialDevicePath.isEmpty }
            || !model.independentPortForwards.isEmpty || !model.sshKeys.isEmpty
            || !TerminalCommandHistoryStore.shared.templates().isEmpty
    }

    @MainActor
    private func restoreStoredSession(at url: URL) async {
        if accountEndpoint == url.absoluteString, accountUser != nil { return }
        resetAccountPresentation(endpoint: url, invalidateSyncPresentation: false)
        let generation = accountPresentationGeneration
        accountPhase = .restoring
        var hadStoredSession = false
        do {
            try NativeCloudWorkspace.checkCloudEndpoint(url)
            let session = try await client.sessionBinding(endpoint: url)
            hadStoredSession = true
            guard accountPresentationGeneration == generation else { return }
            let identity = try await client.currentAccount(endpoint: url, session: session) { accountID, deviceID in
                try NativeCloudWorkspace.bindCloudIdentity(endpoint: url, accountID: accountID, deviceID: deviceID)
            }
            guard accountPresentationGeneration == generation else { return }
            localOwner = try NativeCloudWorkspace.currentOwner()
            storedDeviceID = identity.deviceID.canonicalCloudString
            CloudSessionAvailability.shared.didRestoreAccount(at: url)
            accountSession = session
            accountUser = identity.user
            accountPhase = .signedIn
            await loadInventory(endpoint: url)
            guard isCurrentPresentation(generation, session: session) else { return }
            NotificationCenter.default.post(
                name: .selectiveRemoteTeamVaultSyncNow,
                object: nil
            )
        } catch {
            guard accountPresentationGeneration == generation else { return }
            resetAccountPresentation(endpoint: url, invalidateSyncPresentation: false)
            if error is CancellationError { return }
            if !hadStoredSession, error as? SelectiveRemoteCloudError == .authenticationRequired { return }
            accountIssue = CloudConnectionIssue(error)
        }
    }

    private func signIn(email: String, password: String, endpoint url: URL) {
        model.cancelPersonalVaultEnrollment()
        signInPriorSessionLoss = accountSession.map { .init(endpoint: $0.endpoint, epoch: $0.epoch) }
        accountPresentationGeneration = UUID()
        let generation = accountPresentationGeneration
        model.cloudSignInPresentation = generation
        SelectiveRemoteCloudSessionTransition.notify(.signingIn)
        accountEndpoint = url.absoluteString
        accountPhase = .signingIn
        accountIssue = nil
        inventoryErrorMessage = nil
        Task { @MainActor in
            defer {
                if model.cloudSignInPresentation == generation { model.cloudSignInPresentation = nil }
            }
            do {
                try NativeCloudWorkspace.checkCloudEndpoint(url)
                localOwner = try NativeCloudWorkspace.currentOwner()
                let deviceID = resolvedDeviceID()
                let identity = try await identityManager.identity(endpoint: url, deviceID: deviceID, requireExisting: localOwner != nil)
                guard accountPresentationGeneration == generation else { return }
                let signedIn = try await client.loginWithSession(
                    endpoint: url,
                    email: email,
                    password: password,
                    device: .thisMac(id: deviceID, publicKey: identity.publicKey),
                    adoptIdentity: { accountID, deviceID in
                        try NativeCloudWorkspace.bindCloudIdentity(endpoint: url, accountID: accountID, deviceID: deviceID)
                    }
                )
                guard accountPresentationGeneration == generation else { return }
                localOwner = try NativeCloudWorkspace.currentOwner()
                accountUser = signedIn.user
                accountSession = signedIn.session
                SyncPresentationStore.shared.invalidateSession()
                accountEndpoint = url.absoluteString
                var enrollmentError: String?
                var deferredEnrollment: SelectiveRemotePersonalVaultAccountEnrollment.DeferredEnrollment?
                let enrollment = SelectiveRemotePersonalVaultAccountEnrollment(
                    client: client,
                    keyStore: personalVaultKeyStore
                )
                do {
                    try await client.checkPersonalVaultSession(signedIn.session, deviceID: deviceID, accountID: signedIn.user.id)
                    let profiles = model.profiles
                    let forwarding = model.independentPortForwards
                    let sshKeyRecords = model.sshKeys
                    let includeSecrets = personalVaultSyncEnabled
                    _ = try await enrollment.enrollOrCreate(
                        endpoint: url,
                        deviceID: deviceID,
                        accountID: signedIn.user.id,
                        session: signedIn.session,
                        password: password,
                        profiles: profiles,
                        snippets: TerminalCommandHistoryStore.shared.templates(),
                        forwarding: forwarding,
                        collectUploadSecrets: {
                            guard includeSecrets else { return ([], []) }
                            let collector = SelectiveRemotePersonalVaultCredentialCollector.shared
                            let credentials = try await collector.collect(profiles: profiles, forwarding: forwarding)
                            let sshKeys = try await collector.collectSSHKeys(sshKeyRecords)
                            return (credentials, sshKeys)
                        },
                        deferIfUnavailable: true
                    )
                } catch let pending as SelectiveRemotePersonalVaultAccountEnrollment.DeferredEnrollment {
                    deferredEnrollment = pending
                } catch {
                    enrollmentError = error.localizedDescription
                }
                try await client.checkSession(signedIn.session)
                guard isCurrentPresentation(generation, session: signedIn.session) else { return }
                accountPhase = .signedIn
                signInPriorSessionLoss = nil
                showsAccountSheet = false
                if let deferredEnrollment {
                    schedulePersonalVaultEnrollment(deferredEnrollment, session: signedIn.session, deviceID: deviceID)
                }
                await loadInventory(endpoint: url)
                guard isCurrentPresentation(generation, session: signedIn.session) else { return }
                NotificationCenter.default.post(
                    name: .selectiveRemoteTeamVaultSyncNow,
                    object: nil
                )
                if enrollmentError == nil, deferredEnrollment == nil {
                    do {
                        try await applyInitialPersonalVaultDownload(endpoint: url, deviceID: deviceID, session: signedIn.session)
                        guard isCurrentPresentation(generation, session: signedIn.session) else { return }
                        NotificationCenter.default.post(name: .selectiveRemotePersonalVaultSyncNow, object: nil)
                        await loadInventory(endpoint: url)
                    } catch {
                        enrollmentError = error.localizedDescription
                    }
                }
                guard isCurrentPresentation(generation, session: signedIn.session) else { return }
                if let enrollmentError {
                    personalVaultLoadErrorMessage = UpdateLocalization.text(
                        ru: "Вход выполнен, но Personal Vault не подключён автоматически: \(enrollmentError)",
                        en: "Sign-in succeeded, but Personal Vault was not enrolled automatically: \(enrollmentError)"
                    )
                }
            } catch {
                guard accountPresentationGeneration == generation else { return }
                let issue = error is CancellationError ? CloudConnectionIssue.signInInterrupted : CloudConnectionIssue(error)
                if let session = accountSession, isCurrentPresentation(generation, session: session) {
                    await recoverCancelledPresentation(generation, session: session, issue: issue)
                    return
                }
                if error is CancellationError {
                    resetAccountPresentation(endpoint: url)
                } else {
                    accountPhase = .signedOut
                }
                accountIssue = issue
            }
        }
    }

    @MainActor
    private func schedulePersonalVaultEnrollment(
        _ pending: SelectiveRemotePersonalVaultAccountEnrollment.DeferredEnrollment,
        session: SelectiveRemoteCloudSessionBinding,
        deviceID: UUID
    ) {
        guard model.personalVaultEnrollmentAllowed else { return }
        model.cancelPersonalVaultEnrollment()
        model.pendingPersonalVaultEnrollmentEpoch = session.epoch
        model.personalVaultEnrollmentTask = Task { @MainActor in
            defer {
                if model.pendingPersonalVaultEnrollmentEpoch == session.epoch {
                    model.personalVaultEnrollmentTask = nil
                    model.pendingPersonalVaultEnrollmentEpoch = nil
                }
            }
            let enrollment = SelectiveRemotePersonalVaultAccountEnrollment(client: client, keyStore: personalVaultKeyStore)
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                    guard model.personalVaultEnrollmentAllowed,
                          (try? SelectiveRemoteCloudEndpoint.normalized(endpoint)) == session.endpoint
                    else { return }
                    try await client.checkPersonalVaultSession(session, deviceID: deviceID)
                    let profiles = model.profiles
                    let forwarding = model.independentPortForwards
                    let sshKeys = model.sshKeys
                    let includeSecrets = personalVaultSyncEnabled
                    _ = try await enrollment.resumeInitialEnrollment(
                        pending, profiles: profiles, snippets: TerminalCommandHistoryStore.shared.templates(),
                        forwarding: forwarding,
                        collectUploadSecrets: {
                            guard includeSecrets else { return ([], []) }
                            let collector = SelectiveRemotePersonalVaultCredentialCollector.shared
                            let credentials = try await collector.collect(profiles: profiles, forwarding: forwarding)
                            return (credentials, try await collector.collectSSHKeys(sshKeys))
                        }
                    )
                } catch SelectiveRemoteCloudError.serviceError(503, "vault_write_temporarily_unavailable") {
                    continue
                } catch is URLError {
                    continue
                } catch {
                    return
                }
                do {
                    try await applyInitialPersonalVaultDownload(
                        endpoint: session.endpoint, deviceID: deviceID, session: session, checkPresentation: false
                    )
                    NotificationCenter.default.post(name: .selectiveRemotePersonalVaultSyncNow, object: nil)
                } catch {
                    // Keep the trusted key and the ordinary pending import/conflict state.
                }
                return
            }
        }
    }

    private func register(displayName: String, username: String, email: String, password: String, endpoint url: URL) {
        guard metadata?.registrationEnabled == true else {
            registrationErrorMessage = UpdateLocalization.text(
                ru: "Регистрация новых аккаунтов отключена на этом сервере.",
                en: "New-account registration is disabled on this server."
            )
            return
        }
        accountPhase = .registering
        registrationErrorMessage = nil
        Task { @MainActor in
            do {
                try NativeCloudWorkspace.checkCloudEndpoint(url)
                let deviceID = resolvedDeviceID()
                let identity = try await identityManager.identity(endpoint: url, deviceID: deviceID)
                try await client.register(
                    endpoint: url,
                    displayName: displayName,
                    username: username,
                    email: email,
                    password: password,
                    device: .thisMac(id: deviceID, publicKey: identity.publicKey)
                )
                registeredEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
                accountPhase = .signedOut
            } catch {
                accountPhase = .signedOut
                registrationErrorMessage = error.localizedDescription
            }
        }
    }

    private func refreshInventory() {
        guard let accountUser,
              let originalSession = accountSession,
              let url = try? SelectiveRemoteCloudEndpoint.normalized(endpoint)
        else { return }
        let generation = accountPresentationGeneration
        Task { @MainActor in
            do {
                let identity = try await client.currentAccount(endpoint: url, session: originalSession) { accountID, deviceID in
                    try NativeCloudWorkspace.bindCloudIdentity(endpoint: url, accountID: accountID, deviceID: deviceID)
                }
                try await client.checkSession(originalSession)
                guard isCurrentPresentation(generation, session: originalSession) else { return }
                localOwner = try NativeCloudWorkspace.currentOwner()
                if identity.user.id != accountUser.id {
                    SyncPresentationStore.shared.invalidateSession()
                }
                self.accountUser = identity.user
                await loadInventory(endpoint: url)
            } catch {
                guard isCurrentPresentation(generation, session: originalSession) else { return }
                if error is CancellationError {
                    await recoverCancelledPresentation(generation, session: originalSession)
                    return
                }
                if (error as? SelectiveRemoteCloudError)?.isAuthenticationLoss == true {
                    resetAccountPresentation(endpoint: url)
                } else {
                    self.accountUser = accountUser
                    accountPhase = .signedIn
                }
                accountIssue = CloudConnectionIssue(error)
            }
        }
    }

    @MainActor
    private func loadInventory(endpoint url: URL) async {
        guard let session = accountSession else { return }
        let generation = accountPresentationGeneration
        let syncGeneration = syncPresentation.generation
        accountPhase = .refreshing
        inventoryErrorMessage = nil
        personalVaultLoadErrorMessage = nil
        do {
            let deviceID = resolvedDeviceID()
            try await client.checkPersonalVaultSession(session, deviceID: deviceID)
            let personalVault = try await client.personalVault(endpoint: url, session: session)
            try await client.checkSession(session)
            guard isCurrentPresentation(generation, session: session) else { return }
            personalVaultRevision = personalVault.revision
            personalVaultSetup = .checking
            if personalVault.revision == 0 {
                personalVaultSetup = .empty
            } else {
                let material = try await Task.detached { [personalVaultKeyStore] in
                    try personalVaultKeyStore.material(endpoint: url, deviceID: deviceID)
                }.value
                try await client.checkSession(session)
                guard isCurrentPresentation(generation, session: session) else { return }
                if let material, material.vaultID == personalVault.id,
                   material.wrappedKey == personalVault.envelope?.wrappedKey {
                    personalVaultSetup = material.allowsUpload ? .connected : .initialDownload
                    if material.allowsUpload {
                        syncPresentation.recordPersonalVaultConnected(
                            endpoint: url.absoluteString, deviceID: deviceID.uuidString, generation: syncGeneration
                        )
                    }
                } else {
                    personalVaultSetup = .needsUnlock
                }
            }
        } catch {
            guard isCurrentPresentation(generation, session: session) else { return }
            if error is CancellationError {
                await recoverCancelledPresentation(generation, session: session)
                return
            }
            if (error as? SelectiveRemoteCloudError)?.isAuthenticationLoss == true {
                resetAccountPresentation(endpoint: url)
                accountIssue = CloudConnectionIssue(error)
                return
            }
            personalVaultRevision = nil
            personalVaultSetup = .checking
            personalVaultLoadErrorMessage = error.localizedDescription
        }

        do {
            let loadedTeams = try await client.teams(endpoint: url)
            try await client.checkSession(session)
            guard isCurrentPresentation(generation, session: session) else { return }
            var loadedVaults: [UUID: [SelectiveRemoteCloudSharedVault]] = [:]
            for team in loadedTeams {
                loadedVaults[team.id] = try await client.sharedVaults(endpoint: url, teamID: team.id)
                try await client.checkSession(session)
                guard isCurrentPresentation(generation, session: session) else { return }
            }
            teams = loadedTeams.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            vaultsByTeam = loadedVaults.mapValues {
                $0.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        } catch {
            guard isCurrentPresentation(generation, session: session) else { return }
            if error is CancellationError {
                await recoverCancelledPresentation(generation, session: session)
                return
            }
            if (error as? SelectiveRemoteCloudError)?.isAuthenticationLoss == true {
                resetAccountPresentation(endpoint: url)
                accountIssue = CloudConnectionIssue(error)
                return
            }
            teams = []
            vaultsByTeam = [:]
            inventoryErrorMessage = error.localizedDescription
        }
        if accountUser != nil {
            accountPhase = .signedIn
        }
    }

    private func signOut() {
        guard let session = accountSession else { return }
        model.cancelPersonalVaultEnrollment()
        let url = session.endpoint
        let generation = accountPresentationGeneration
        accountPhase = .signingOut
        accountIssue = nil
        Task { @MainActor in
            do {
                try await client.logout(endpoint: url, session: session)
                guard isCurrentPresentation(generation, session: session) else { return }
                resetAccountPresentation(endpoint: url)
                NotificationCenter.default.post(
                    name: .selectiveRemoteTeamVaultSyncNow,
                    object: nil
                )
            } catch {
                guard isCurrentPresentation(generation, session: session) else { return }
                if error is CancellationError {
                    await recoverCancelledPresentation(generation, session: session)
                    return
                }
                resetAccountPresentation(endpoint: url)
                NotificationCenter.default.post(
                    name: .selectiveRemoteTeamVaultSyncNow,
                    object: nil
                )
                accountIssue = CloudConnectionIssue(error)
            }
        }
    }

    @MainActor
    private func connectPersonalVault(
        unlock: (String, SelectiveRemotePersonalVaultAccountEnrollment.UnlockMethod)? = nil
    ) {
        guard !accountPhase.isBusy, let session = accountSession,
              (try? SelectiveRemoteCloudEndpoint.normalized(endpoint)) == session.endpoint
        else { return }
        let generation = accountPresentationGeneration
        let deviceID = resolvedDeviceID()
        accountPhase = .connectingPersonalVault
        personalVaultUnlockError = nil
        personalVaultLoadErrorMessage = nil
        Task { @MainActor in
            do {
                if let (secret, method) = unlock {
                    let enrollment = SelectiveRemotePersonalVaultAccountEnrollment(
                        client: client, keyStore: personalVaultKeyStore
                    )
                    try await enrollment.unlockExistingVault(
                        session: session, deviceID: deviceID, secret: secret, method: method
                    )
                    guard isCurrentPresentation(generation, session: session) else { return }
                    personalVaultSetup = .initialDownload
                    showsPersonalVaultUnlock = false
                }
                try await applyInitialPersonalVaultDownload(
                    endpoint: session.endpoint, deviceID: deviceID, session: session
                )
                try await client.checkSession(session)
                guard isCurrentPresentation(generation, session: session) else { return }
                accountPhase = .signedIn
                await loadInventory(endpoint: session.endpoint)
                guard isCurrentPresentation(generation, session: session) else { return }
                NotificationCenter.default.post(name: .selectiveRemotePersonalVaultSyncNow, object: nil)
            } catch {
                guard isCurrentPresentation(generation, session: session) else { return }
                accountPhase = .signedIn
                if error is CancellationError {
                    await recoverCancelledPresentation(generation, session: session)
                    return
                }
                if (error as? SelectiveRemoteCloudError)?.isAuthenticationLoss == true {
                    resetAccountPresentation(endpoint: session.endpoint)
                    accountIssue = CloudConnectionIssue(error)
                    return
                }
                if showsPersonalVaultUnlock { personalVaultUnlockError = error.localizedDescription }
                else { personalVaultLoadErrorMessage = error.localizedDescription }
            }
        }
    }

    @MainActor
    private func applyInitialPersonalVaultDownload(
        endpoint url: URL, deviceID: UUID, session: SelectiveRemoteCloudSessionBinding,
        checkPresentation: Bool = true
    ) async throws {
        guard session.endpoint == url else { throw CancellationError() }
        try await client.checkPersonalVaultSession(session, deviceID: deviceID)
        guard let material = try personalVaultKeyStore.material(endpoint: url, deviceID: deviceID),
              material.requiresInitialDownload == true
        else { return }
        let syncGeneration = syncPresentation.generation
        let remote = try await client.personalVault(endpoint: url, session: session)
        guard remote.id == material.vaultID, remote.revision >= material.revision,
              let envelope = remote.envelope, envelope.wrappedKey == material.wrappedKey
        else { throw SelectiveRemotePersonalVaultError.invalidEnvelope }
        let generation = accountPresentationGeneration
        let document = try SelectiveRemotePersonalVaultCrypto.open(envelope, vaultKey: material.vaultKey)
        let snapshot = try SelectiveRemotePersonalVaultImporter.decode(document)
        let (plan, differences) = await SelectiveRemotePersonalVaultImporter.compare(snapshot, with: model)
        guard checkPresentation
                ? isCurrentPresentation(generation, session: session)
                : (try? SelectiveRemoteCloudEndpoint.normalized(endpoint)) == session.endpoint
        else { throw CancellationError() }
        guard plan.canApply else {
            try session.withCurrentPersonalVault(
                tokenStore: client.tokenStore, keyStore: personalVaultKeyStore, deviceID: deviceID, expected: material
            ) {
                syncPresentation.recordPersonalImportConflict(
                    differences, endpoint: url.absoluteString, deviceID: deviceID.uuidString, generation: syncGeneration
                )
            }
            throw SelectiveRemotePersonalVaultImportError.conflicts(plan.conflictIDs)
        }
        let applied = try SelectiveRemotePersonalVaultKeyMaterial(
            vaultID: remote.id, vaultKey: material.vaultKey, wrappedKey: envelope.wrappedKey,
            revision: remote.revision, documentHash: Data(SHA256.hash(data: document.encoded())),
            includesCredentials: document.records.contains { $0.type == .credential }
        )
        let committed = try session.commitPersonalVault(
            tokenStore: client.tokenStore, keyStore: personalVaultKeyStore, deviceID: deviceID,
            expected: material, material: applied
        ) {
            if !plan.credentials.isEmpty { try KeychainService.savePasswords(plan.credentials) }
            model.sshKeys.append(contentsOf: try SelectiveRemotePersonalVaultSSHKeyStore.install(plan.sshKeys))
            model.profiles.append(contentsOf: plan.profiles)
            model.independentPortForwards.append(contentsOf: plan.forwarding)
            TerminalCommandHistoryStore.shared.importTemplates(plan.snippets)
            return true
        }
        guard committed else { throw CancellationError() }
        syncPresentation.recordPersonalImportApplied(
            endpoint: url.absoluteString, deviceID: deviceID.uuidString, generation: syncGeneration
        )
    }

    @MainActor
    private func resetAccountPresentation(endpoint url: URL, preservingSignIn: Bool = false,
                                          invalidateSyncPresentation: Bool = true) {
        if !preservingSignIn { accountPresentationGeneration = UUID() }
        if invalidateSyncPresentation { SyncPresentationStore.shared.invalidateSession() }
        if !preservingSignIn {
            accountEndpoint = url.absoluteString
            accountPhase = .signedOut
            signInPriorSessionLoss = nil
        }
        accountUser = nil
        accountSession = nil
        teams = []
        vaultsByTeam = [:]
        personalVaultRevision = nil
        personalVaultMessage = nil
        personalVaultMessageIsError = false
        personalVaultSetup = .checking
        showsInitialVaultDifferences = false
        resetInitialVaultReview()
        showsPersonalVaultUnlock = false
        showsPersonalVaultUpload = false
        personalVaultUnlockError = nil
        personalVaultUploading = false
        personalVaultRecoveryPhrase = ""
        personalVaultRecoveryConfirmation = ""
        includePersonalVaultCredentials = false
        accountIssue = nil
        inventoryErrorMessage = nil
        personalVaultLoadErrorMessage = nil
    }

    @MainActor
    private func isCurrentPresentation(_ generation: UUID, session: SelectiveRemoteCloudSessionBinding) -> Bool {
        accountPresentationGeneration == generation && accountSession?.endpoint == session.endpoint
            && accountSession?.epoch == session.epoch
    }

    @MainActor
    private func recoverCancelledPresentation(_ generation: UUID, session: SelectiveRemoteCloudSessionBinding,
                                              issue: CloudConnectionIssue? = nil) async {
        guard isCurrentPresentation(generation, session: session) else { return }
        do {
            try await client.checkSessionAuthorization(session)
            guard isCurrentPresentation(generation, session: session) else { return }
            accountPhase = .signedIn
            accountIssue = issue
        } catch {
            guard isCurrentPresentation(generation, session: session) else { return }
            if error is CancellationError {
                resetAccountPresentation(endpoint: session.endpoint)
                accountIssue = issue
            } else {
                accountPhase = .signedIn
                accountIssue = .sessionCheckFailed
            }
        }
    }

    private var registrationURL: URL? {
        guard let base = try? SelectiveRemoteCloudEndpoint.normalized(endpoint) else { return nil }
        return SelectiveRemoteCloudPortalURL.registration(endpoint: base)
    }

    private var personalVaultSetupTitle: String {
        if initialVaultReviewMessage != nil {
            return SyncLifecycle.conflict.title(english: AppLanguageStore.shared.selection.usesEnglish)
        }
        if personalVaultEnrollmentPending {
            return UpdateLocalization.text(
                ru: "Ожидает разрешения записи в Cloud",
                en: "Waiting for Cloud to allow writes"
            )
        }
        return switch personalVaultSetup {
        case .checking:
            UpdateLocalization.text(ru: "Ожидает проверки", en: "Awaiting check")
        case .empty:
            UpdateLocalization.text(ru: "Нужна первоначальная настройка", en: "Initial setup needed")
        case .needsUnlock:
            UpdateLocalization.text(ru: "Нужно разблокировать Vault", en: "Vault needs unlocking")
        case .initialDownload:
            UpdateLocalization.text(ru: "Нужно завершить подключение", en: "Finish connecting")
        case .connected:
            UpdateLocalization.text(ru: "Подключён на этом Mac", en: "Connected on this Mac")
        }
    }

    private var personalVaultSetupAction: String {
        switch personalVaultSetup {
        case .empty:
            UpdateLocalization.text(ru: "Настроить личный Vault…", en: "Set Up Personal Vault…")
        case .initialDownload:
            UpdateLocalization.text(ru: "Завершить подключение", en: "Finish Connecting")
        default:
            UpdateLocalization.text(ru: "Разблокировать личный Vault…", en: "Unlock Personal Vault…")
        }
    }

    @MainActor
    private func resolvedDeviceID() -> UUID {
        if let localOwner { return localOwner.deviceID }
        if let existing = UUID(uuidString: storedDeviceID), existing.isSelectiveRemoteCloudUUID {
            return existing
        }
        let generated = UUID()
        storedDeviceID = generated.canonicalCloudString
        return generated
    }

    @MainActor
    private var localPersonalVaultSummary: String {
        let hosts = model.profiles.filter {
            !$0.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !$0.serialDevicePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
        let snippets = TerminalCommandHistoryStore.shared.templates().count
        let forwarding = model.independentPortForwards.count
        return UpdateLocalization.text(
            ru: "Hosts: \(hosts) · Snippets: \(snippets) · Forwarding: \(forwarding)",
            en: "Hosts: \(hosts) · Snippets: \(snippets) · Forwarding: \(forwarding)"
        )
    }

    @MainActor
    private var personalVaultLastSuccessText: String {
        guard personalVaultLastSuccess > 0 else {
            return UpdateLocalization.text(ru: "Ещё не выполнялась", en: "Not yet synchronized")
        }
        return UpdateLocalization.dateTimeShort(Date(timeIntervalSince1970: personalVaultLastSuccess))
    }

    @MainActor @ViewBuilder
    private var personalVaultUploadSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(UpdateLocalization.text(ru: "Первая отправка Personal Vault", en: "First Personal Vault Upload"))
                .font(.title2.bold())
            Text(UpdateLocalization.text(
                ru: "Придумайте отдельную recovery-фразу длиной не менее 16 символов. Она шифрует ключ Vault на этом Mac и не отправляется в Cloud. Сохраните её в надёжном месте: восстановить её на сервере нельзя.",
                en: "Create a separate recovery phrase of at least 16 characters. It protects the Vault key on this Mac and is never sent to Cloud. Keep it somewhere safe: the server cannot recover it."
            ))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            SecureField(
                UpdateLocalization.text(ru: "Recovery-фраза", en: "Recovery phrase"),
                text: $personalVaultRecoveryPhrase
            )
            .textFieldStyle(.roundedBorder)
            SecureField(
                UpdateLocalization.text(ru: "Повторите recovery-фразу", en: "Confirm recovery phrase"),
                text: $personalVaultRecoveryConfirmation
            )
            .textFieldStyle(.roundedBorder)

            Toggle(
                UpdateLocalization.text(
                    ru: "Добавить сохранённые пароли (потребуется Touch ID или пароль Mac)",
                    en: "Include saved passwords (Touch ID or Mac password required)"
                ),
                isOn: $includePersonalVaultCredentials
            )

            if personalVaultUploading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(UpdateLocalization.text(ru: "Шифрование и отправка…", en: "Encrypting and uploading…"))
                }
                .foregroundStyle(.secondary)
            }

            if let personalVaultMessage, personalVaultMessageIsError {
                Label(personalVaultMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel")) {
                    closePersonalVaultUploadSheet()
                }
                .disabled(personalVaultUploading)
                Button(UpdateLocalization.text(ru: "Зашифровать и отправить", en: "Encrypt and Upload")) {
                    uploadPersonalVault()
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    personalVaultUploading
                        || personalVaultRecoveryPhrase.utf8.count < 16
                        || personalVaultRecoveryPhrase != personalVaultRecoveryConfirmation
                )
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    @MainActor
    private func closePersonalVaultUploadSheet() {
        guard !personalVaultUploading else { return }
        personalVaultRecoveryPhrase = ""
        personalVaultRecoveryConfirmation = ""
        includePersonalVaultCredentials = false
        showsPersonalVaultUpload = false
    }

    @MainActor
    private func uploadPersonalVault() {
        let recoveryPhrase = personalVaultRecoveryPhrase
        guard recoveryPhrase == personalVaultRecoveryConfirmation,
              (16...1_024).contains(recoveryPhrase.precomposedStringWithCanonicalMapping.utf8.count),
              let url = try? SelectiveRemoteCloudEndpoint.normalized(endpoint),
              accountUser != nil,
              let session = accountSession,
              session.endpoint == url
        else {
            personalVaultMessage = SelectiveRemotePersonalVaultError.invalidRecoveryPhrase.localizedDescription
            personalVaultMessageIsError = true
            return
        }

        personalVaultUploading = true
        accountPhase = .connectingPersonalVault
        let generation = accountPresentationGeneration
        personalVaultMessage = nil
        personalVaultMessageIsError = false
        Task { @MainActor in
            do {
                let deviceID = resolvedDeviceID()
                try await client.checkPersonalVaultSession(session, deviceID: deviceID)
                let expectedMaterial = try personalVaultKeyStore.material(endpoint: url, deviceID: deviceID)
                let remote = try await client.personalVault(endpoint: url, session: session)
                guard remote.revision == 0 else {
                    throw SelectiveRemotePersonalVaultError.remoteVaultNotEmpty(remote.revision)
                }
                try await client.requireV1WriteFence(endpoint: url, session: session, personal: true)
                try await client.checkPersonalVaultSession(session, deviceID: deviceID)
                let credentials = try await personalVaultCredentialsIfRequested()
                try await client.checkPersonalVaultSession(session, deviceID: deviceID)
                let exported = try SelectiveRemotePersonalVaultExporter.makeExport(
                    profiles: model.profiles,
                    credentials: credentials,
                    snippets: TerminalCommandHistoryStore.shared.templates(),
                    forwarding: model.independentPortForwards,
                    deviceID: deviceID
                )
                let setup = try await Task.detached(priority: .userInitiated) {
                    try SelectiveRemotePersonalVaultCrypto.createSetup(
                        exported.document,
                        recoveryPhrase: recoveryPhrase,
                        baseRevision: 0
                    )
                }.value
                guard isCurrentPresentation(generation, session: session) else { return }
                let result = try await client.putPersonalVault(endpoint: url, envelope: setup.envelope, session: session)
                guard !result.conflict else {
                    throw SelectiveRemotePersonalVaultError.uploadConflict(result.revision)
                }
                let documentHash = Data(SHA256.hash(data: try exported.document.encoded()))
                let material = try SelectiveRemotePersonalVaultKeyMaterial(
                    vaultID: remote.id,
                    vaultKey: setup.vaultKey,
                    wrappedKey: setup.envelope.wrappedKey,
                    revision: result.revision,
                    documentHash: documentHash,
                    includesCredentials: !credentials.isEmpty
                )
                try await client.savePersonalVaultMaterial(material, session: session, deviceID: deviceID, keyStore: personalVaultKeyStore, replacing: expectedMaterial)
                guard isCurrentPresentation(generation, session: session) else { return }
                personalVaultSetup = .connected
                personalVaultRevision = result.revision
                personalVaultMessage = UpdateLocalization.text(
                    ru: "Защищённая автосинхронизация включена. Первая ревизия r\(result.revision) отправлена; сохранённые credential-записи будут сохраняться при фоновых обновлениях.",
                    en: "Secure automatic sync is enabled. Initial revision r\(result.revision) was uploaded; stored credential records will be preserved during background updates."
                )
                personalVaultMessageIsError = false
                personalVaultUploading = false
                accountPhase = .signedIn
                closePersonalVaultUploadSheet()
                NotificationCenter.default.post(name: .selectiveRemotePersonalVaultSyncNow, object: nil)
            } catch {
                guard isCurrentPresentation(generation, session: session) else { return }
                personalVaultUploading = false
                accountPhase = .signedIn
                personalVaultMessage = error.localizedDescription
                personalVaultMessageIsError = true
            }
        }
    }

    @MainActor
    private func personalVaultCredentialsIfRequested() async throws
        -> [SelectiveRemotePersonalVaultCredentialInput]
    {
        guard includePersonalVaultCredentials else { return [] }
        try await KeychainService.authenticateDeviceOwner(reason: UpdateLocalization.text(
            ru: "Разрешить Selective Remote прочитать сохранённые пароли для шифрования Personal Vault",
            en: "Allow Selective Remote to read saved passwords for Personal Vault encryption"
        ))
        var result: [SelectiveRemotePersonalVaultCredentialInput] = []
        for profile in model.profiles {
            switch profile.connectionType {
            case .rdp:
                try appendPersonalVaultCredential(
                    to: &result,
                    sourceID: profile.id,
                    kind: .rdp,
                    title: "\(profile.friendlyName) · RDP",
                    username: profile.username
                )
                if !profile.gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try appendPersonalVaultCredential(
                        to: &result,
                        sourceID: profile.id,
                        kind: .gateway,
                        title: "\(profile.friendlyName) · Gateway",
                        username: profile.gatewayUsername
                    )
                }
            case .ssh, .telnet:
                try appendPersonalVaultCredential(
                    to: &result,
                    sourceID: profile.id,
                    kind: .ssh,
                    title: "\(profile.friendlyName) · \(profile.connectionType.title)",
                    username: profile.username
                )
                if profile.sshProxyMode != .none {
                    try appendPersonalVaultCredential(
                        to: &result,
                        sourceID: profile.id,
                        kind: .proxy,
                        title: "\(profile.friendlyName) · Proxy",
                        username: profile.sshProxyUsername
                    )
                }
            case .serial:
                break
            }
        }
        for forwarding in model.independentPortForwards {
            try appendPersonalVaultCredential(
                to: &result,
                sourceID: forwarding.id,
                kind: .forwarding,
                title: "\(forwarding.rule.displayName) · Forwarding",
                username: forwarding.connection.username
            )
        }
        return result
    }

    @MainActor
    private func appendPersonalVaultCredential(
        to values: inout [SelectiveRemotePersonalVaultCredentialInput],
        sourceID: UUID,
        kind: KeychainCredentialKind,
        title: String,
        username: String
    ) throws {
        guard let secret = try KeychainService.readPassword(profileID: sourceID, kind: kind),
              !secret.isEmpty
        else { return }
        values.append(.init(
            sourceID: sourceID,
            kind: kind,
            title: title,
            username: username,
            secret: secret
        ))
    }

    @MainActor
    private func resetInitialVaultReview() {
        initialVaultReview = nil
        initialVaultChoices = [:]
        initialVaultReviewError = nil
    }

    @MainActor
    private func loadInitialVaultReview() async {
        guard let session = accountSession, !loadingInitialVaultReview else { return }
        let generation = accountPresentationGeneration
        let deviceID = resolvedDeviceID()
        resetInitialVaultReview()
        loadingInitialVaultReview = true
        defer { loadingInitialVaultReview = false }
        do {
            let review = try await captureInitialVaultReview(session: session, deviceID: deviceID)
            guard !Task.isCancelled, showsInitialVaultDifferences,
                  isCurrentPresentation(generation, session: session) else { return }
            initialVaultReview = review
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentPresentation(generation, session: session) else { return }
            initialVaultReviewError = error.localizedDescription
        }
    }

    @MainActor
    private func captureInitialVaultReview(
        session: SelectiveRemoteCloudSessionBinding, deviceID: UUID
    ) async throws -> SelectiveRemotePersonalVaultConflictReview {
        let url = session.endpoint
        try await client.checkPersonalVaultSession(session, deviceID: deviceID)
        let generation = accountPresentationGeneration
        let syncGeneration = syncPresentation.generation
        guard model.personalVaultEnrollmentAllowed, personalVaultSyncEnabled,
              (try? SelectiveRemoteCloudEndpoint.normalized(endpoint)) == url,
              let material = try personalVaultKeyStore.material(endpoint: url, deviceID: deviceID),
              material.requiresInitialDownload == true else { throw CancellationError() }
        let remote = try await client.personalVault(endpoint: url, session: session)
        guard remote.id == material.vaultID, remote.revision >= material.revision,
              let envelope = remote.envelope, envelope.wrappedKey == material.wrappedKey
        else { throw SelectiveRemotePersonalVaultError.invalidEnvelope }
        let cloud = try SelectiveRemotePersonalVaultCrypto.open(envelope, vaultKey: material.vaultKey)
        let snapshot = try SelectiveRemotePersonalVaultImporter.decode(cloud)
        let (_, differences) = await SelectiveRemotePersonalVaultImporter.compare(snapshot, with: model)
        let local = try await SelectiveRemotePersonalVaultConflictReview.captureLocal(
            ids: Set(differences.map(\.id)), model: model, deviceID: deviceID
        )
        guard isCurrentPresentation(generation, session: session), syncPresentation.generation == syncGeneration,
              model.personalVaultEnrollmentAllowed, personalVaultSyncEnabled,
              (try? SelectiveRemoteCloudEndpoint.normalized(endpoint)) == url, resolvedDeviceID() == deviceID
        else { throw CancellationError() }
        try session.withCurrentPersonalVault(
            tokenStore: client.tokenStore, keyStore: personalVaultKeyStore, deviceID: deviceID, expected: material
        ) {
            syncPresentation.recordPersonalImportConflict(
                differences, endpoint: url.absoluteString, deviceID: deviceID.uuidString, generation: syncGeneration
            )
        }
        guard !differences.isEmpty else { throw SelectiveRemotePersonalVaultConflictResolution.Failure.staleReview }
        return .init(remote: remote, local: local, cloud: cloud, material: material, differences: differences)
    }

    @MainActor
    private func resolveInitialVaultReview() {
        guard let review = initialVaultReview, let session = accountSession,
              Set(initialVaultChoices.keys) == review.ids, !resolvingInitialVaultReview, !accountPhase.isBusy
        else { return }
        let choices = initialVaultChoices
        let deviceID = resolvedDeviceID()
        let generation = accountPresentationGeneration
        let syncGeneration = syncPresentation.generation
        resolvingInitialVaultReview = true
        initialVaultReviewError = nil
        Task { @MainActor in
            defer { resolvingInitialVaultReview = false }
            do {
                let current = try await captureInitialVaultReview(session: session, deviceID: deviceID)
                guard review.matches(current) else {
                    initialVaultReview = current
                    initialVaultChoices = [:]
                    throw SelectiveRemotePersonalVaultConflictResolution.Failure.staleReview
                }
                try await confirmInitialVaultChoices(
                    choices, review: current, session: session, deviceID: deviceID,
                    generation: generation, syncGeneration: syncGeneration
                )
                showsInitialVaultDifferences = false
                await loadInventory(endpoint: session.endpoint)
                NotificationCenter.default.post(name: .selectiveRemotePersonalVaultSyncNow, object: nil)
            } catch is CancellationError {
                if isCurrentPresentation(generation, session: session), showsInitialVaultDifferences {
                    initialVaultReviewError = SelectiveRemotePersonalVaultConflictResolution.Failure.staleReview.localizedDescription
                }
            } catch {
                guard isCurrentPresentation(generation, session: session) else { return }
                initialVaultReviewError = error.localizedDescription
            }
        }
    }

    @MainActor
    private func confirmInitialVaultChoices(
        _ choices: [UUID: SelectiveRemoteVaultConflictChoice],
        review: SelectiveRemotePersonalVaultConflictReview,
        session: SelectiveRemoteCloudSessionBinding, deviceID: UUID, generation: UUID, syncGeneration: UUID
    ) async throws {
        let url = session.endpoint
        let plan = try SelectiveRemotePersonalVaultConflictResolution.plan(
            local: review.local, remote: review.cloud, conflictIDs: review.ids, choices: choices,
            deviceID: deviceID, resolvedAt: SelectiveRemotePersonalVaultExporter.timestamp(Date())
        )
        let snapshot = try SelectiveRemotePersonalVaultImporter.decode(plan.document)
        try session.withCurrentPersonalVault(
            tokenStore: client.tokenStore, keyStore: personalVaultKeyStore, deviceID: deviceID, expected: review.material
        ) {
            _ = try SelectiveRemotePersonalVaultConflictCopies.save(
                plan, material: review.material, revision: review.remote.revision
            )
        }
        let expectedRevision: Int
        let expectedHash: String?
        var uncertainWriteError: Error?
        if plan.document == review.cloud {
            expectedRevision = review.remote.revision
            expectedHash = review.remote.envelope?.contentHash
        } else {
            let sealed = try SelectiveRemotePersonalVaultCrypto.reseal(
                plan.document, vaultKey: review.material.vaultKey, wrappedKey: review.material.wrappedKey,
                baseRevision: review.remote.revision
            )
            expectedRevision = review.remote.revision + 1
            expectedHash = sealed.contentHash
            do {
                let receipt = try await client.putPersonalVault(endpoint: url, envelope: sealed, session: session)
                guard !receipt.conflict, receipt.revision == expectedRevision else {
                    throw SelectiveRemotePersonalVaultConflictResolution.Failure.staleReview
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                uncertainWriteError = error
            }
        }
        let confirmed = try await client.personalVault(endpoint: url, session: session)
        guard confirmed.id == review.remote.id, confirmed.revision == expectedRevision,
              expectedHash != nil, confirmed.envelope?.contentHash == expectedHash,
              confirmed.envelope?.wrappedKey == review.material.wrappedKey else {
            throw uncertainWriteError ?? SelectiveRemotePersonalVaultConflictResolution.Failure.confirmationFailed
        }
        let (additions, _) = await SelectiveRemotePersonalVaultImporter.compare(snapshot, with: model)
        let profiles = model.profiles
        let forwards = model.independentPortForwards
        let sshKeys = model.sshKeys
        let templates = TerminalCommandHistoryStore.shared.templates()
        let unchanged = try await SelectiveRemotePersonalVaultConflictReview.captureLocal(
            ids: review.ids, model: model, deviceID: deviceID
        )
        guard unchanged == review.local, Set(additions.conflictIDs).isSubset(of: review.ids),
              profiles == model.profiles, forwards == model.independentPortForwards, sshKeys == model.sshKeys,
              templates == TerminalCommandHistoryStore.shared.templates() else {
            throw SelectiveRemotePersonalVaultConflictResolution.Failure.staleReview
        }
        guard isCurrentPresentation(generation, session: session), syncPresentation.generation == syncGeneration,
              model.personalVaultEnrollmentAllowed, personalVaultSyncEnabled,
              (try? SelectiveRemoteCloudEndpoint.normalized(endpoint)) == url, resolvedDeviceID() == deviceID
        else { throw CancellationError() }
        let applied = try SelectiveRemotePersonalVaultKeyMaterial(
            vaultID: confirmed.id, vaultKey: review.material.vaultKey, wrappedKey: review.material.wrappedKey,
            revision: confirmed.revision, documentHash: Data(SHA256.hash(data: plan.document.encoded())),
            includesCredentials: plan.document.records.contains { $0.type == .credential }
        )
        let cloudChoices = Set(choices.filter { $0.value == .remote }.keys)
        let committed = try session.commitPersonalVault(
            tokenStore: client.tokenStore, keyStore: personalVaultKeyStore, deviceID: deviceID,
            expected: review.material, material: applied
        ) {
            try applyConfirmedVaultChoices(cloudChoices, snapshot: snapshot, additions: additions)
            return true
        }
        guard committed else { throw CancellationError() }
        SelectiveRemotePersonalVaultSyncStatus.recordSuccess(revision: confirmed.revision)
        syncPresentation.recordPersonalSuccess(revision: confirmed.revision, generation: syncGeneration)
    }

    @MainActor
    private func applyConfirmedVaultChoices(
        _ cloudChoices: Set<UUID>, snapshot: SelectiveRemotePersonalVaultImportSnapshot,
        additions: SelectiveRemotePersonalVaultImportPlan
    ) throws {
        let explicitCloudRecords = Set(snapshot.profiles.map(\.id) + snapshot.forwarding.map(\.id)
            + snapshot.sshKeys.map(\.record.id) + snapshot.snippets.map(\.id))
        let replaceIDs = cloudChoices.intersection(explicitCloudRecords.union(snapshot.tombstoneIDs))
        let restoredKeys = try SelectiveRemotePersonalVaultSSHKeyStore.install(
            additions.sshKeys.filter { !replaceIDs.contains($0.record.id) }
                + snapshot.sshKeys.filter { replaceIDs.contains($0.record.id) },
            usingFreshFiles: true
        )
        let cloudCredentials = snapshot.credentials.filter {
            cloudChoices.contains($0.sourceID) && !snapshot.tombstoneIDs.contains($0.sourceID)
        }
        let sourceIDs = (model.profiles.map(\.id) + model.independentPortForwards.map(\.id))
            .filter(cloudChoices.contains)
        let removals = Set(sourceIDs.flatMap { id in
            KeychainCredentialKind.allCases.filter { kind in
                kind != .sshKeyAuthorization && !cloudCredentials.contains { $0.sourceID == id && $0.kind == kind }
            }.map { SelectiveRemotePersonalVaultExporter.derivedID(sourceID: id, discriminator: "credential:\($0.rawValue)") }
        })
        try KeychainService.applySyncedPasswords(
            additions.credentials.filter { !cloudChoices.contains($0.sourceID) } + cloudCredentials,
            tombstones: removals, sourceIDs: sourceIDs
        )
        model.replaceSyncedProfiles(
            model.profiles.filter { !replaceIDs.contains($0.id) }
                + additions.profiles.filter { !replaceIDs.contains($0.id) }
                + snapshot.profiles.filter { replaceIDs.contains($0.id) }
        )
        model.independentPortForwards = model.independentPortForwards.filter { !replaceIDs.contains($0.id) }
            + additions.forwarding.filter { !replaceIDs.contains($0.id) }
            + snapshot.forwarding.filter { replaceIDs.contains($0.id) }
        model.sshKeys = model.sshKeys.filter { !replaceIDs.contains($0.id) } + restoredKeys
        let history = TerminalCommandHistoryStore.shared
        history.replaceSyncedTemplates(
            history.templates().filter { !replaceIDs.contains($0.id) }
                + additions.snippets.filter { !replaceIDs.contains($0.id) }
                + snapshot.snippets.filter { replaceIDs.contains($0.id) }
        )
    }

    private var initialVaultDifferencesSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(UpdateLocalization.text(ru: "Расхождения в Personal Vault", en: "Personal Vault differences"))
                .font(.title2.weight(.semibold))
            Text(UpdateLocalization.text(
                ru: "Выберите версию каждой записи. Обе исходные копии сохранятся на этом Mac в зашифрованном виде.",
                en: "Choose a version for each record. Both originals will be saved on this Mac in encrypted form."
            ))
            .foregroundStyle(.secondary)
            if let review = initialVaultReview {
                List(review.differences) { difference in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(difference.title).font(.headline)
                        HStack(alignment: .top, spacing: 20) {
                            conflictVersionSummary("Mac", values: SelectiveRemotePersonalVaultConflictReview.summary(
                                difference.id, in: review.local
                            ))
                            conflictVersionSummary("Cloud", values: SelectiveRemotePersonalVaultConflictReview.summary(
                                difference.id, in: review.cloud
                            ))
                        }
                        if !difference.profileFields.isEmpty {
                            let fields = difference.profileFields.map(vaultProfileFieldLabel).joined(separator: ", ")
                            Text(UpdateLocalization.text(
                                ru: "Различаются поля — \(fields)", en: "Fields that differ — \(fields)"
                            ))
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(difference.credentials.keys.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { kind in
                            if let status = difference.credentials[kind] {
                                Text(vaultCredentialDifferenceLabel(kind: kind, status: status))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Picker(
                            UpdateLocalization.text(ru: "Версия для \(difference.title)", en: "Version for \(difference.title)"),
                            selection: Binding(
                                get: { initialVaultChoices[difference.id] },
                                set: { initialVaultChoices[difference.id] = $0 }
                            )
                        ) {
                            Text(UpdateLocalization.text(ru: "Выберите", en: "Choose"))
                                .tag(Optional<SelectiveRemoteVaultConflictChoice>.none)
                            Text(UpdateLocalization.text(ru: "Оставить Mac", en: "Keep Mac version"))
                                .tag(Optional.some(SelectiveRemoteVaultConflictChoice.local))
                            Text(UpdateLocalization.text(ru: "Использовать Cloud", en: "Use Cloud version"))
                                .tag(Optional.some(SelectiveRemoteVaultConflictChoice.remote))
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .disabled(resolvingInitialVaultReview)
                    }
                    .padding(.vertical, 8)
                }
                .listStyle(.plain)
            } else if loadingInitialVaultReview {
                ProgressView(UpdateLocalization.text(ru: "Сравниваем записи…", en: "Comparing records…"))
            }
            if let initialVaultReviewError {
                Label(initialVaultReviewError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if resolvingInitialVaultReview {
                    ProgressView().controlSize(.small)
                }
                Button(UpdateLocalization.text(ru: "Обновить сравнение", en: "Refresh comparison")) {
                    Task { await loadInitialVaultReview() }
                }
                .disabled(loadingInitialVaultReview || resolvingInitialVaultReview)
                Spacer()
                Button(UpdateLocalization.text(ru: "Закрыть", en: "Close")) {
                    showsInitialVaultDifferences = false
                }
                .keyboardShortcut(.cancelAction)
                .disabled(resolvingInitialVaultReview)
                Button(UpdateLocalization.text(ru: "Применить и синхронизировать", en: "Apply and sync")) {
                    resolveInitialVaultReview()
                }
                .buttonStyle(.borderedProminent)
                .disabled((initialVaultReview.map { Set(initialVaultChoices.keys) != $0.ids } ?? true)
                    || loadingInitialVaultReview || resolvingInitialVaultReview || accountPhase.isBusy)
            }
        }
        .padding(22)
        .frame(minWidth: 615, minHeight: 420)
    }

    private func conflictVersionSummary(_ source: String, values: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(source).font(.caption.weight(.semibold))
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(value)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func vaultProfileFieldLabel(_ field: String) -> String {
        switch field {
        case "host": UpdateLocalization.text(ru: "адрес", en: "address")
        case "username": UpdateLocalization.text(ru: "пользователь", en: "username")
        case "sshPort": UpdateLocalization.text(ru: "порт", en: "port")
        case "friendlyName": UpdateLocalization.text(ru: "название", en: "name")
        case "group": UpdateLocalization.text(ru: "папка", en: "folder")
        case "sortIndex": UpdateLocalization.text(ru: "порядок в списке", en: "list order")
        case "folderOrderPath": UpdateLocalization.text(ru: "порядок папок", en: "folder order")
        case "isFavorite": UpdateLocalization.text(ru: "избранное", en: "favorite")
        case "profileDescription": UpdateLocalization.text(ru: "описание", en: "description")
        case "sshAuthenticationMode": UpdateLocalization.text(ru: "метод входа SSH", en: "SSH authentication")
        case "sshIdentityID": UpdateLocalization.text(ru: "SSH-ключ", en: "SSH key")
        case "sshInitialDirectory": UpdateLocalization.text(ru: "начальная папка SSH", en: "SSH starting directory")
        case "sshKeepAliveSeconds": UpdateLocalization.text(ru: "интервал KeepAlive", en: "keepalive interval")
        case "sshJumpHostProfileID": "Jump Host"
        case "portForwards": UpdateLocalization.text(ru: "туннели", en: "tunnels")
        default: field
        }
    }

    private func vaultCredentialDifferenceLabel(
        kind: KeychainCredentialKind,
        status: SelectiveRemotePersonalVaultImportPlan.CredentialDifference
    ) -> String {
        let name: String = switch kind {
        case .rdp: "RDP"
        case .gateway: "RD Gateway"
        case .ssh: "SSH"
        case .forwarding: "Forwarding"
        case .sshKeyAuthorization: UpdateLocalization.text(ru: "SSH-ключ", en: "SSH key")
        case .proxy: "Proxy"
        }
        return switch status {
        case .missingOnMac:
            UpdateLocalization.text(ru: "\(name) — запись есть в Cloud, в локальном хранилище она не найдена", en: "\(name) — stored in Cloud, missing from the local vault")
        case .differs:
            UpdateLocalization.text(ru: "\(name) — сохранённые учётные данные различаются", en: "\(name) — saved credentials differ")
        case .keychainUnavailable:
            UpdateLocalization.text(ru: "\(name) — не удалось прочитать запись из Keychain", en: "\(name) — could not read the Keychain item")
        }
    }

    @ViewBuilder
    private var conflictReviewSheet: some View {
        if let scenario = try? SelectiveRemoteVaultConflictReviewScenario.synthetic() {
            SelectiveRemoteVaultConflictReviewView(
                mergedDocument: scenario.mergedDocument,
                conflicts: scenario.conflicts,
                onCancel: { showsConflictReview = false },
                onResolve: { resolutions in
                    do {
                        let resolved = try scenario.resolve(resolutions)
                        conflictReviewMessage = UpdateLocalization.text(
                            ru: "Проверка пройдена: разрешено \(resolutions.count), итоговых записей \(resolved.records.count), удалений \(resolved.tombstones.count).",
                            en: "Test passed: resolved \(resolutions.count), final records \(resolved.records.count), deletions \(resolved.tombstones.count)."
                        )
                        showsConflictReview = false
                    } catch {
                        conflictReviewMessage = nil
                    }
                }
            )
        } else {
            ContentUnavailableView(
                UpdateLocalization.text(ru: "Тест недоступен", en: "Test Unavailable"),
                systemImage: "exclamationmark.triangle"
            )
        }
    }

    private enum Phase: Equatable {
        case idle
        case checking
        case available
        case failed(CloudConnectionIssue)
    }

    private enum AccountSheetMode {
        case signIn
        case registration
    }

    private enum PersonalVaultSetup {
        case checking, empty, needsUnlock, initialDownload, connected
    }

    private enum AccountPhase: Equatable {
        case signedOut
        case restoring
        case signingIn
        case registering
        case signedIn
        case connectingPersonalVault
        case refreshing
        case signingOut

        var isBusy: Bool {
            switch self {
            case .restoring, .signingIn, .registering, .connectingPersonalVault, .refreshing, .signingOut: true
            case .signedOut, .signedIn: false
            }
        }
    }
}
