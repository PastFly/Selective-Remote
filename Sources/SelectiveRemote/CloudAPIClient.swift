import Foundation

enum SelectiveRemoteCloudError: LocalizedError, Equatable {
    case invalidEndpoint
    case insecureEndpoint
    case invalidRequest
    case authenticationRequired
    case logoutUnconfirmed
    case invalidResponse
    case serviceError(Int, String?)
    case incompatibleAPI(Int)
    case personalVaultWriteUnsupported
    case personalVaultIdentityMismatch

    var isAuthenticationLoss: Bool { self == .authenticationRequired || self == .logoutUnconfirmed }

    var errorDescription: String? { message(english: UpdateLocalization.usesEnglish) }

    func message(english: Bool, includeServiceCode: Bool = true) -> String {
        func text(ru: String, en: String) -> String { english ? en : ru }
        return switch self {
        case .personalVaultWriteUnsupported:
            UpdateLocalization.key(AppCopy.personalVaultWriteUnsupported, english: english)
        case .personalVaultIdentityMismatch:
            text(
                ru: "Сессия Cloud относится к другому аккаунту или устройству. Синхронизация Personal Vault приостановлена.",
                en: "This Cloud session belongs to a different account or device. Personal Vault sync is paused."
            )
        case .invalidEndpoint:
            text(
                ru: "Укажите корректный адрес Selective Remote Cloud.",
                en: "Enter a valid Selective Remote Cloud address."
            )
        case .insecureEndpoint:
            text(
                ru: "Для Cloud требуется HTTPS. HTTP разрешён только для localhost.",
                en: "Cloud requires HTTPS. HTTP is allowed only for localhost."
            )
        case .invalidRequest:
            text(
                ru: "Проверьте данные аккаунта и этого Mac.",
                en: "Check the account and this Mac's details."
            )
        case .authenticationRequired:
            text(
                ru: "Сессия Cloud завершена. Войдите снова.",
                en: "The Cloud session ended. Sign in again."
            )
        case .logoutUnconfirmed:
            text(
                ru: "Завершение предыдущего сеанса Cloud не подтверждено: он может сохраниться после перезапуска. Можно отозвать этот Mac с другого доверенного устройства; повторное подключение может потребовать помощи администратора, а Team Vault — ротации ключей.",
                en: "The previous Cloud session may remain after restart. You can revoke this Mac from another trusted device; reconnecting may require administrator assistance, and Team Vault keys may require rotation."
            )
        case .invalidResponse:
            text(
                ru: "Cloud вернул некорректный ответ.",
                en: "Cloud returned an invalid response."
            )
        case let .serviceError(status, code):
            switch code {
            case "vault_write_temporarily_unavailable" where status == 503:
                text(
                    ru: "Запись в Cloud временно недоступна для защиты данных. Сохраните локальные копии.",
                    en: "Writing to Cloud is temporarily unavailable to protect your data. Keep your local copies."
                )
            case "vault_client_upgrade_required":
                text(
                    ru: "Обновите приложение или сервер Cloud перед синхронизацией. Синхронизация остановлена.",
                    en: "Update the app or Cloud server before synchronizing. Synchronization has stopped."
                )
            case "invalid_credentials":
                text(
                    ru: "Неверная электронная почта или пароль.",
                    en: "The email or password is incorrect."
                )
            case "device_conflict" where status == 409:
                text(
                    ru: "Это устройство уже привязано к другому аккаунту Cloud. Добавьте локальный профиль в настройках Cloud и перезапустите приложение, чтобы войти с другим аккаунтом.",
                    en: "This device already belongs to another Cloud account. Add a local profile in Cloud settings and restart the app to sign in to a different account."
                )
            case "email_not_verified":
                text(
                    ru: "Сначала подтвердите электронную почту по ссылке из письма.",
                    en: "Verify your email using the link in the message first."
                )
            case "registration_disabled":
                text(
                    ru: "Регистрация новых аккаунтов отключена на этом сервере.",
                    en: "New-account registration is disabled on this server."
                )
            case "smtp_not_configured":
                text(
                    ru: "Сервер ещё не настроен для отправки письма подтверждения.",
                    en: "The server is not configured to send verification email yet."
                )
            case "account_not_found":
                text(
                    ru: "Пользователь с таким username не найден.",
                    en: "No user with that username was found."
                )
            case "team_member_exists":
                text(
                    ru: "Этот пользователь уже состоит в команде.",
                    en: "This user is already a Team member."
                )
            case "username_exists":
                text(
                    ru: "Этот username уже занят.",
                    en: "This username is already taken."
                )
            case "team_access_denied":
                text(
                    ru: "Для этого действия недостаточно прав в команде.",
                    en: "Your Team role does not allow this action."
                )
            case "team_not_found":
                text(
                    ru: "Команда больше не существует или недоступна.",
                    en: "The Team no longer exists or is unavailable."
                )
            case "team_last_owner":
                text(
                    ru: "В команде должен остаться хотя бы один владелец.",
                    en: "A Team must keep at least one owner."
                )
            default:
                if includeServiceCode {
                    text(
                        ru: "Cloud недоступен (HTTP \(status)\(code.map { ": \($0)" } ?? "")).",
                        en: "Cloud is unavailable (HTTP \(status)\(code.map { ": \($0)" } ?? ""))."
                    )
                } else {
                    text(
                        ru: "Cloud вернул ошибку HTTP \(status). Проверьте адрес сервера и повторите попытку.",
                        en: "Cloud returned HTTP \(status). Check the server address and try again."
                    )
                }
            }
        case let .incompatibleAPI(version):
            text(
                ru: "Версия Cloud API \(version) пока не поддерживается.",
                en: "Cloud API version \(version) is not supported yet."
            )
        }
    }
}

struct SelectiveRemoteCloudMetadata: Codable, Equatable, Sendable {
    var apiVersion: Int
    var vaultSchemaVersion: Int
    var registrationEnabled: Bool
}

struct SelectiveRemoteV1WriteFrame<Envelope: Encodable>: Encodable {
    let protocolName = "framed-v1"
    let envelope: Envelope

    enum CodingKeys: String, CodingKey { case protocolName = "protocol", envelope }
}

struct SelectiveRemoteCloudUser: Codable, Equatable, Sendable {
    var id: UUID
    var email: String
    var username: String
    var displayName: String
}

enum SelectiveRemoteCloudTeamRole: String, Codable, Equatable, Hashable, Sendable {
    case owner
    case admin
    case editor
    case viewer

    func displayRoleTitle(english: Bool = UpdateLocalization.usesEnglish) -> String {
        UpdateLocalization.key("cloud.team.role.\(rawValue)", english: english)
    }
}

struct SelectiveRemoteCloudTeam: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var membershipID: UUID
    var role: SelectiveRemoteCloudTeamRole
    var membershipEpoch: Int
    var createdAt: String
    var updatedAt: String
}

struct SelectiveRemoteCloudSharedVault: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var teamID: UUID
    var name: String
    var revision: Int
    var keyGeneration: Int
    var rotationRequired: Bool
    var createdAt: String
    var updatedAt: String
}

struct SelectiveRemoteCloudTeamMember: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var userID: UUID
    var username: String
    var displayName: String
    var role: SelectiveRemoteCloudTeamRole
    var epoch: Int
    var joinedAt: String
}

struct SelectiveRemoteCloudTeamMemberPage: Equatable, Sendable {
    var members: [SelectiveRemoteCloudTeamMember]
    var nextCursor: UUID?
    var total: Int
}

enum SelectiveRemoteCloudTeamInvitationType: String, Codable, Equatable, Sendable {
    case email
    case username
    case link
}

struct SelectiveRemoteCloudTeamInvitation: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var teamID: UUID
    var teamName: String?
    var type: SelectiveRemoteCloudTeamInvitationType
    var targetUsername: String?
    var role: SelectiveRemoteCloudTeamRole
    var status: String
    var createdAt: String
    var expiresAt: String
    var acceptanceURL: String?
}

struct SelectiveRemoteCloudTeamKeyDevice: Codable, Equatable, Sendable {
    var membershipID: UUID
    var membershipEpoch: Int
    var deviceID: UUID
    var publicKeyAlgorithm: String
    var publicKey: SelectiveRemoteTeamDevicePublicKey
    var hasWrapper: Bool
}

struct SelectiveRemoteCloudSharedVaultEnvelope: Codable, Equatable, Sendable {
    var id: UUID
    var teamID: UUID
    var name: String
    var revision: Int
    var keyGeneration: Int
    var rotationRequired: Bool
    var envelopeVersion: Int?
    var ciphertext: String?
    var nonce: String?
    var authTag: String?
    var contentHash: String?
    var wrapper: SelectiveRemoteTeamVaultKeyWrapper?
    var createdAt: String
    var updatedAt: String

