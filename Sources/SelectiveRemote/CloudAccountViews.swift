import Foundation
import SwiftUI

struct PersonalVaultUnlockView: View {
    let isUnlocking: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onUnlock: (String, SelectiveRemotePersonalVaultAccountEnrollment.UnlockMethod) -> Void

    @State private var secret = ""
    @State private var method = SelectiveRemotePersonalVaultAccountEnrollment.UnlockMethod.accountPassword
    @FocusState private var focusesSecret: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(
                UpdateLocalization.text(ru: "Подключить личный Vault", en: "Connect Personal Vault"),
                systemImage: "lock.open"
            )
            .font(.title2.bold())

            Text(UpdateLocalization.text(
                ru: "Cloud уже подключён. Разблокируйте Vault на этом Mac. Введённые данные используются локально.",
                en: "You’re already signed in to Cloud. Unlock the Vault on this Mac. Your entry is used locally."
            ))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Picker(UpdateLocalization.text(ru: "Способ разблокировки", en: "Unlock method"), selection: $method) {
                Text(UpdateLocalization.text(ru: "Пароль аккаунта", en: "Account password"))
                    .tag(SelectiveRemotePersonalVaultAccountEnrollment.UnlockMethod.accountPassword)
                Text(UpdateLocalization.text(ru: "Фраза восстановления", en: "Recovery phrase"))
                    .tag(SelectiveRemotePersonalVaultAccountEnrollment.UnlockMethod.recoveryPhrase)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isUnlocking)
            .onChange(of: method) { _, _ in secret = ""; focusesSecret = true }

            SecureField(method == .accountPassword
                ? UpdateLocalization.text(ru: "Пароль, которым настроен Vault", en: "Password used to set up the Vault")
                : UpdateLocalization.text(ru: "Фраза восстановления Vault", en: "Vault recovery phrase"), text: $secret)
                .textFieldStyle(.roundedBorder)
                .focused($focusesSecret)
                .disabled(isUnlocking)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isUnlocking { ProgressView().controlSize(.small) }
                Spacer()
                Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isUnlocking)
                Button(UpdateLocalization.text(ru: "Разблокировать", en: "Unlock")) {
                    let value = secret
                    secret = ""
                    onUnlock(value, method)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isUnlocking || secret.isEmpty)
            }
        }
        .padding(24)
        .frame(minWidth: 380, idealWidth: 450, maxWidth: 500)
        .onAppear { focusesSecret = true }
        .interactiveDismissDisabled(isUnlocking)
    }
}

struct SelectiveRemoteCloudSignInView: View {
    let endpoint: URL
    let registrationEnabled: Bool?
    let isSigningIn: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onCreateAccount: () -> Void
    let onSignIn: (String, String) -> Void
    var requiresLocalDataConsent = false

    @State private var email = ""
    @State private var password = ""
    @State private var revealsPassword = false
    @State private var allowsLocalDataSync = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: "cloud.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(UpdateLocalization.text(ru: "Selective Remote Cloud", en: "Selective Remote Cloud"))
                            .font(.title3.weight(.semibold))
                        Text(UpdateLocalization.text(
                            ru: "Войдите для защищённой синхронизации между устройствами",
                            en: "Sign in for protected synchronization across devices"
                        ))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(22)

                Divider()

