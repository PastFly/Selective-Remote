import Foundation
import Security

struct SelectiveRemoteCloudSecureEnvelope: Codable, Equatable {
    var sessionToken: String?
    var legacySessionRetired: Bool
    var teamDevicePrivateKeys: [String: Data]
    var personalVaultKeyMaterials: [String: Data]
    var deviceTrustRootKeys: [String: Data]
    var deviceTrustPins: [String: SelectiveRemoteDeviceTrustPin]
    var deviceTrustBootstrapBundles: [String: SelectiveRemoteDeviceTrustBootstrapBundle]
    var deviceTrustPendingRekeys: [String: Data]

    init(
        sessionToken: String? = nil,
        legacySessionRetired: Bool = false,
        teamDevicePrivateKeys: [String: Data] = [:],
        personalVaultKeyMaterials: [String: Data] = [:],
        deviceTrustRootKeys: [String: Data] = [:],
        deviceTrustPins: [String: SelectiveRemoteDeviceTrustPin] = [:],
        deviceTrustBootstrapBundles: [String: SelectiveRemoteDeviceTrustBootstrapBundle] = [:],
        deviceTrustPendingRekeys: [String: Data] = [:]
    ) {
        self.sessionToken = sessionToken
        self.legacySessionRetired = legacySessionRetired
        self.teamDevicePrivateKeys = teamDevicePrivateKeys
        self.personalVaultKeyMaterials = personalVaultKeyMaterials
        self.deviceTrustRootKeys = deviceTrustRootKeys
        self.deviceTrustPins = deviceTrustPins
        self.deviceTrustBootstrapBundles = deviceTrustBootstrapBundles
        self.deviceTrustPendingRekeys = deviceTrustPendingRekeys
    }

    var isEmpty: Bool {
        sessionToken == nil
            && !legacySessionRetired
            && teamDevicePrivateKeys.isEmpty
            && personalVaultKeyMaterials.isEmpty
            && deviceTrustRootKeys.isEmpty
            && deviceTrustPins.isEmpty
            && deviceTrustBootstrapBundles.isEmpty
            && deviceTrustPendingRekeys.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case sessionToken, legacySessionRetired, teamDevicePrivateKeys, personalVaultKeyMaterials
        case deviceTrustRootKeys, deviceTrustPins, deviceTrustBootstrapBundles
        case deviceTrustPendingRekeys
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sessionToken = try values.decodeIfPresent(String.self, forKey: .sessionToken)
        legacySessionRetired = try values.decodeIfPresent(Bool.self, forKey: .legacySessionRetired) ?? false
        teamDevicePrivateKeys = try values.decodeIfPresent(
            [String: Data].self,
            forKey: .teamDevicePrivateKeys
        ) ?? [:]
        personalVaultKeyMaterials = try values.decodeIfPresent(
            [String: Data].self,
            forKey: .personalVaultKeyMaterials
        ) ?? [:]
        deviceTrustRootKeys = try values.decodeIfPresent([String: Data].self,
            forKey: .deviceTrustRootKeys) ?? [:]
        deviceTrustPins = try values.decodeIfPresent([String: SelectiveRemoteDeviceTrustPin].self,
            forKey: .deviceTrustPins) ?? [:]
        deviceTrustBootstrapBundles = try values.decodeIfPresent(
            [String: SelectiveRemoteDeviceTrustBootstrapBundle].self,
            forKey: .deviceTrustBootstrapBundles) ?? [:]
        deviceTrustPendingRekeys = try values.decodeIfPresent([String: Data].self,
            forKey: .deviceTrustPendingRekeys) ?? [:]
    }
}

struct SelectiveRemoteCloudSecureEnvelopeStore: Sendable {
    static let legacyService = "local.selectiveremote.cloud.secure-envelope.v1"
    static let namespace = "cloud-secure-envelope.v1"
    private static let lock = NSLock()