    var payloadEnvelope: SelectiveRemoteTeamVaultPayloadEnvelope? {
        get throws {
            guard revision > 0 else { return nil }
            guard let envelopeVersion, let ciphertext, let nonce, let authTag, let contentHash else {
                throw SelectiveRemoteCloudError.invalidResponse
            }
            do {
                return try SelectiveRemoteTeamVaultPayloadEnvelope(
                    baseRevision: revision - 1,
                    keyGeneration: keyGeneration,
                    envelopeVersion: envelopeVersion,
                    ciphertext: ciphertext,
                    nonce: nonce,
                    authTag: authTag,
                    contentHash: contentHash
                )
            } catch {
                throw SelectiveRemoteCloudError.invalidResponse
            }
        }
    }
}

struct SelectiveRemoteCloudTeamVaultUpload: Encodable, Equatable, Sendable {
    var envelope: SelectiveRemoteTeamVaultPayloadEnvelope
    var wrappers: [SelectiveRemoteTeamVaultKeyWrapper]?

    enum CodingKeys: String, CodingKey {
        case baseRevision, keyGeneration, envelopeVersion
        case ciphertext, nonce, authTag, contentHash, wrappers
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(envelope.baseRevision, forKey: .baseRevision)
        try values.encode(envelope.keyGeneration, forKey: .keyGeneration)
        try values.encode(envelope.envelopeVersion, forKey: .envelopeVersion)
        try values.encode(envelope.ciphertext, forKey: .ciphertext)
        try values.encode(envelope.nonce, forKey: .nonce)
        try values.encode(envelope.authTag, forKey: .authTag)
        try values.encode(envelope.contentHash, forKey: .contentHash)
        try values.encodeIfPresent(wrappers, forKey: .wrappers)
    }
}

struct SelectiveRemoteCloudTeamVaultWriteResult: Equatable, Sendable {
    var conflict: Bool
    var revision: Int
    var keyGeneration: Int
    var rotationCompleted: Bool?
}

struct SelectiveRemoteCloudTeamVaultWrapperGrant: Equatable, Sendable {
    var granted: Bool
    var keyGeneration: Int
    var deviceID: UUID
}

struct SelectiveRemoteCloudDeviceRegistration: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var platform: String
    var appVersion: String
    var publicKey: SelectiveRemoteTeamDevicePublicKey?

    static func thisMac(
        id: UUID,
        name: String = Host.current().localizedName ?? "Mac",
        publicKey: SelectiveRemoteTeamDevicePublicKey? = nil
    ) -> Self {
        Self(
            id: id,
            name: name,
            platform: "macos",
            appVersion: AppBuildInfo.version,
            publicKey: publicKey
        )
    }
}

typealias SelectiveRemoteCloudDataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

enum SelectiveRemoteCloudEndpoint {
    static let production = "https://cloud.pastfly.ru"

    static func normalized(_ value: String) throws -> URL {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              let host = url.host,
              !host.isEmpty,
              url.user == nil,
              url.password == nil,
              url.path.isEmpty || url.path == "/",
              url.query == nil,
              url.fragment == nil
        else { throw SelectiveRemoteCloudError.invalidEndpoint }

        let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
        guard scheme == "https" || (scheme == "http" && isLocal) else {
            throw SelectiveRemoteCloudError.insecureEndpoint
        }
        return url
    }
}

enum SelectiveRemoteCloudPortalURL {
    static func login(endpoint: String) -> URL? {
        guard let base = try? SelectiveRemoteCloudEndpoint.normalized(endpoint),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { return nil }
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "auth", value: "login")]
        return components.url
    }

    static func devices(endpoint: URL) -> URL? {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        else { return nil }
        components.path = "/app/devices"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    static func registration(endpoint: URL) -> URL {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "auth", value: "registration")]
        components.fragment = nil
        return components.url!
    }
}

struct SelectiveRemoteCloudSessionBinding: Sendable {
    let endpoint: URL
    let epoch: UUID
    fileprivate let token: String

    @MainActor
    func withCurrentPersonalVault<T>(
        tokenStore: any SelectiveRemoteCloudTokenStore,
        keyStore: any SelectiveRemotePersonalVaultKeyStore,
        deviceID: UUID,
        expected: SelectiveRemotePersonalVaultKeyMaterial?,
        perform: @MainActor () throws -> T
    ) throws -> T {
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: epoch) {
            guard !Task.isCancelled, try tokenStore.token(for: endpoint) == token else { throw CancellationError() }
            try SelectiveRemoteCloudAPIClient.validatePersonalVaultIdentity(
                endpoint: endpoint, token: token, tokenStore: tokenStore, deviceID: deviceID
            )
            guard try keyStore.material(endpoint: endpoint, deviceID: deviceID) == expected else { throw CancellationError() }
            return try perform()
        }
    }

    @MainActor
    func commitPersonalVault(
        tokenStore: any SelectiveRemoteCloudTokenStore,
        keyStore: any SelectiveRemotePersonalVaultKeyStore,
        deviceID: UUID,
        expected: SelectiveRemotePersonalVaultKeyMaterial?,
        material: SelectiveRemotePersonalVaultKeyMaterial,
        apply: @MainActor () throws -> Bool
    ) throws -> Bool {
        try withCurrentPersonalVault(
            tokenStore: tokenStore, keyStore: keyStore, deviceID: deviceID, expected: expected
        ) {
            guard try apply() else { return false }
            try keyStore.saveIfCurrent(material, endpoint: endpoint, deviceID: deviceID, token: token, replacing: expected)
            return true
        }
    }
}

struct SelectiveRemoteCloudSessionLoss: Sendable, Equatable {
    let endpoint: URL
    let epoch: UUID
    func matches(_ session: SelectiveRemoteCloudSessionBinding) -> Bool {
        endpoint == session.endpoint && epoch == session.epoch
    }
}