                Form {
                    Section {
                        TextField(UpdateLocalization.text(ru: "Электронная почта", en: "Email"), text: $email)
                            .textContentType(.username)
                            .disabled(isSigningIn)
                        HStack {
                            Group {
                                if revealsPassword {
                                    TextField(UpdateLocalization.text(ru: "Пароль Selective Remote", en: "Selective Remote Password"), text: $password)
                                } else {
                                    SecureField(UpdateLocalization.text(ru: "Пароль Selective Remote", en: "Selective Remote Password"), text: $password)
                                }
                            }
                            .textContentType(.password)
                            .disabled(isSigningIn)
                            .onSubmit(submit)
                            Button {
                                revealsPassword.toggle()
                            } label: {
                                Image(systemName: revealsPassword ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(UpdateLocalization.text(ru: "Показать или скрыть пароль", en: "Show or hide password"))
                        }
                    }

                    if let errorMessage {
                        Section {
                            Label {
                                Text(errorMessage)
                                    .foregroundStyle(.primary)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Section {
                        LabeledContent(UpdateLocalization.text(ru: "Сервер", en: "Server")) {
                            Text(endpoint.host ?? endpoint.absoluteString)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        Label(
                            UpdateLocalization.text(
                                ru: "Сессия и ключ Personal Vault сохраняются в единой защищённой записи Keychain этого Mac. Пароль используется в памяти только во время входа.",
                                en: "The session and Personal Vault key are stored in this Mac's unified protected Keychain entry. The password is used in memory only while signing in."
                            ),
                            systemImage: "lock.shield"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    if requiresLocalDataConsent {
                        Toggle(UpdateLocalization.text(
                            ru: "Подключить данные этого локального профиля к аккаунту, указанному выше",
                            en: "Connect the data in this local profile to the account above"
                        ), isOn: $allowsLocalDataSync)
                        .disabled(isSigningIn)
                        .onChange(of: email) { _, _ in allowsLocalDataSync = false }
                    }

                    Section {
                        if registrationEnabled == true {
                            Button(
                                UpdateLocalization.text(ru: "Создать новый аккаунт…", en: "Create New Account…"),
                                systemImage: "person.crop.circle.badge.plus",
                                action: onCreateAccount
                            )
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(isSigningIn)
                        } else if registrationEnabled == false {
                            Label(
                                UpdateLocalization.text(
                                    ru: "Регистрация на этом сервере пока отключена. Для входа нужен уже созданный и подтверждённый аккаунт.",
                                    en: "Registration is currently disabled on this server. Sign-in requires an existing verified account."
                                ),
                                systemImage: "person.crop.circle.badge.exclamationmark"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Label(
                                UpdateLocalization.text(
                                    ru: "Сначала проверьте соединение, чтобы узнать, разрешена ли регистрация.",
                                    en: "Check the connection first to learn whether registration is available."
                                ),
                                systemImage: "network"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
            }
            .navigationTitle(UpdateLocalization.text(ru: "Вход", en: "Sign In"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), systemImage: "xmark.circle", action: onCancel)
                        .labelStyle(.titleAndIcon)
                        .keyboardShortcut("w", modifiers: .command)
                        .disabled(isSigningIn)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(UpdateLocalization.text(ru: "Войти", en: "Sign In"), action: submit)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSubmit || isSigningIn)
                }
            }
        }
        .frame(minWidth: 500, idealWidth: 540, maxWidth: .infinity, minHeight: 390, idealHeight: 470, maxHeight: .infinity)
    }

    private var canSubmit: Bool {
        !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (12...1_024).contains(password.count)
            && (!requiresLocalDataConsent || allowsLocalDataSync)
    }

    private func submit() {
        guard canSubmit, !isSigningIn else { return }
        onSignIn(email, password)
    }
}

private enum SelectiveRemoteCloudUsernameAvailability: Equatable {
    case idle
    case checking
    case available
    case taken
    case failed
}

private enum SelectiveRemoteCloudPasswordStrength {
    case weak
    case medium
    case strong

    static func evaluate(_ password: String) -> Self {
        var score = password.count >= 12 ? 1 : 0
        if password.count >= 16 { score += 1 }
        if password.range(of: #"[a-z]"#, options: .regularExpression) != nil { score += 1 }
        if password.range(of: #"[A-Z]"#, options: .regularExpression) != nil { score += 1 }
        if password.range(of: #"[0-9]"#, options: .regularExpression) != nil { score += 1 }
        if password.range(of: #"[^A-Za-z0-9]"#, options: .regularExpression) != nil { score += 1 }
        if Set(password).count >= 8 { score += 1 }
        if score >= 6 { return .strong }
        if score >= 4 { return .medium }
        return .weak
    }

    var title: String {
        switch self {
        case .weak: UpdateLocalization.text(ru: "Слабый", en: "Weak")
        case .medium: UpdateLocalization.text(ru: "Средний", en: "Medium")
        case .strong: UpdateLocalization.text(ru: "Сильный", en: "Strong")
        }
    }

    var color: Color {
        switch self {
        case .weak: .red
        case .medium: .orange
        case .strong: .green
        }
    }

    var progress: Double {
        switch self {
        case .weak: 0.33
        case .medium: 0.66
        case .strong: 1
        }
    }
}

struct SelectiveRemoteCloudRegistrationView: View {
    let endpoint: URL
    let isRegistering: Bool
    let errorMessage: String?
    let onBack: () -> Void
    let onCancel: () -> Void
    let onCheckUsername: (String) async throws -> Bool
    let onRegister: (String, String, String, String) -> Void

    @State private var displayName = ""
    @State private var username = ""
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var usernameAvailability = SelectiveRemoteCloudUsernameAvailability.idle

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(UpdateLocalization.text(ru: "Имя", en: "Display Name"), text: $displayName)
                        .textContentType(.name)
                        .disabled(isRegistering)
                    TextField(UpdateLocalization.text(ru: "Логин", en: "Username"), text: $username)
                        .textContentType(.username)
                        .disabled(isRegistering)
                    usernameAvailabilityView
                    TextField(UpdateLocalization.text(ru: "Электронная почта", en: "Email"), text: $email)
                        .textContentType(.emailAddress)
                        .disabled(isRegistering)
                    SecureField(UpdateLocalization.text(ru: "Новый пароль", en: "New Password"), text: $password)
                        .textContentType(.newPassword)
                        .disabled(isRegistering)
                    if !password.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(UpdateLocalization.text(ru: "Надёжность пароля", en: "Password strength"))
                                Spacer()
                                Text(passwordStrength.title)
                                    .foregroundStyle(passwordStrength.color)
                                    .fontWeight(.semibold)
                            }
                            ProgressView(value: passwordStrength.progress)
                                .tint(passwordStrength.color)
                        }
                        .font(.caption)
                    }
                    SecureField(UpdateLocalization.text(ru: "Повторите пароль", en: "Confirm Password"), text: $confirmation)
                        .textContentType(.newPassword)
                        .disabled(isRegistering)
                        .onSubmit(submit)
                }

                Section {
                    LabeledContent(UpdateLocalization.text(ru: "Сервер", en: "Server")) {
                        Text(endpoint.host ?? endpoint.absoluteString)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Label(
                        UpdateLocalization.text(
                            ru: "Используйте свою доступную почту и придумайте новый пароль минимум из 12 символов. После регистрации откройте письмо и подтвердите адрес.",
                            en: "Use an email address you can access and create a new password of at least 12 characters. Then open the message and verify the address."
                        ),
                        systemImage: "envelope.badge.shield.half.filled"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if !confirmation.isEmpty, password != confirmation {
                    Section {
                        Label(
                            UpdateLocalization.text(ru: "Пароли не совпадают.", en: "Passwords do not match."),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.orange)
                    }
                }

                if let errorMessage {
                    Section {
                        Label {
                            Text(errorMessage)
                                .foregroundStyle(.primary)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(UpdateLocalization.text(ru: "Регистрация в Cloud", en: "Create Cloud Account"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(UpdateLocalization.text(ru: "Назад", en: "Back"), action: onBack)
                        .disabled(isRegistering)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(UpdateLocalization.text(ru: "Зарегистрироваться", en: "Register"), action: submit)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSubmit || isRegistering)
                }
                ToolbarItem(placement: .automatic) {
                    Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), action: onCancel)
                        .disabled(isRegistering)
                }
            }
        }
        .frame(width: 540, height: 570)
        .task(id: normalizedUsername) {
            guard usernameIsValid else {
                usernameAvailability = .idle
                return
            }
            usernameAvailability = .checking
            do {
                try await Task.sleep(for: .milliseconds(450))
                let available = try await onCheckUsername(normalizedUsername)
                guard !Task.isCancelled else { return }
                usernameAvailability = available ? .available : .taken
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                usernameAvailability = .failed
            }
        }
    }

    private var normalizedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var passwordStrength: SelectiveRemoteCloudPasswordStrength {
        SelectiveRemoteCloudPasswordStrength.evaluate(password)
    }

    private var usernameIsValid: Bool {
        normalizedUsername.range(
            of: #"^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$"#,
            options: .regularExpression
        ) != nil
    }

    @ViewBuilder
    private var usernameAvailabilityView: some View {
        switch usernameAvailability {
        case .idle:
            if !username.isEmpty, !usernameIsValid {
                Label(
                    UpdateLocalization.text(
                        ru: "От 3 до 32 символов: латиница, цифры, точка, дефис или подчёркивание.",
                        en: "Use 3–32 characters: Latin letters, digits, dot, hyphen, or underscore."
                    ),
                    systemImage: "info.circle"
                )
                .foregroundStyle(.secondary)
                .font(.caption)
            }
        case .checking:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(UpdateLocalization.text(ru: "Проверяем логин…", en: "Checking username…"))
            }
            .foregroundStyle(.secondary)
            .font(.caption)
        case .available:
            Label(
                UpdateLocalization.text(ru: "Логин свободен", en: "Username is available"),
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
            .font(.caption)
        case .taken:
            Label(
                UpdateLocalization.text(ru: "Этот логин уже занят", en: "This username is already taken"),
                systemImage: "xmark.circle.fill"
            )
            .foregroundStyle(.red)
            .font(.caption)
        case .failed:
            Label(
                UpdateLocalization.text(
                    ru: "Не удалось проверить логин. Измените его или повторите позже.",
                    en: "Could not check the username. Change it or try again later."
                ),
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.orange)
            .font(.caption)
        }
    }

    private var canSubmit: Bool {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let mail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.count <= 120
            && usernameIsValid
            && usernameAvailability == .available
            && !mail.isEmpty && mail.count <= 254
            && (12...1_024).contains(password.count)
            && password == confirmation
    }

    private func submit() {
        guard canSubmit, !isRegistering else { return }
        onRegister(displayName, username, email, password)
    }
}

struct SelectiveRemoteCloudRegistrationConfirmationView: View {
    let email: String
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label(
                    UpdateLocalization.text(ru: "Подтвердите почту", en: "Verify Your Email"),
                    systemImage: "envelope.badge"
                )
            } description: {
                Text(UpdateLocalization.text(
                    ru: "Мы отправили одноразовую ссылку на \(email). Откройте её, затем вернитесь в приложение и войдите с созданным паролем.",
                    en: "We sent a one-time link to \(email). Open it, then return to the app and sign in with the password you created."
                ))
            } actions: {
                Button(UpdateLocalization.text(ru: "Готово", en: "Done"), action: onDone)
                    .buttonStyle(.borderedProminent)
            }
            .padding(36)
            .navigationTitle(UpdateLocalization.text(ru: "Аккаунт создан", en: "Account Created"))
        }
        .frame(width: 540, height: 360)
    }
}

struct SelectiveRemoteCloudTeamInventoryView: View {
    let teams: [SelectiveRemoteCloudTeam]
    let vaultsByTeam: [UUID: [SelectiveRemoteCloudSharedVault]]
    let isRefreshing: Bool
    let errorMessage: String?
    let onRefresh: () -> Void
    let onManage: () -> Void

    var body: some View {
        Section(UpdateLocalization.text(ru: "Команды и общие хранилища", en: "Teams & Shared Vaults")) {
            HStack {
                Text(UpdateLocalization.text(
                    ru: "Доступно команд: \(teams.count)",
                    en: "Available teams: \(teams.count)"
                ))
                .foregroundStyle(.secondary)
                Spacer()
                if isRefreshing {
                    ProgressView().controlSize(.small)
                }
                Button(UpdateLocalization.text(ru: "Обновить", en: "Refresh"), systemImage: "arrow.clockwise") {
                    onRefresh()
                }
                .disabled(isRefreshing)
                Button(UpdateLocalization.text(ru: "Управлять…", en: "Manage…"), systemImage: "slider.horizontal.3") {
                    onManage()
                }
                .disabled(isRefreshing)
            }

            if teams.isEmpty, errorMessage == nil, !isRefreshing {
                Label(
                    UpdateLocalization.text(ru: "Команды пока не назначены.", en: "No teams are assigned yet."),
                    systemImage: "person.3"
                )
                .foregroundStyle(.secondary)
            }

            ForEach(teams) { team in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(team.name, systemImage: "person.3.fill")
                            .font(.headline)
                        Spacer()
                        Text(roleTitle(team.role))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    }

                    let vaults = vaultsByTeam[team.id] ?? []
                    if vaults.isEmpty {
                        Text(UpdateLocalization.text(ru: "Нет общих Vaults", en: "No shared Vaults"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(vaults) { vault in
                            HStack(alignment: .firstTextBaseline) {
                                Label(vault.name, systemImage: "lock.square.stack.fill")
                                Spacer()
                                Text("r\(vault.revision) · k\(vault.keyGeneration)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if vault.rotationRequired {
                                    Label(
                                        UpdateLocalization.text(ru: "Нужна ротация", en: "Rotation required"),
                                        systemImage: "arrow.triangle.2.circlepath"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                }
                            }
                            .padding(.leading, 8)
                        }
                    }
                }
                .padding(.vertical, 5)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func roleTitle(_ role: SelectiveRemoteCloudTeamRole) -> String {
        role.displayRoleTitle()
    }
}
