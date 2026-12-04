import Foundation
import LocalAuthentication
import Security


private final class TouchIDResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var succeeded = false
    private var error: Error?

    func complete(success: Bool, error: Error?) {
        lock.lock()
        succeeded = success
        self.error = error
        finished = true
        lock.unlock()
    }

    func snapshot() -> (finished: Bool, succeeded: Bool, error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (finished, succeeded, error)
    }
}

enum KeychainError: LocalizedError {
    case unexpectedStatus(OSStatus)
    case invalidData
    case unifiedVaultDisappeared
    case concurrentVaultWrite
    case vaultLockUnavailable
    case touchIDUnavailable(String)
    case biometricAuthenticationFailed(String)
    case recoveryFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unexpectedStatus(status):
            let message = SecCopyErrorMessageString(status, nil).map { $0 as String }
                ?? UpdateLocalization.text(ru: "неизвестная ошибка", en: "unknown error")
            if status == errSecMissingEntitlement {
                return UpdateLocalization.text(
                    ru: "Keychain не разрешил доступ к старой записи (-34018). Нажмите «Восстановить доступ» рядом с SSH-паролем и сохраните пароль заново.",
                    en: "Keychain denied access to the old item (-34018). Select Restore Access next to the SSH password and save the password again."
                )
            }
            return UpdateLocalization.text(
                ru: "Ошибка Keychain: \(message) (\(status))",
                en: "Keychain error: \(message) (\(status))"
            )
        case .invalidData:
            return UpdateLocalization.text(ru: "Keychain вернул некорректные данные", en: "Keychain returned invalid data")
        case .unifiedVaultDisappeared:
            return UpdateLocalization.text(
                ru: "Запись Keychain была удалена или изменена другим экземпляром. Данные не перезаписаны; перезапустите приложение и проверьте доступ.",
                en: "The Keychain item was removed or changed by another instance. Data was not overwritten; restart the app and check access."
            )
        case .concurrentVaultWrite:
            return UpdateLocalization.text(
                ru: "Другая копия приложения сейчас изменяет Keychain. Повторите операцию.",
                en: "Another app instance is modifying the Keychain. Retry the operation."
            )
        case .vaultLockUnavailable:
            return UpdateLocalization.text(
                ru: "Не удалось безопасно заблокировать хранилище Keychain. Данные не изменены.",
                en: "The Keychain store could not be locked safely. No data was changed."
            )
        case let .touchIDUnavailable(message):
            return message
        case let .biometricAuthenticationFailed(message):
            return message
        case let .recoveryFailed(message):
            return message
        }
    }

    var needsCredentialRepair: Bool {
        if case let .unexpectedStatus(status) = self {
            return status == errSecMissingEntitlement || status == errSecAuthFailed
        }
        return false
    }
}

enum KeychainCredentialKind: String, CaseIterable, Sendable {
    case rdp
    case gateway
    case ssh
    case forwarding
    case sshKeyAuthorization
    case proxy

    func account(profileID: UUID) -> String {
        switch self {
        case .rdp:
            profileID.uuidString
        case .gateway:
            "\(profileID.uuidString).gateway"
        case .ssh:
            "\(profileID.uuidString).ssh"
        case .forwarding:
            "\(profileID.uuidString).forwarding"
        case .sshKeyAuthorization:
            "\(profileID.uuidString).ssh-key-authorization"
        case .proxy:
            "\(profileID.uuidString).proxy"
        }
    }
}

enum KeychainService {
    // Keep the original service only for legacy reads. 0.20.3 moves SSH
    // credentials to a fresh namespace so an inaccessible ACL created by an
    // older/ad-hoc-signed build can never block replacing the password.
    static let legacyService = "local.selectiveremote.credentials"
    static let service = "local.selectiveremote.credentials.v2"

    private static let sshPasswordTouchIDDefaultsKey = NativeStorageMigration.newKey(for: "SelectiveRemote.sshPasswordUserPresenceProfiles.v1")!
    private static let forwardingPasswordTouchIDDefaultsKey = NativeStorageMigration.newKey(for: "SelectiveRemote.forwardingPasswordUserPresenceIDs.v1")!