actor SelectiveRemoteCloudAPIClient {
    private let dataLoader: SelectiveRemoteCloudDataLoader
    private let boundPublicationSession: SelectiveRemotePublicationSession?
    private let cleanupWarning: @Sendable () async -> Void
    private let sessionLost: @Sendable (SelectiveRemoteCloudSessionLoss) async -> Void
    let tokenStore: any SelectiveRemoteCloudTokenStore
    let publicationStore: @Sendable () throws -> SelectiveRemoteVaultPublicationStore
    let checkLocalPersonalVaultWrite: @Sendable () throws -> Void
    var publicationRetirementSessions: [String: SelectiveRemotePublicationSession] = [:]
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(
        session: URLSession? = nil,
        tokenStore: any SelectiveRemoteCloudTokenStore = SelectiveRemoteCloudKeychainTokenStore(),
        dataLoader: SelectiveRemoteCloudDataLoader? = nil,
        boundPublicationSession: SelectiveRemotePublicationSession? = nil,
        cleanupWarning: @escaping @Sendable () async -> Void = {
            await MainActor.run { SyncPresentationStore.shared.reportUnconfirmedSessionCleanup() }
        },
        sessionLost: @escaping @Sendable (SelectiveRemoteCloudSessionLoss) async -> Void = { loss in
            await MainActor.run { NotificationCenter.default.post(name: .selectiveRemoteCloudSessionLost, object: loss) }
        },
        publicationStore: @escaping @Sendable () throws -> SelectiveRemoteVaultPublicationStore = { try SelectiveRemoteVaultPublicationStore() },
        checkLocalPersonalVaultWrite: @escaping @Sendable () throws -> Void = {
            try LegacyProfileChangeDetector.requireUnchangedPersonalVaultSources(NativeCloudWorkspace.current.defaults)
        }
    ) {
        self.tokenStore = tokenStore
        self.boundPublicationSession = boundPublicationSession
        self.cleanupWarning = cleanupWarning
        self.sessionLost = sessionLost
        self.publicationStore = publicationStore
        self.checkLocalPersonalVaultWrite = checkLocalPersonalVaultWrite
        self.dataLoader = dataLoader ?? { request in
            try await (session ?? SelectiveRemoteCloudTransport.session).data(for: request)
        }
    }

    func bound(to session: SelectiveRemotePublicationSession) -> SelectiveRemoteCloudAPIClient {
        .init(tokenStore: tokenStore, dataLoader: dataLoader, boundPublicationSession: session,
              cleanupWarning: cleanupWarning,
              sessionLost: sessionLost,
              publicationStore: publicationStore,
              checkLocalPersonalVaultWrite: checkLocalPersonalVaultWrite)
    }

    func metadata(endpoint: URL) async throws -> SelectiveRemoteCloudMetadata {
        let url = endpoint.appending(path: "v1/meta")
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("SelectiveRemote/\(AppBuildInfo.version)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await dataLoader(request)
        guard let http = response as? HTTPURLResponse else {
            throw SelectiveRemoteCloudError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let service = try? decoder.decode(CloudServiceError.self, from: data)
            throw SelectiveRemoteCloudError.serviceError(http.statusCode, service?.error)
        }
        guard let metadata = try? decoder.decode(SelectiveRemoteCloudMetadata.self, from: data) else {
            throw SelectiveRemoteCloudError.invalidResponse
        }
        guard metadata.apiVersion == 1 else {
            throw SelectiveRemoteCloudError.incompatibleAPI(metadata.apiVersion)
        }
        return metadata
    }

    func requireV1WriteFence(endpoint: URL, session: SelectiveRemoteCloudSessionBinding, personal: Bool = false) async throws {
        guard session.endpoint == endpoint else { throw CancellationError() }
        try checkSession(session)
        try boundPublicationSession?.check()
        var request = URLRequest(url: endpoint.appending(path: "v1/meta"))
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (_, response) = try await dataLoader(request)
        try checkSession(session)
        try boundPublicationSession?.check()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw SelectiveRemoteCloudError.serviceError(426, "vault_client_upgrade_required") }
        let personalPilot = personal && http.value(forHTTPHeaderField: "X-Selective-Personal-Vault-Write-Status") == "pilot"
        if !personalPilot,
           http.value(forHTTPHeaderField: "X-Selective-V1-Write-Status") == "vault_write_temporarily_unavailable" {
            throw SelectiveRemoteCloudError.serviceError(503, "vault_write_temporarily_unavailable")
        }
        guard http.value(forHTTPHeaderField: "X-Selective-V1-Write-Fence") == "1"
        else {
            if personal { throw SelectiveRemoteCloudError.personalVaultWriteUnsupported }
            throw SelectiveRemoteCloudError.serviceError(426, "vault_client_upgrade_required")
        }
        if personalPilot {
            let (_, availability) = try await authorizedResponse(
                endpoint: endpoint, path: "v1/vault/write-availability",
                headers: ["Cache-Control": "no-store"], session: session
            )
            try boundPublicationSession?.check()
            guard availability.statusCode == 204 else {
                throw SelectiveRemoteCloudError.serviceError(503, "vault_write_temporarily_unavailable")
            }
        }
    }

    func hasStoredSession(endpoint: URL) -> Bool {
        (try? storedToken(for: endpoint)) != nil
    }

    func login(
        endpoint: URL,
        email: String,
        password: String,
        device: SelectiveRemoteCloudDeviceRegistration
    ) async throws -> SelectiveRemoteCloudUser {
        try await loginWithSession(endpoint: endpoint, email: email, password: password, device: device).user
    }

    func loginWithSession(
        endpoint: URL,
        email: String,
        password: String,
        device: SelectiveRemoteCloudDeviceRegistration,
        adoptIdentity: @Sendable (UUID, UUID) throws -> Void = { _, _ in }
    ) async throws -> (user: SelectiveRemoteCloudUser, session: SelectiveRemoteCloudSessionBinding) {
        let loginEpoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedEmail.isEmpty, normalizedEmail.count <= 254,
              password.count >= 12, password.count <= 1_024,
              !normalizedName.isEmpty, normalizedName.count <= 120,
              !device.platform.isEmpty, device.platform.count <= 80,
              device.appVersion.count <= 40
        else { throw SelectiveRemoteCloudError.invalidRequest }

        let body = LoginRequest(
            email: normalizedEmail,
            password: password,
            device: .init(
                id: device.id,
                name: normalizedName,
                platform: device.platform,
                appVersion: device.appVersion,
                publicKey: device.publicKey
            )
        )
        var request = JSONRequest(
            url: endpoint.appending(path: "v1/auth/login"),
            method: "POST",
            body: try encoder.encode(body)
        ).value
        request.timeoutInterval = 20
        let (data, response) = try await dataLoader(request)
        let http = try httpResponse(response)
        guard (200..<300).contains(http.statusCode) else {
            throw serviceError(status: http.statusCode, data: data)
        }
        guard Self.validLoginJSON(data),
              let result = try? decoder.decode(LoginResponse.self, from: data),
              (32...256).contains(result.token.count),
              result.deviceID == device.id,
              Self.validUser(result.user)
        else { throw SelectiveRemoteCloudError.invalidResponse }
        let session = try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: loginEpoch) {
            try Task.checkCancellation()
            // Until the authenticated identity is durable, keep the previous
            // token and epoch usable. Receipts for other tokens cannot be used.
            try adoptIdentity(result.user.id, result.deviceID)
            try rememberPublicationAccount(result.user.id, endpoint: endpoint, token: result.token, deviceID: result.deviceID)
            try tokenStore.saveToken(result.token, for: endpoint)
            return try SelectiveRemotePublicationLifecycle.transitionIfCurrent(endpoint: endpoint, expectedEpoch: loginEpoch) { epoch in
                SelectiveRemoteCloudSessionBinding(endpoint: endpoint, epoch: epoch, token: result.token)
            }
        }
        await MainActor.run { SelectiveRemotePublicationPresentation.shared.clearInvalidSessions(endpoint: endpoint) }
        try checkSession(session)
        return (result.user, session)
    }

    func sessionBinding(endpoint: URL, expectedEpoch: UUID? = nil) throws -> SelectiveRemoteCloudSessionBinding {
        let epoch = expectedEpoch ?? SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        guard let token = try storedToken(for: endpoint) else { throw SelectiveRemoteCloudError.authenticationRequired }
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: epoch) {}
        return .init(endpoint: endpoint, epoch: epoch, token: token)
    }

    func checkSession(_ session: SelectiveRemoteCloudSessionBinding) throws {
        try checkSessionAuthorization(session)
        try Task.checkCancellation()
    }

    func checkSessionAuthorization(_ session: SelectiveRemoteCloudSessionBinding) throws {
        let token = try storedToken(for: session.endpoint)
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: session.endpoint, expectedEpoch: session.epoch) {
            guard token == session.token else { throw CancellationError() }
        }
    }

    func checkPersonalVaultSession(
        _ session: SelectiveRemoteCloudSessionBinding, deviceID: UUID, accountID: UUID? = nil
    ) throws {
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: session.endpoint, expectedEpoch: session.epoch) {
            guard !Task.isCancelled, try storedToken(for: session.endpoint) == session.token else { throw CancellationError() }
            try Self.validatePersonalVaultIdentity(
                endpoint: session.endpoint, token: session.token, tokenStore: tokenStore, deviceID: deviceID, accountID: accountID
            )
        }
    }

    nonisolated func personalVaultSessionBinding(
        endpoint: URL, deviceID: UUID, expectedEpoch: UUID
    ) throws -> SelectiveRemoteCloudSessionBinding {
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: expectedEpoch) {
            try Task.checkCancellation()
            guard let token = try storedToken(for: endpoint) else {
                throw SelectiveRemoteCloudError.authenticationRequired
            }
            try Self.validatePersonalVaultIdentity(endpoint: endpoint, token: token, tokenStore: tokenStore, deviceID: deviceID)
            return .init(endpoint: endpoint, epoch: expectedEpoch, token: token)
        }
    }

    func savePersonalVaultMaterial(
        _ material: SelectiveRemotePersonalVaultKeyMaterial,
        session: SelectiveRemoteCloudSessionBinding,
        deviceID: UUID,
        keyStore: any SelectiveRemotePersonalVaultKeyStore,
        replacing expected: SelectiveRemotePersonalVaultKeyMaterial?
    ) throws {
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: session.endpoint, expectedEpoch: session.epoch) {
            try checkPersonalVaultSession(session, deviceID: deviceID)
            try keyStore.saveIfCurrent(material, endpoint: session.endpoint, deviceID: deviceID, token: session.token, replacing: expected)
        }
    }

    func registrationUsernameAvailable(endpoint: URL, username: String) async throws -> Bool {
        let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedUsername.range(
            of: #"^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$"#,
            options: .regularExpression
        ) != nil else { throw SelectiveRemoteCloudError.invalidRequest }
        var components = URLComponents(
            url: endpoint.appending(path: "v1/auth/username-availability"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "username", value: normalizedUsername)]
        guard let url = components?.url else { throw SelectiveRemoteCloudError.invalidEndpoint }
        let request = JSONRequest(url: url, method: "GET", body: nil).value
        let (data, response) = try await dataLoader(request)
        let http = try httpResponse(response)
        guard http.statusCode == 200 else {
            throw serviceError(status: http.statusCode, data: data)
        }
        guard Self.exactKeys(
            try? JSONSerialization.jsonObject(with: data),
            expected: ["username", "available"]
        ),
        let result = try? decoder.decode(UsernameAvailabilityResponse.self, from: data),
        result.username == normalizedUsername
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.available
    }

    func register(
        endpoint: URL,
        displayName: String,
        username: String,
        email: String,
        password: String,
        device: SelectiveRemoteCloudDeviceRegistration
    ) async throws {
        let normalizedDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDeviceName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedDisplayName.isEmpty, normalizedDisplayName.count <= 120,
              normalizedUsername.range(
                  of: #"^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$"#,
                  options: .regularExpression
              ) != nil,
              !normalizedEmail.isEmpty, normalizedEmail.count <= 254,
              password.count >= 12, password.count <= 1_024,
              !normalizedDeviceName.isEmpty, normalizedDeviceName.count <= 120,
              !device.platform.isEmpty, device.platform.count <= 80,
              device.appVersion.count <= 40
        else { throw SelectiveRemoteCloudError.invalidRequest }

        let body = RegistrationRequest(
            email: normalizedEmail,
            password: password,
            username: normalizedUsername,
            displayName: normalizedDisplayName,
            device: .init(
                id: device.id,
                name: normalizedDeviceName,
                platform: device.platform,
                appVersion: device.appVersion,
                publicKey: device.publicKey
            )
        )
        let request = JSONRequest(
            url: endpoint.appending(path: "v1/auth/register"),
            method: "POST",
            body: try encoder.encode(body)
        ).value
        let (data, response) = try await dataLoader(request)
        let http = try httpResponse(response)
        guard http.statusCode == 201 else {
            throw serviceError(status: http.statusCode, data: data)
        }
        guard Self.exactKeys(
            try? JSONSerialization.jsonObject(with: data),
            expected: ["verificationRequired"]
        ),
        let result = try? decoder.decode(RegistrationResponse.self, from: data),
        result.verificationRequired
        else { throw SelectiveRemoteCloudError.invalidResponse }
    }

    func currentUser(endpoint: URL) async throws -> SelectiveRemoteCloudUser {
        try await currentAccount(endpoint: endpoint).user
    }

    func currentAccount(
        endpoint: URL,
        session expectedSession: SelectiveRemoteCloudSessionBinding? = nil,
        adoptIdentity: @Sendable (UUID, UUID) throws -> Void = { _, _ in }
    ) async throws -> (user: SelectiveRemoteCloudUser, deviceID: UUID, session: SelectiveRemoteCloudSessionBinding) {
        let session: SelectiveRemoteCloudSessionBinding
        if let boundPublicationSession {
            let authorization = try boundPublicationSession.requestAuthorization(endpoint: endpoint)
            if let expectedSession {
                guard expectedSession.endpoint == endpoint, expectedSession.epoch == authorization.epoch,
                      expectedSession.token == authorization.token else { throw CancellationError() }
            }
            session = .init(endpoint: endpoint, epoch: authorization.epoch, token: authorization.token)
        } else {
            session = try expectedSession ?? sessionBinding(endpoint: endpoint)
        }
        let data = try await authorizedData(
            endpoint: endpoint, path: "v1/me", session: boundPublicationSession == nil ? session : nil
        )
        guard let deviceID = Self.currentUserDeviceID(data),
              let user = try? decoder.decode(SelectiveRemoteCloudUser.self, from: data),
              Self.validUser(user)
        else {
            throw SelectiveRemoteCloudError.invalidResponse
        }
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: session.epoch) {
            try checkSession(session)
            if let boundPublicationSession {
                try boundPublicationSession.check()
                guard boundPublicationSession.accountID == user.id, boundPublicationSession.deviceID == deviceID
                else { throw CancellationError() }
            }
            try adoptIdentity(user.id, deviceID)
            try rememberPublicationAccount(user.id, endpoint: endpoint, token: session.token, deviceID: deviceID)
        }
        return (user, deviceID, session)
    }

    func pendingDeviceIDs(endpoint: URL) async throws -> [UUID] {
        let data = try await authorizedData(endpoint: endpoint, path: "v1/devices")
        return try Self.pendingDeviceIDs(from: data)
    }

    static func pendingDeviceIDs(from data: Data) throws -> [UUID] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              exactKeys(root, expected: ["devices"]),
              let devices = root["devices"] as? [[String: Any]],
              devices.count <= 1_000
        else { throw SelectiveRemoteCloudError.invalidResponse }
        var seen: Set<UUID> = []
        var pending: [UUID] = []
        let expected: Set<String> = [
            "app_version", "created_at", "id", "key_approved_at", "key_registered",
            "last_seen_at", "name", "platform", "public_key", "public_key_algorithm",
            "revoked_at"
        ]
        for device in devices {
            guard exactKeys(device, expected: expected),
                  let rawID = device["id"] as? String,
                  let id = UUID(uuidString: rawID), id.isSelectiveRemoteCloudUUID,
                  seen.insert(id).inserted,
                  let registered = device["key_registered"] as? Bool,
                  device["key_approved_at"] is NSNull || device["key_approved_at"] is String,
                  device["revoked_at"] is NSNull || device["revoked_at"] is String
            else { throw SelectiveRemoteCloudError.invalidResponse }
            if registered && device["key_approved_at"] is NSNull &&
                device["revoked_at"] is NSNull { pending.append(id) }
        }
        return pending
    }

    func teams(endpoint: URL) async throws -> [SelectiveRemoteCloudTeam] {
        let data = try await authorizedData(endpoint: endpoint, path: "v1/teams")
        guard Self.validTeamsJSON(data),
              let result = try? decoder.decode(TeamsResponse.self, from: data),
              result.teams.count <= 1_000,
              result.teams.allSatisfy({ team in
                  team.id.isSelectiveRemoteCloudUUID
                      && team.membershipID.isSelectiveRemoteCloudUUID
                      && team.membershipEpoch > 0
                      && !team.name.isEmpty
                      && team.name.count <= 120
                      && !team.createdAt.isEmpty
                      && !team.updatedAt.isEmpty
              }),
              Set(result.teams.map(\.id)).count == result.teams.count,
              Set(result.teams.map(\.membershipID)).count == result.teams.count
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.teams
    }

    func createTeam(endpoint: URL, name: String) async throws -> SelectiveRemoteCloudTeam {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedName.isEmpty, normalizedName.count <= 120 else {
            throw SelectiveRemoteCloudError.invalidRequest
        }
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/teams",
            method: "POST",
            body: try encoder.encode(TeamNameRequest(name: normalizedName)),
            headers: ["Idempotency-Key": Self.idempotencyKey("team-create")]
        )
        guard http.statusCode == 201 else { throw serviceError(status: http.statusCode, data: data) }
        guard Self.validSingleTeamJSON(data),
              let result = try? decoder.decode(TeamResponse.self, from: data),
              Self.validTeam(result.team)
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.team
    }

    func teamMembers(endpoint: URL, teamID: UUID) async throws -> [SelectiveRemoteCloudTeamMember] {
        guard teamID.isSelectiveRemoteCloudUUID else { throw SelectiveRemoteCloudError.invalidRequest }
        let data = try await authorizedData(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/members"
        )
        guard Self.validTeamMembersJSON(data),
              let result = try? decoder.decode(TeamMembersResponse.self, from: data),
              result.members.count <= 10_000,
              result.members.allSatisfy(Self.validTeamMember),
              Set(result.members.map(\.id)).count == result.members.count
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.members
    }

    func teamMembersPage(
        endpoint: URL,
        teamID: UUID,
        search: String = "",
        role: SelectiveRemoteCloudTeamRole? = nil,
        limit: Int = 50,
        cursor: UUID? = nil
    ) async throws -> SelectiveRemoteCloudTeamMemberPage {
        let normalizedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard teamID.isSelectiveRemoteCloudUUID,
              normalizedSearch.count <= 120,
              (1...100).contains(limit),
              cursor?.isSelectiveRemoteCloudUUID ?? true
        else { throw SelectiveRemoteCloudError.invalidRequest }
        var queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        if !normalizedSearch.isEmpty { queryItems.append(URLQueryItem(name: "search", value: normalizedSearch)) }
        if let role { queryItems.append(URLQueryItem(name: "role", value: role.rawValue)) }
        if let cursor { queryItems.append(URLQueryItem(name: "cursor", value: cursor.canonicalCloudString)) }
        let data = try await authorizedData(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/members",
            queryItems: queryItems
        )
        if Self.validTeamMembersJSON(data),
           let legacy = try? decoder.decode(TeamMembersResponse.self, from: data),
           legacy.members.count <= 10_000,
           legacy.members.allSatisfy(Self.validTeamMember),
           Set(legacy.members.map(\.id)).count == legacy.members.count {
            let searchValue = normalizedSearch.lowercased()
            let filtered = legacy.members.filter { member in
                (searchValue.isEmpty
                    || member.username.lowercased().contains(searchValue)
                    || member.displayName.lowercased().contains(searchValue))
                    && (role == nil || member.role == role)
            }
            let start: Int
            if let cursor {
                guard let cursorIndex = filtered.firstIndex(where: { $0.id == cursor })
                else { throw SelectiveRemoteCloudError.invalidResponse }
                start = filtered.index(after: cursorIndex)
            } else {
                start = filtered.startIndex
            }
            let end = min(start + limit, filtered.endIndex)
            let members = Array(filtered[start..<end])
            return SelectiveRemoteCloudTeamMemberPage(
                members: members,
                nextCursor: end < filtered.endIndex ? members.last?.id : nil,
                total: filtered.count
            )
        }
        guard Self.validTeamMemberPageJSON(data),
              let result = try? decoder.decode(TeamMemberPageResponse.self, from: data),
              result.members.count <= limit,
              result.total >= result.members.count,
              result.members.allSatisfy(Self.validTeamMember),
              Set(result.members.map(\.id)).count == result.members.count,
              result.nextCursor?.isSelectiveRemoteCloudUUID ?? true
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return SelectiveRemoteCloudTeamMemberPage(
            members: result.members,
            nextCursor: result.nextCursor,
            total: result.total
        )
    }

    func teamInvitations(
        endpoint: URL,
        teamID: UUID
    ) async throws -> [SelectiveRemoteCloudTeamInvitation] {
        guard teamID.isSelectiveRemoteCloudUUID else { throw SelectiveRemoteCloudError.invalidRequest }
        let data = try await authorizedData(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/invitations"
        )
        return try Self.decodeTeamInvitations(data, expectedTeamID: teamID, endpoint: endpoint)
    }

    func pendingTeamInvitations(endpoint: URL) async throws -> [SelectiveRemoteCloudTeamInvitation] {
        let data = try await authorizedData(endpoint: endpoint, path: "v1/team-invitations")
        let invitations = try Self.decodeTeamInvitations(data, expectedTeamID: nil, endpoint: endpoint)
        guard invitations.allSatisfy({ $0.type == .username }) else {
            throw SelectiveRemoteCloudError.invalidResponse
        }
        return invitations
    }

    func inviteTeamMember(
        endpoint: URL,
        teamID: UUID,
        username: String,
        role: SelectiveRemoteCloudTeamRole
    ) async throws -> SelectiveRemoteCloudTeamInvitation {
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedUsername = trimmedUsername.hasPrefix("@")
            ? String(trimmedUsername.dropFirst())
            : trimmedUsername
        guard teamID.isSelectiveRemoteCloudUUID,
              normalizedUsername.range(
                  of: #"^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$"#,
                  options: .regularExpression
              ) != nil,
              role != .owner
        else { throw SelectiveRemoteCloudError.invalidRequest }
        let invitation = try await createTeamInvitation(
            endpoint: endpoint,
            teamID: teamID,
            request: TeamInvitationRequest(username: normalizedUsername, email: nil, type: nil, role: role)
        )
        guard invitation.type == .username,
              invitation.targetUsername == normalizedUsername,
              invitation.acceptanceURL == nil
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return invitation
    }

    func inviteTeamMember(endpoint: URL, teamID: UUID, email: String, role: SelectiveRemoteCloudTeamRole) async throws -> SelectiveRemoteCloudTeamInvitation {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard teamID.isSelectiveRemoteCloudUUID, normalizedEmail.contains("@"), normalizedEmail.count <= 320, role != .owner else {
            throw SelectiveRemoteCloudError.invalidRequest
        }
        let invitation = try await createTeamInvitation(
            endpoint: endpoint, teamID: teamID,
            request: TeamInvitationRequest(username: nil, email: normalizedEmail, type: "email", role: role)
        )
        guard invitation.type == .email, invitation.acceptanceURL == nil else { throw SelectiveRemoteCloudError.invalidResponse }
        return invitation
    }

    func createTeamInvitationLink(
        endpoint: URL,
        teamID: UUID,
        role: SelectiveRemoteCloudTeamRole
    ) async throws -> SelectiveRemoteCloudTeamInvitation {
        guard teamID.isSelectiveRemoteCloudUUID, role != .owner else {
            throw SelectiveRemoteCloudError.invalidRequest
        }
        let invitation = try await createTeamInvitation(
            endpoint: endpoint,
            teamID: teamID,
            request: TeamInvitationRequest(username: nil, email: nil, type: "link", role: role)
        )
        guard invitation.type == .link, invitation.acceptanceURL != nil else {
            throw SelectiveRemoteCloudError.invalidResponse
        }
        return invitation
    }

    private func createTeamInvitation(
        endpoint: URL,
        teamID: UUID,
        request: TeamInvitationRequest
    ) async throws -> SelectiveRemoteCloudTeamInvitation {
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/invitations",
            method: "POST",
            body: try encoder.encode(request),
            headers: ["Idempotency-Key": Self.idempotencyKey("team-invite")]
        )
        guard http.statusCode == 201 else { throw serviceError(status: http.statusCode, data: data) }
        guard Self.validTeamInvitationJSON(data),
              let result = try? decoder.decode(TeamInvitationResponse.self, from: data),
              Self.validTeamInvitation(result.invitation, teamID: teamID, endpoint: endpoint)
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.invitation
    }

    func acceptTeamInvitation(endpoint: URL, invitationID: UUID) async throws -> SelectiveRemoteCloudTeamMember {
        guard invitationID.isSelectiveRemoteCloudUUID else { throw SelectiveRemoteCloudError.invalidRequest }
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/team-invitations/accept",
            method: "POST",
            body: try encoder.encode(TeamInvitationAcceptanceRequest(invitationID: invitationID)),
            headers: ["Idempotency-Key": Self.idempotencyKey("team-invite-accept")]
        )
        guard http.statusCode == 200,
              Self.validTeamInvitationAcceptanceJSON(data),
              let result = try? decoder.decode(TeamInvitationAcceptanceResponse.self, from: data),
              Self.validTeamMember(result.membership)
        else {
            if http.statusCode != 200 { throw serviceError(status: http.statusCode, data: data) }
            throw SelectiveRemoteCloudError.invalidResponse
        }
        return result.membership
    }

    func cancelTeamInvitation(
        endpoint: URL,
        teamID: UUID,
        invitationID: UUID
    ) async throws {
        guard teamID.isSelectiveRemoteCloudUUID, invitationID.isSelectiveRemoteCloudUUID else {
            throw SelectiveRemoteCloudError.invalidRequest
        }
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/invitations/\(invitationID.canonicalCloudString)",
            method: "DELETE",
            headers: ["Idempotency-Key": Self.idempotencyKey("team-invite-cancel")]
        )
        guard http.statusCode == 200,
              Self.validTeamInvitationCancellationJSON(data),
              (try? decoder.decode(TeamInvitationCancellationResponse.self, from: data).cancelled) == true
        else {
            if http.statusCode != 200 { throw serviceError(status: http.statusCode, data: data) }
            throw SelectiveRemoteCloudError.invalidResponse
        }
    }

    func sharedVaults(endpoint: URL, teamID: UUID) async throws -> [SelectiveRemoteCloudSharedVault] {
        guard teamID.isSelectiveRemoteCloudUUID else { throw SelectiveRemoteCloudError.invalidRequest }
        let data = try await authorizedData(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/vaults"
        )
        guard Self.validSharedVaultsJSON(data),
              let result = try? decoder.decode(SharedVaultsResponse.self, from: data),
              result.vaults.count <= 10_000,
              result.vaults.allSatisfy({ Self.validSharedVault($0, teamID: teamID) }),
              Set(result.vaults.map(\.id)).count == result.vaults.count
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.vaults
    }

    func createSharedVault(
        endpoint: URL,
        teamID: UUID,
        name: String
    ) async throws -> SelectiveRemoteCloudSharedVault {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard teamID.isSelectiveRemoteCloudUUID,
              !normalizedName.isEmpty,
              normalizedName.count <= 120
        else { throw SelectiveRemoteCloudError.invalidRequest }
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/vaults",
            method: "POST",
            body: try encoder.encode(TeamNameRequest(name: normalizedName)),
            headers: ["Idempotency-Key": Self.idempotencyKey("vault-create")]
        )
        guard http.statusCode == 201 else { throw serviceError(status: http.statusCode, data: data) }
        guard Self.validSingleSharedVaultJSON(data),
              let result = try? decoder.decode(SharedVaultResponse.self, from: data),
              Self.validSharedVault(result.vault, teamID: teamID)
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.vault
    }

    func renameSharedVault(
        endpoint: URL,
        teamID: UUID,
        vaultID: UUID,
        name: String
    ) async throws -> SelectiveRemoteCloudSharedVault {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard teamID.isSelectiveRemoteCloudUUID,
              vaultID.isSelectiveRemoteCloudUUID,
              !normalizedName.isEmpty,
              normalizedName.count <= 120
        else { throw SelectiveRemoteCloudError.invalidRequest }
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/vaults/\(vaultID.canonicalCloudString)",
            method: "PATCH",
            body: try encoder.encode(TeamNameRequest(name: normalizedName)),
            headers: ["Idempotency-Key": Self.idempotencyKey("vault-rename")]
        )
        guard http.statusCode == 200 else { throw serviceError(status: http.statusCode, data: data) }
        guard Self.validSingleSharedVaultJSON(data),
              let result = try? decoder.decode(SharedVaultResponse.self, from: data),
              Self.validSharedVault(result.vault, teamID: teamID),
              result.vault.id == vaultID
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.vault
    }

    func teamKeyDevices(
        endpoint: URL,
        teamID: UUID,
        vaultID: UUID
    ) async throws -> [SelectiveRemoteCloudTeamKeyDevice] {
        guard teamID.isSelectiveRemoteCloudUUID, vaultID.isSelectiveRemoteCloudUUID else {
            throw SelectiveRemoteCloudError.invalidRequest
        }
        let data = try await authorizedData(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/vaults/\(vaultID.canonicalCloudString)/key-devices"
        )
        guard Self.validTeamKeyDevicesJSON(data),
              let result = try? decoder.decode(TeamKeyDevicesResponse.self, from: data),
              result.devices.count <= 1_024,
              result.devices.allSatisfy({ device in
                  device.membershipID.isSelectiveRemoteCloudUUID
                      && device.deviceID.isSelectiveRemoteCloudUUID
                      && device.membershipEpoch > 0
                      && device.publicKeyAlgorithm == "p256-ecdh-v1"
              }),
              Set(result.devices.map(\.deviceID)).count == result.devices.count
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.devices
    }

    func grantSharedVaultWrapper(
        endpoint: URL,
        teamID: UUID,
        vaultID: UUID,
        keyGeneration: Int,
        wrapper: SelectiveRemoteTeamVaultKeyWrapper,
        idempotencyKey: String
    ) async throws -> SelectiveRemoteCloudTeamVaultWrapperGrant {
        let wrapperIsValid = (try? Self.validWrapper(
            wrapper,
            teamID: teamID,
            vaultID: vaultID,
            keyGeneration: keyGeneration
        )) == true
        guard teamID.isSelectiveRemoteCloudUUID,
              vaultID.isSelectiveRemoteCloudUUID,
              keyGeneration > 0,
              Self.validIdempotencyKey(idempotencyKey),
              wrapperIsValid
        else { throw SelectiveRemoteCloudError.invalidRequest }

        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/vaults/\(vaultID.canonicalCloudString)/wrappers",
            method: "POST",
            body: try encoder.encode(TeamVaultWrapperGrantRequest(
                keyGeneration: keyGeneration,
                wrapper: wrapper
            )),
            headers: ["Idempotency-Key": idempotencyKey]
        )
        guard http.statusCode == 201 else {
            throw serviceError(status: http.statusCode, data: data)
        }
        guard Self.validTeamVaultWrapperGrantJSON(data),
              let response = try? decoder.decode(TeamVaultWrapperGrantResponse.self, from: data),
              response.granted,
              response.keyGeneration == keyGeneration,
              response.deviceID == wrapper.deviceID
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return .init(
            granted: true,
            keyGeneration: response.keyGeneration,
            deviceID: response.deviceID
        )
    }

    func sharedVault(
        endpoint: URL,
        teamID: UUID,
        vaultID: UUID
    ) async throws -> SelectiveRemoteCloudSharedVaultEnvelope {
        guard teamID.isSelectiveRemoteCloudUUID, vaultID.isSelectiveRemoteCloudUUID else {
            throw SelectiveRemoteCloudError.invalidRequest
        }
        let data = try await authorizedData(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/vaults/\(vaultID.canonicalCloudString)"
        )
        guard Self.validSharedVaultEnvelopeJSON(data),
              let result = try? decoder.decode(SelectiveRemoteCloudSharedVaultEnvelope.self, from: data),
              Self.validSharedVaultEnvelope(result, teamID: teamID, vaultID: vaultID)
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result
    }

    func putSharedVault(
        endpoint: URL,
        teamID: UUID,
        vaultID: UUID,
        upload: SelectiveRemoteCloudTeamVaultUpload,
        idempotencyKey: String
    ) async throws -> SelectiveRemoteCloudTeamVaultWriteResult {
        let uploadIsValid = (try? Self.validUpload(upload, teamID: teamID, vaultID: vaultID)) == true
        guard teamID.isSelectiveRemoteCloudUUID,
              vaultID.isSelectiveRemoteCloudUUID,
              Self.validIdempotencyKey(idempotencyKey),
              uploadIsValid
        else { throw SelectiveRemoteCloudError.invalidRequest }
        let session = try sessionBinding(endpoint: endpoint)
        try await requireV1WriteFence(endpoint: endpoint, session: session)
        try checkSession(session)
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: "v1/teams/\(teamID.canonicalCloudString)/vaults/\(vaultID.canonicalCloudString)",
            method: "PUT",
            body: try encoder.encode(SelectiveRemoteV1WriteFrame(envelope: upload)),
            headers: ["Idempotency-Key": idempotencyKey, "X-Selective-V1-Write-Fence": "1"]
        )
        if http.statusCode == 426 || (http.statusCode == 400 && (try? decoder.decode(CloudServiceError.self, from: data).error) == "invalid_vault_envelope") {
            throw SelectiveRemoteCloudError.serviceError(426, "vault_client_upgrade_required")
        }
        guard http.statusCode == 200 || http.statusCode == 409,
              Self.validTeamVaultWriteJSON(data, conflict: http.statusCode == 409),
              let response = try? decoder.decode(TeamVaultWriteResponse.self, from: data),
              response.conflict == (http.statusCode == 409),
              response.revision >= 0,
              response.keyGeneration > 0,
              (response.conflict
                  ? response.rotationCompleted == nil
                  : response.revision > 0 && response.rotationCompleted != nil)
        else {
            if !(200..<300).contains(http.statusCode), http.statusCode != 409 {
                throw serviceError(status: http.statusCode, data: data)
            }
            throw SelectiveRemoteCloudError.invalidResponse
        }
        return .init(
            conflict: response.conflict,
            revision: response.revision,
            keyGeneration: response.keyGeneration,
            rotationCompleted: response.rotationCompleted
        )
    }

    func logout(endpoint: URL, session: SelectiveRemoteCloudSessionBinding? = nil) async throws {
        let epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        if let session {
            guard session.endpoint == endpoint, session.epoch == epoch else { throw CancellationError() }
        }
        let rawToken: String?
        do { rawToken = try tokenStore.token(for: endpoint) }
        catch {
            guard SelectiveRemotePublicationLifecycle.blockUnknownSession(endpoint: endpoint, expectedEpoch: epoch, knownToken: session?.token)
            else { throw CancellationError() }
            await cleanupWarning()
            await MainActor.run { SelectiveRemotePublicationPresentation.shared.clearInvalidSessions(endpoint: endpoint) }
            if let session { try? await revokeSessionToken(session.token, endpoint: endpoint) }
            throw SelectiveRemoteCloudError.logoutUnconfirmed
        }
        if let session, rawToken != session.token { throw CancellationError() }
        let removalError = try SelectiveRemotePublicationLifecycle.transitionForLogout(
            endpoint: endpoint, expectedEpoch: epoch, token: rawToken
        ) {
            guard try tokenStore.token(for: endpoint) == rawToken else { throw CancellationError() }
            try tokenStore.removeToken(for: endpoint)
        }
        if removalError != nil { await cleanupWarning() }
        await MainActor.run { SelectiveRemotePublicationPresentation.shared.clearInvalidSessions(endpoint: endpoint) }
        var logoutError: (any Error)?
        if let token = rawToken, (32...256).contains(token.count) {
            do {
                try await revokeSessionToken(token, endpoint: endpoint)
            } catch {
                logoutError = error
            }
        }
        if removalError != nil || logoutError != nil {
            if removalError == nil { await cleanupWarning() }
            throw SelectiveRemoteCloudError.logoutUnconfirmed
        }
    }

    private func revokeSessionToken(_ token: String, endpoint: URL) async throws {
        var request = JSONRequest(url: endpoint.appending(path: "v1/auth/logout"), method: "POST", body: nil).value
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await dataLoader(request)
        let http = try httpResponse(response)
        guard http.statusCode == 204 || http.statusCode == 401 else {
            throw serviceError(status: http.statusCode, data: data)
        }
    }

    private func authorizedData(
        endpoint: URL,
        path: String,
        queryItems: [URLQueryItem] = [],
        session: SelectiveRemoteCloudSessionBinding? = nil
    ) async throws -> Data {
        let (data, http) = try await authorizedResponse(
            endpoint: endpoint,
            path: path,
            queryItems: queryItems,
            session: session
        )
        guard (200..<300).contains(http.statusCode) else {
            throw serviceError(status: http.statusCode, data: data)
        }
        return data
    }

    func authorizedResponse(
        endpoint: URL,
        path: String,
        method: String = "GET",
        body: Data? = nil,
        headers: [String: String] = [:],
        queryItems: [URLQueryItem] = [],
        session: SelectiveRemoteCloudSessionBinding? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let token: String
        let boundEpoch: UUID?
        let startingEpoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        if let session {
            guard session.endpoint == endpoint else { throw CancellationError() }
            try checkSession(session)
            token = session.token
            boundEpoch = session.epoch
        } else if let boundPublicationSession {
            let authorization = try boundPublicationSession.requestAuthorization(endpoint: endpoint)
            token = authorization.token
            boundEpoch = authorization.epoch
        } else {
            guard let stored = try storedToken(for: endpoint) else { throw SelectiveRemoteCloudError.authenticationRequired }
            guard SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == startingEpoch else { throw CancellationError() }
            token = stored
            boundEpoch = nil
        }
        var components = URLComponents(url: endpoint.appending(path: path), resolvingAgainstBaseURL: false)
        components?.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let requestURL = components?.url else { throw SelectiveRemoteCloudError.invalidRequest }
        var request = JSONRequest(
            url: requestURL,
            method: method,
            body: body
        ).value
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let requestEpoch = boundEpoch ?? startingEpoch
        let retirement = try publicationRetirementSession(endpoint: endpoint, token: token)?.retirementSnapshot()
        let (data, response) = try await dataLoader(request)
        let http = try httpResponse(response)
        var validationError: (any Error)?
        do {
            if let session { try checkSession(session) }
            else if let boundPublicationSession { try boundPublicationSession.check() }
            else { guard SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == requestEpoch,
                         try storedToken(for: endpoint) == token else { throw CancellationError() } }
        } catch is CancellationError { throw CancellationError() }
        catch {
            guard http.statusCode == 401 else { throw error }
            validationError = error
        }
        if http.statusCode == 401 {
            var removalError: (any Error)? = validationError
            try SelectiveRemotePublicationLifecycle.loseAuthentication(endpoint: endpoint, expectedEpoch: requestEpoch, token: token) {
                do {
                    guard try tokenStore.token(for: endpoint) == token else { throw CancellationError() }
                    try tokenStore.removeToken(for: endpoint)
                    removalError = nil
                } catch is CancellationError { throw CancellationError() }
                catch { removalError = error }
            }
            if removalError != nil { await cleanupWarning() }
            await sessionLost(.init(endpoint: endpoint, epoch: requestEpoch))
            if let retirement {
                // Payload deletion precedes protected receipt writes; retirement attempts every captured owner.
                try? retirement.prepareAuthenticationLossRetirement()
                try? await retirePublications(session: retirement, selection: .all)
            }
            await MainActor.run { SelectiveRemotePublicationPresentation.shared.clearInvalidSessions(endpoint: endpoint) }
            throw removalError == nil ? SelectiveRemoteCloudError.authenticationRequired : .logoutUnconfirmed
        }
        return (data, http)
    }

    private static func validSharedVault(_ value: SelectiveRemoteCloudSharedVault, teamID: UUID) -> Bool {
        value.id.isSelectiveRemoteCloudUUID
            && value.teamID == teamID
            && !value.name.isEmpty
            && value.name.count <= 120
            && value.revision >= 0
            && value.keyGeneration > 0
            && !value.createdAt.isEmpty
            && !value.updatedAt.isEmpty
    }

    private static func exactKeys(_ value: Any?, expected: Set<String>) -> Bool {
        guard let object = value as? [String: Any] else { return false }
        return Set(object.keys) == expected
    }

    private static func validUser(_ user: SelectiveRemoteCloudUser) -> Bool {
        user.id.isSelectiveRemoteCloudUUID
            && !user.email.isEmpty
            && user.email.count <= 254
            && !user.username.isEmpty
            && user.username.count <= 32
            && !user.displayName.isEmpty
            && user.displayName.count <= 120
    }

    private static func validUserObject(_ value: Any?) -> Bool {
        guard exactKeys(
            value,
            expected: ["id", "email", "username", "displayName", "createdAt"]
        ), let createdAt = (value as? [String: Any])?["createdAt"] as? String
        else { return false }
        return !createdAt.isEmpty && createdAt.count <= 64
    }

    private static func currentUserDeviceID(_ data: Data) -> UUID? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        guard exactKeys(object, expected: ["id", "email", "username", "displayName", "deviceID"]),
              let device = (object as? [String: Any])?["deviceID"] as? String,
              let deviceID = UUID(uuidString: device), deviceID.isSelectiveRemoteCloudUUID
        else { return nil }
        return deviceID
    }

    private static func validLoginJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["token", "user", "deviceID"]),
              let user = (object as? [String: Any])?["user"]
        else { return false }
        return validUserObject(user)
    }

    private static func validSharedVaultsJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["vaults"]),
              let vaults = (object as? [String: Any])?["vaults"] as? [Any]
        else { return false }
        let keys: Set<String> = [
            "id", "teamID", "name", "revision", "keyGeneration", "rotationRequired",
            "createdAt", "updatedAt"
        ]
        return vaults.allSatisfy { exactKeys($0, expected: keys) }
    }

    private static func validTeamsJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["teams"]),
              let teams = (object as? [String: Any])?["teams"] as? [Any]
        else { return false }
        let keys: Set<String> = [
            "id", "name", "membershipID", "role", "membershipEpoch",
            "createdAt", "updatedAt"
        ]
        return teams.allSatisfy { exactKeys($0, expected: keys) }
    }

    private static func validTeam(_ team: SelectiveRemoteCloudTeam) -> Bool {
        team.id.isSelectiveRemoteCloudUUID
            && team.membershipID.isSelectiveRemoteCloudUUID
            && team.membershipEpoch > 0
            && !team.name.isEmpty
            && team.name.count <= 120
            && !team.createdAt.isEmpty
            && !team.updatedAt.isEmpty
    }

    private static func validSingleTeamJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["team"]),
              let team = (object as? [String: Any])?["team"]
        else { return false }
        return exactKeys(team, expected: [
            "id", "name", "membershipID", "role", "membershipEpoch", "createdAt", "updatedAt"
        ])
    }

    private static func validTeamMember(_ member: SelectiveRemoteCloudTeamMember) -> Bool {
        member.id.isSelectiveRemoteCloudUUID
            && member.userID.isSelectiveRemoteCloudUUID
            && !member.username.isEmpty && member.username.count <= 32
            && !member.displayName.isEmpty && member.displayName.count <= 120
            && member.epoch > 0 && !member.joinedAt.isEmpty
    }

    private static func validTeamMembersJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["members"]),
              let members = (object as? [String: Any])?["members"] as? [Any]
        else { return false }
        return members.allSatisfy { exactKeys($0, expected: [
            "id", "userID", "username", "displayName", "role", "epoch", "joinedAt"
        ]) }
    }

    private static func validTeamMemberPageJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["members", "nextCursor", "total"]),
              let members = (object as? [String: Any])?["members"] as? [Any]
        else { return false }
        return members.allSatisfy { exactKeys($0, expected: [
            "id", "userID", "username", "displayName", "role", "epoch", "joinedAt"
        ]) }
    }

    private static func validTeamInvitationJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["invitation"]),
              let invitation = (object as? [String: Any])?["invitation"]
        else { return false }
        return exactKeys(invitation, expected: [
            "id", "teamID", "teamName", "type", "targetUsername", "role", "status",
            "createdAt", "expiresAt", "acceptanceURL"
        ])
    }

    private static func validTeamInvitation(
        _ invitation: SelectiveRemoteCloudTeamInvitation,
        teamID: UUID,
        endpoint: URL
    ) -> Bool {
        guard invitation.id.isSelectiveRemoteCloudUUID
            && invitation.teamID == teamID
            && invitation.role != .owner
            && invitation.status == "pending"
            && !invitation.createdAt.isEmpty
            && !invitation.expiresAt.isEmpty
            && invitation.teamName.map({ !$0.isEmpty && $0.count <= 120 }) ?? true
        else { return false }
        switch invitation.type {
        case .username:
            guard let username = invitation.targetUsername,
                  username.range(
                    of: #"^[a-z0-9][a-z0-9._-]{1,30}[a-z0-9]$"#,
                    options: .regularExpression
                  ) != nil,
                  invitation.acceptanceURL == nil
            else { return false }
        case .email:
            guard invitation.targetUsername == nil, invitation.acceptanceURL == nil else { return false }
        case .link:
            guard invitation.targetUsername == nil else { return false }
            if let value = invitation.acceptanceURL {
                guard let url = URL(string: value),
                      url.scheme == endpoint.scheme,
                      url.host == endpoint.host,
                      url.port == endpoint.port,
                      url.user == nil,
                      url.password == nil,
                      url.path == "/",
                      url.query == nil,
                      url.fragment?.range(
                        of: #"^accept-team-invitation\?token=[A-Za-z0-9_-]{43}$"#,
                        options: .regularExpression
                      ) != nil
                else { return false }
            }
        }
        return true
    }

    private static func decodeTeamInvitations(
        _ data: Data,
        expectedTeamID: UUID?,
        endpoint: URL
    ) throws -> [SelectiveRemoteCloudTeamInvitation] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["invitations"]),
              let invitations = (object as? [String: Any])?["invitations"] as? [Any],
              invitations.allSatisfy({ value in
                  exactKeys(value, expected: [
                    "id", "teamID", "teamName", "type", "targetUsername", "role", "status",
                    "createdAt", "expiresAt", "acceptanceURL"
                  ])
              }),
              let result = try? JSONDecoder().decode(TeamInvitationsResponse.self, from: data),
              result.invitations.count <= 10_000,
              Set(result.invitations.map(\.id)).count == result.invitations.count,
              result.invitations.allSatisfy({ invitation in
                  (expectedTeamID == nil || invitation.teamID == expectedTeamID)
                      && validTeamInvitation(invitation, teamID: invitation.teamID, endpoint: endpoint)
              })
        else { throw SelectiveRemoteCloudError.invalidResponse }
        return result.invitations
    }

    private static func validTeamInvitationAcceptanceJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["membership"]),
              let membership = (object as? [String: Any])?["membership"]
        else { return false }
        return exactKeys(membership, expected: [
            "id", "userID", "username", "displayName", "role", "epoch", "joinedAt"
        ])
    }

    private static func validTeamInvitationCancellationJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return exactKeys(object, expected: ["cancelled"])
            && (object as? [String: Any])?["cancelled"] as? Bool == true
    }

    private static func validSingleSharedVaultJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["vault"]),
              let vault = (object as? [String: Any])?["vault"]
        else { return false }
        return exactKeys(vault, expected: [
            "id", "teamID", "name", "revision", "keyGeneration", "rotationRequired",
            "createdAt", "updatedAt"
        ])
    }

    private static func idempotencyKey(_ scope: String) -> String {
        "macos:\(scope):\(UUID().uuidString.lowercased())"
    }

    private static func validTeamKeyDevicesJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              exactKeys(object, expected: ["devices"]),
              let devices = (object as? [String: Any])?["devices"] as? [Any]
        else { return false }
        let keys: Set<String> = [
            "membershipID", "membershipEpoch", "deviceID", "publicKeyAlgorithm",
            "publicKey", "hasWrapper"
        ]
        return devices.allSatisfy { exactKeys($0, expected: keys) }
    }

    private static func validTeamVaultWrapperGrantJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return exactKeys(object, expected: ["granted", "keyGeneration", "deviceID"])
    }

    private static func validSharedVaultEnvelopeJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return exactKeys(object, expected: [
            "id", "teamID", "name", "revision", "keyGeneration", "rotationRequired",
            "envelopeVersion", "ciphertext", "nonce", "authTag", "contentHash", "wrapper",
            "createdAt", "updatedAt"
        ])
    }

    private static func validTeamVaultWriteJSON(_ data: Data, conflict: Bool) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return exactKeys(
            object,
            expected: conflict
                ? ["conflict", "revision", "keyGeneration"]
                : ["conflict", "revision", "keyGeneration", "rotationCompleted"]
        )
    }

    private static func validSharedVaultEnvelope(
        _ value: SelectiveRemoteCloudSharedVaultEnvelope,
        teamID: UUID,
        vaultID: UUID
    ) -> Bool {
        let summary = SelectiveRemoteCloudSharedVault(
            id: value.id,
            teamID: value.teamID,
            name: value.name,
            revision: value.revision,
            keyGeneration: value.keyGeneration,
            rotationRequired: value.rotationRequired,
            createdAt: value.createdAt,
            updatedAt: value.updatedAt
        )
        guard value.id == vaultID, validSharedVault(summary, teamID: teamID) else { return false }
        if value.revision == 0 {
            return value.envelopeVersion == nil
                && value.ciphertext == nil
                && value.nonce == nil
                && value.authTag == nil
                && value.contentHash == nil
                && value.wrapper == nil
        }
        return (try? value.payloadEnvelope) != nil
    }

    private static func validIdempotencyKey(_ value: String) -> Bool {
        (16...128).contains(value.count)
            && value.range(of: "^[A-Za-z0-9._:-]+$", options: .regularExpression) != nil
    }

    private static func validWrapper(
        _ wrapper: SelectiveRemoteTeamVaultKeyWrapper,
        teamID: UUID,
        vaultID: UUID,
        keyGeneration: Int
    ) throws -> Bool {
        let context = try SelectiveRemoteTeamWrapperContext(
            teamID: teamID,
            vaultID: vaultID,
            keyGeneration: keyGeneration,
            membershipID: wrapper.membershipID,
            membershipEpoch: wrapper.membershipEpoch,
            deviceID: wrapper.deviceID
        )
        return wrapper.contextHash == SelectiveRemoteTeamVaultCrypto.wrapperContextHash(context)
    }

    private static func validUpload(
        _ upload: SelectiveRemoteCloudTeamVaultUpload,
        teamID: UUID,
        vaultID: UUID
    ) throws -> Bool {
        guard let wrappers = upload.wrappers else { return true }
        guard !wrappers.isEmpty,
              wrappers.count <= 1_024,
              Set(wrappers.map(\.deviceID)).count == wrappers.count
        else { return false }
        return try wrappers.allSatisfy {
            try validWrapper(
                $0,
                teamID: teamID,
                vaultID: vaultID,
                keyGeneration: upload.envelope.keyGeneration
            )
        }
    }

    private nonisolated func storedToken(for endpoint: URL) throws -> String? {
        if tokenStore is SelectiveRemoteCloudKeychainTokenStore { try NativeCloudWorkspace.checkCloudEndpoint(endpoint) }
        guard let token = try tokenStore.token(for: endpoint) else { return nil }
        guard (32...256).contains(token.count),
              !SelectiveRemotePublicationLifecycle.isRetiredToken(endpoint: endpoint, token: token) else {
            return nil
        }
        return token
    }

    private func httpResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else {
            throw SelectiveRemoteCloudError.invalidResponse
        }
        return response
    }

    private func serviceError(status: Int, data: Data) -> SelectiveRemoteCloudError {
        let service = try? decoder.decode(CloudServiceError.self, from: data)
        return .serviceError(status, service?.error)
    }
}