    // Internal persistence seam; the default production initializer is unchanged.
    struct Storage: Sendable {
        let read: @Sendable (URL) throws -> SelectiveRemoteCloudSecureEnvelope?
        let write: @Sendable (SelectiveRemoteCloudSecureEnvelope, URL) throws -> Void
        let delete: @Sendable (URL) throws -> Void
    }
    private let storage: Storage?
    init() { storage = nil }
    init(storage: Storage) { self.storage = storage }

    func envelope(for endpoint: URL) throws -> SelectiveRemoteCloudSecureEnvelope? {
        try Self.synchronized {
            if storage != nil { return try readUnlocked(endpoint: endpoint) }
            return try UnifiedCredentialVault.shared.withExclusiveAccess {
                try readUnlocked(endpoint: endpoint)
            }
        }
    }

    func update(
        for endpoint: URL,
        _ mutation: (inout SelectiveRemoteCloudSecureEnvelope) throws -> Void
    ) throws {
        try Self.synchronized {
            func applyMutation() throws {
                var envelope = try readUnlocked(endpoint: endpoint) ?? .init()
                let original = envelope
                try mutation(&envelope)
                guard envelope != original else { return }
                if envelope.isEmpty {
                    try deleteUnlocked(endpoint: endpoint)
                } else {
                    try writeUnlocked(envelope, endpoint: endpoint)
                }
            }
            if storage != nil { try applyMutation() }
            else { try UnifiedCredentialVault.shared.withExclusiveAccess { try applyMutation() } }
        }
    }

    private func readUnlocked(endpoint: URL) throws -> SelectiveRemoteCloudSecureEnvelope? {
        if let storage { return try storage.read(endpoint) }
        if let data = try UnifiedCredentialVault.shared.readProtectedData(
            namespace: Self.namespace,
            key: endpoint.absoluteString
        ) {
            guard let envelope = try? JSONDecoder().decode(
                SelectiveRemoteCloudSecureEnvelope.self,
                from: data
            ) else { throw KeychainError.invalidData }
            return envelope
        }
        guard UnifiedCredentialVault.shared.allowsLegacyKeychainFallback else { return nil }

        // One-time migration from the former Cloud-only Keychain item. The old
        // item is deleted only after the unified vault has been persisted.
        var query = baseQuery(endpoint: endpoint)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = result as? Data,
              let envelope = try? JSONDecoder().decode(
                  SelectiveRemoteCloudSecureEnvelope.self,
                  from: data
              )
        else { throw KeychainError.invalidData }
        try UnifiedCredentialVault.shared.saveProtectedData(
            data,
            namespace: Self.namespace,
            key: endpoint.absoluteString
        )
        try? deleteLegacyUnlocked(endpoint: endpoint)
        return envelope
    }

    private func writeUnlocked(
        _ envelope: SelectiveRemoteCloudSecureEnvelope,
        endpoint: URL
    ) throws {
        if let storage { return try storage.write(envelope, endpoint) }
        let data = try JSONEncoder().encode(envelope)
        try UnifiedCredentialVault.shared.saveProtectedData(
            data,
            namespace: Self.namespace,
            key: endpoint.absoluteString
        )
        try? deleteLegacyUnlocked(endpoint: endpoint)
    }

    private func deleteUnlocked(endpoint: URL) throws {
        if let storage { return try storage.delete(endpoint) }
        try UnifiedCredentialVault.shared.deleteProtectedData(
            namespace: Self.namespace,
            key: endpoint.absoluteString
        )
        try? deleteLegacyUnlocked(endpoint: endpoint)
    }

    private func deleteLegacyUnlocked(endpoint: URL) throws {
        guard UnifiedCredentialVault.shared.allowsLegacyKeychainFallback else { return }
        let status = SecItemDelete(baseQuery(endpoint: endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private func baseQuery(endpoint: URL) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.legacyService,
            kSecAttrAccount as String: endpoint.absoluteString
        ]
    }

    private static func synchronized<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