    static var touchIDAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            && context.biometryType == .touchID
    }

    static func credentialReference(
        profileID: UUID,
        kind: KeychainCredentialKind
    ) -> KeychainCredentialReference {
        KeychainCredentialReference(
            service: credentialService(for: kind),
            account: kind.account(profileID: profileID),
            kind: kind
        )
    }

    private static func credentialService(for kind: KeychainCredentialKind) -> String {
        switch kind {
        case .ssh, .forwarding, .sshKeyAuthorization, .proxy:
            return service
        case .rdp, .gateway:
            return legacyService
        }
    }

    static func requiresTouchID(reference: KeychainCredentialReference) -> Bool {
        guard let kind = reference.kind else { return false }
        let defaultsKey: String
        let suffix: String
        switch kind {
        case .ssh:
            defaultsKey = sshPasswordTouchIDDefaultsKey
            suffix = ".ssh"
        case .forwarding:
            defaultsKey = forwardingPasswordTouchIDDefaultsKey
            suffix = ".forwarding"
        default:
            return false
        }
        guard reference.account.hasSuffix(suffix) else { return false }
        let profile = String(reference.account.dropLast(suffix.count))
        return Set(NativeCloudWorkspace.current.defaults.stringArray(forKey: defaultsKey) ?? []).contains(profile)
    }

    static func authenticateTouchID(reason: String) throws {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        var availabilityError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &availabilityError),
              context.biometryType == .touchID else {
            throw KeychainError.touchIDUnavailable(
                availabilityError?.localizedDescription
                    ?? UpdateLocalization.text(
                        ru: "Touch ID недоступен. Добавьте отпечаток в настройках macOS.",
                        en: "Touch ID is unavailable. Add a fingerprint in macOS settings."
                    )
            )
        }

        let semaphore = DispatchSemaphore(value: 0)
        let result = TouchIDResultBox()
        context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: reason
        ) { success, error in
            result.complete(success: success, error: error)
            semaphore.signal()
        }

        if Thread.isMainThread {
            while !result.snapshot().finished {
                _ = RunLoop.current.run(
                    mode: .default,
                    before: Date(timeIntervalSinceNow: 0.05)
                )
            }
        } else {
            semaphore.wait()
        }

        let outcome = result.snapshot()
        guard outcome.succeeded else {
            let message = (outcome.error as? LAError).map { error -> String in
                switch error.code {
                case .userCancel, .appCancel, .systemCancel:
                    return UpdateLocalization.text(
                        ru: "Touch ID отменён. SSH-пароль не был передан.",
                        en: "Touch ID was cancelled. The SSH password was not shared."
                    )
                case .biometryLockout:
                    return UpdateLocalization.text(
                        ru: "Touch ID временно заблокирован после нескольких неудачных попыток. Разблокируйте Touch ID в macOS и повторите.",
                        en: "Touch ID is temporarily locked after several failed attempts. Unlock Touch ID in macOS and try again."
                    )
                default:
                    return error.localizedDescription
                }
            } ?? outcome.error?.localizedDescription ?? UpdateLocalization.text(
                ru: "Touch ID не подтвердил доступ.",
                en: "Touch ID did not confirm access."
            )
            throw KeychainError.biometricAuthenticationFailed(message)
        }
    }

    static func revealPassword(
        profileID: UUID,
        kind: KeychainCredentialKind,
        reason: String
    ) async throws -> String? {
        try await authenticateDeviceOwner(reason: reason)
        return try readPassword(profileID: profileID, kind: kind)
    }

    static func authenticateDeviceOwner(reason: String) async throws {
        let context = LAContext()
        context.localizedCancelTitle = UpdateLocalization.text(ru: "Отмена", en: "Cancel")
        var availabilityError: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthentication,
            error: &availabilityError
        ) else {
            throw KeychainError.touchIDUnavailable(
                availabilityError?.localizedDescription
                    ?? UpdateLocalization.text(
                        ru: "Системная аутентификация macOS недоступна.",
                        en: "macOS system authentication is unavailable."
                    )
            )
        }

        do {
            let succeeded = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            )
            guard succeeded else {
                throw KeychainError.biometricAuthenticationFailed(
                    UpdateLocalization.text(
                        ru: "Системная аутентификация не подтверждена. Пароль не раскрыт.",
                        en: "System authentication was not confirmed. The password was not revealed."
                    )
                )
            }
        } catch let error as LAError {
            let message: String
            switch error.code {
            case .userCancel, .appCancel, .systemCancel:
                message = UpdateLocalization.text(
                    ru: "Системная аутентификация отменена. Пароль не раскрыт.",
                    en: "System authentication was cancelled. The password was not revealed."
                )
            case .biometryLockout:
                message = UpdateLocalization.text(
                    ru: "Touch ID временно заблокирован. Используйте пароль macOS или повторите позже.",
                    en: "Touch ID is temporarily locked. Use your macOS password or try again later."
                )
            default:
                message = error.localizedDescription
            }
            throw KeychainError.biometricAuthenticationFailed(message)
        }

    }

    static func passwordExists(reference: KeychainCredentialReference) -> Bool {
        // An unavailable Keychain is not evidence that a protected secret is
        // absent. Security-sensitive callers use the throwing variant below.
        (try? passwordExistsVerified(reference: reference)) ?? true
    }

    static func passwordExistsVerified(reference: KeychainCredentialReference) throws -> Bool {
        try UnifiedCredentialVault.shared.withExclusiveAccess {
            try passwordExistsVerifiedLocked(reference: reference)
        }
    }

    private static func passwordExistsVerifiedLocked(reference: KeychainCredentialReference) throws -> Bool {
        if try UnifiedCredentialVault.shared.contains(reference: reference) { return true }
        guard UnifiedCredentialVault.shared.allowsLegacyKeychainFallback else { return false }
        if try UnifiedCredentialVault.shared.isLegacySuppressed(reference: reference) { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: reference.service,
            kSecAttrAccount as String: reference.account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }

    static func readPassword(
        reference: KeychainCredentialReference,
        authenticationPrompt: String? = nil
    ) throws -> String? {
        try UnifiedCredentialVault.shared.withExclusiveAccess {
            try readPasswordLocked(reference: reference, authenticationPrompt: authenticationPrompt)
        }
    }

    private static func readPasswordLocked(
        reference: KeychainCredentialReference,
        authenticationPrompt: String?
    ) throws -> String? {
        if let value = try UnifiedCredentialVault.shared.read(reference: reference) {
            return value
        }
        guard UnifiedCredentialVault.shared.allowsLegacyKeychainFallback else { return nil }
        if try UnifiedCredentialVault.shared.isLegacySuppressed(reference: reference) {
            return nil
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: reference.service,
            kSecAttrAccount as String: reference.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var authenticationContext: LAContext?
        if let authenticationPrompt, !authenticationPrompt.isEmpty {
            let context = LAContext()
            context.localizedReason = authenticationPrompt
            authenticationContext = context
            query[kSecUseAuthenticationContext as String] = context
        }
        _ = authenticationContext
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidData
        }
        // Lazy migration: once a legacy record has been authorized, future
        // sessions and future app builds use the single unified vault item.
        try UnifiedCredentialVault.shared.save(value, reference: reference)
        return value
    }

    static func readPassword(
        profileID: UUID,
        kind: KeychainCredentialKind = .rdp,
        authenticationPrompt: String? = nil
    ) throws -> String? {
        let primary = credentialReference(profileID: profileID, kind: kind)
        if let value = try readPassword(reference: primary, authenticationPrompt: authenticationPrompt) {
            return value
        }
        // Best-effort compatibility with 0.20.2 and older. An inaccessible legacy
        // ACL is treated as stale rather than preventing the user from saving a
        // fresh credential in the v2 namespace.
        guard UnifiedCredentialVault.shared.allowsLegacyKeychainFallback,
              kind == .ssh || kind == .forwarding else { return nil }
        let legacy = KeychainCredentialReference(
            service: legacyService,
            account: kind.account(profileID: profileID),
            kind: kind
        )
        do {
            return try readPassword(reference: legacy, authenticationPrompt: authenticationPrompt)
        } catch let error as KeychainError where error.needsCredentialRepair {
            return nil
        }
    }

    static func savePassword(
        _ password: String,
        profileID: UUID,
        kind: KeychainCredentialKind = .rdp,
        requiresUserPresence: Bool = false
    ) throws {
        if requiresUserPresence && !touchIDAvailable {
            throw KeychainError.touchIDUnavailable(
                UpdateLocalization.text(
                    ru: "Touch ID недоступен. Добавьте отпечаток в настройках macOS или отключите защиту Touch ID для этого секрета.",
                    en: "Touch ID is unavailable. Add a fingerprint in macOS settings or turn off Touch ID protection for this secret."
                )
            )
        }
        let reference = credentialReference(profileID: profileID, kind: kind)
        try UnifiedCredentialVault.shared.save(password, reference: reference)
        notifyPersonalVaultPasswordChange(profileID: profileID, kind: kind)
    }

    static func savePasswords(_ credentials: [SelectiveRemotePersonalVaultCredentialInput]) throws {
        try UnifiedCredentialVault.shared.save(credentials.map {
            (
                reference: credentialReference(profileID: $0.sourceID, kind: $0.kind),
                secret: $0.secret
            )
        })
    }

    static func applySyncedPasswords(
        _ credentials: [SelectiveRemotePersonalVaultCredentialInput],
        tombstones: Set<UUID>, sourceIDs: [UUID]
    ) throws {
        var deletions: [KeychainCredentialReference] = []
        for sourceID in Set(sourceIDs) {
            for kind in KeychainCredentialKind.allCases where kind != .sshKeyAuthorization {
                let id = SelectiveRemotePersonalVaultExporter.derivedID(
                    sourceID: sourceID, discriminator: "credential:\(kind.rawValue)"
                )
                guard tombstones.contains(id) else { continue }
                deletions.append(credentialReference(profileID: sourceID, kind: kind))
                if UnifiedCredentialVault.shared.allowsLegacyKeychainFallback, kind == .ssh || kind == .forwarding {
                    deletions.append(.init(service: legacyService, account: kind.account(profileID: sourceID), kind: kind))
                }
            }
        }
        guard !credentials.isEmpty || !deletions.isEmpty else { return }
        try UnifiedCredentialVault.shared.save(credentials.map {
            (reference: credentialReference(profileID: $0.sourceID, kind: $0.kind), secret: $0.secret)
        }, removing: deletions)
    }

    static var unifiedVaultEntryCount: Int {
        UnifiedCredentialVault.shared.entryCount
    }

    static func unlockUnifiedCredentialVault() throws {
        try UnifiedCredentialVault.shared.unlock()
    }

    @discardableResult
    static func migrateCredentialsToUnifiedVault() throws -> CredentialVaultMigrationReport {
        try UnifiedCredentialVault.shared.importLegacyItems(
            services: [service, legacyService]
        )
    }

    static func authorizeSSHKeyUse(profileID: UUID, reason: String) throws {
        try authenticateTouchID(reason: reason)
    }

    static func setSSHKeyUseProtection(profileID: UUID, enabled: Bool) throws {
        if enabled && !touchIDAvailable {
            throw KeychainError.touchIDUnavailable(
                UpdateLocalization.text(
                    ru: "Touch ID недоступен. Добавьте отпечаток в настройках macOS.",
                    en: "Touch ID is unavailable. Add a fingerprint in macOS settings."
                )
            )
        }
        // Preference is persisted by AppModel. No synthetic Keychain marker is
        // needed; the biometric gate is performed directly before key use.
        try? deletePassword(profileID: profileID, kind: .sshKeyAuthorization)
    }

    static func deletePassword(
        profileID: UUID,
        kind: KeychainCredentialKind = .rdp
    ) throws {
        let reference = credentialReference(profileID: profileID, kind: kind)
        try UnifiedCredentialVault.shared.delete(reference: reference)

        // SSH and Forwarding used the pre-v2 Keychain service in older builds.
        // Tombstone the legacy namespace as well so an explicit Delete cannot
        // accidentally resurrect an old per-profile password through fallback.
        if UnifiedCredentialVault.shared.allowsLegacyKeychainFallback, kind == .ssh || kind == .forwarding {
            let legacy = KeychainCredentialReference(
                service: legacyService,
                account: kind.account(profileID: profileID),
                kind: kind
            )
            try UnifiedCredentialVault.shared.delete(reference: legacy)
        }
        notifyPersonalVaultPasswordChange(profileID: profileID, kind: kind)
    }

    private static func notifyPersonalVaultPasswordChange(profileID: UUID, kind: KeychainCredentialKind) {
        guard kind != .sshKeyAuthorization else { return }
        let id = SelectiveRemotePersonalVaultExporter.derivedID(
            sourceID: profileID, discriminator: "credential:\(kind.rawValue)"
        )
        NotificationCenter.default.post(name: .selectiveRemoteLocalPasswordChanged, object: id)
    }

    /// Recovery for a legacy login-keychain ACL that the current build can no
    /// longer access (for example after an ad-hoc signature changed and the
    /// user accidentally chose an incorrect permanent authorization).
    ///
    /// The caller must ask the user to save the SSH password again. Legacy
    /// items remain intact for older versions, and failure must be reported.
    static func repairPasswordAccess(
        profileID: UUID,
        kind: KeychainCredentialKind
    ) throws {
        // 0.20.3 no longer has to delete an inaccessible legacy ACL. A fresh
        // namespace is used for SSH/Forwarding, so recovery simply clears the
        // current app-owned record and leaves any unreadable legacy record
        // orphaned and harmless.
        try deletePassword(profileID: profileID, kind: kind)
    }

    static func deleteAllPasswords(profileID: UUID) throws {
        try deletePassword(profileID: profileID, kind: .rdp)
        try deletePassword(profileID: profileID, kind: .gateway)
        try deletePassword(profileID: profileID, kind: .ssh)
        try deletePassword(profileID: profileID, kind: .sshKeyAuthorization)
        try deletePassword(profileID: profileID, kind: .proxy)
    }
}

struct KeychainCredentialReference: Equatable, Sendable {
    let service: String
    let account: String
    let kind: KeychainCredentialKind?

    init(service: String, account: String, kind: KeychainCredentialKind? = nil) {
        self.service = service
        self.account = account
        self.kind = kind
    }
}