private final class SelectiveRemoteCloudTransport: NSObject, URLSessionTaskDelegate {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: SelectiveRemoteCloudTransport(), delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct JSONRequest {
    var value: URLRequest

    init(url: URL, method: String, body: Data?) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("SelectiveRemote/\(AppBuildInfo.version)", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        value = request
    }
}

private struct LoginRequest: Encodable {
    var email: String
    var password: String
    var device: SelectiveRemoteCloudDeviceRegistration
}

private struct RegistrationRequest: Encodable {
    var email: String
    var password: String
    var username: String
    var displayName: String
    var device: SelectiveRemoteCloudDeviceRegistration
}

private struct RegistrationResponse: Decodable {
    var verificationRequired: Bool
}

private struct UsernameAvailabilityResponse: Decodable {
    var username: String
    var available: Bool
}

private struct LoginResponse: Decodable {
    var token: String
    var user: SelectiveRemoteCloudUser
    var deviceID: UUID
}

private struct TeamsResponse: Decodable {
    var teams: [SelectiveRemoteCloudTeam]
}

private struct TeamResponse: Decodable {
    var team: SelectiveRemoteCloudTeam
}

private struct TeamMembersResponse: Decodable {
    var members: [SelectiveRemoteCloudTeamMember]
}

private struct TeamMemberPageResponse: Decodable {
    var members: [SelectiveRemoteCloudTeamMember]
    var nextCursor: UUID?
    var total: Int
}

private struct TeamInvitationResponse: Decodable {
    var invitation: SelectiveRemoteCloudTeamInvitation
}

private struct TeamInvitationsResponse: Decodable {
    var invitations: [SelectiveRemoteCloudTeamInvitation]
}

private struct TeamInvitationAcceptanceResponse: Decodable {
    var membership: SelectiveRemoteCloudTeamMember
}

private struct TeamInvitationCancellationResponse: Decodable {
    var cancelled: Bool
}

private struct SharedVaultResponse: Decodable {
    var vault: SelectiveRemoteCloudSharedVault
}

private struct TeamNameRequest: Encodable {
    var name: String
}

private struct TeamInvitationRequest: Encodable {
    var username: String?
    var email: String?
    var type: String?
    var role: SelectiveRemoteCloudTeamRole
}

private struct TeamInvitationAcceptanceRequest: Encodable {
    var invitationID: UUID
}

private struct SharedVaultsResponse: Decodable {
    var vaults: [SelectiveRemoteCloudSharedVault]
}

private struct TeamKeyDevicesResponse: Decodable {
    var devices: [SelectiveRemoteCloudTeamKeyDevice]
}

private struct TeamVaultWrapperGrantRequest: Encodable {
    var keyGeneration: Int
    var wrapper: SelectiveRemoteTeamVaultKeyWrapper
}

private struct TeamVaultWrapperGrantResponse: Decodable {
    var granted: Bool
    var keyGeneration: Int
    var deviceID: UUID
}

private struct TeamVaultWriteResponse: Decodable {
    var conflict: Bool
    var revision: Int
    var keyGeneration: Int
    var rotationCompleted: Bool?
}

private struct CloudServiceError: Decodable {
    var error: String
}
