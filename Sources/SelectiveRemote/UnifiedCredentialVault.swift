import Foundation
import Security
import Darwin
import CryptoKit

struct CredentialVaultMigrationReport: Equatable, Sendable {
    var discovered = 0
    var imported = 0
    var alreadyStored = 0
    var failed = 0
}

/// Stores Selective Remote password secrets and device-bound Cloud state inside
/// one generic-password Keychain item. Ad-hoc signed builds get a new designated
/// identity after an update, so legacy per-profile Keychain ACLs can ask for
/// authorization once per item. After activation, only the vault payload needs
/// decryption. The legacy migration item remains available to older readers.
/// Cooperating writers hold the same lock. Pre-v2 writers need storage isolation.
final class UnifiedCredentialVault: @unchecked Sendable {
    static let shared = UnifiedCredentialVault()
    static let service = "local.selectiveremote.credentials.unified.v2"
    private static let legacyUnifiedService = "local.selectiveremote.credentials.unified.v1"
    private static let migrationService = "local.selectiveremote.credentials.unified.v2-migration"
    static let account = "credential-vault"
    private static let protectedDataPrefix = "\u{1E}protected-data\u{1F}"
    private static let formatCheckpointKey = protectedDataKey(namespace: "vault-format", key: "checkpoint")
    private static let formatCheckpointPrefix = "inline-checkpoint:v1:"

    private static let processLock = NSRecursiveLock()
    // Accessed only while processLock is held, including across nested operations.
    nonisolated(unsafe) private static var activeFileLock: (path: String, fd: Int32, depth: Int)?
    private let lock = UnifiedCredentialVault.processLock
    private var observedExistingItem = false
    private var cachedIndex: Set<String>?
    private let defaults: UserDefaults
    private let lockDirectory: URL?
    private let credentialNamespace: String?
    private let indexKey = "SelectiveRemote.keychain.unifiedVault.index.v2"
    private let suppressedLegacyKey = "SelectiveRemote.keychain.unifiedVault.suppressedLegacy.v1"

    init(
        defaults: UserDefaults = NativeCloudWorkspace.current.defaults,
        lockDirectory: URL? = nil,
        credentialNamespace: String? = NativeCloudWorkspace.current.credentialNamespace
    ) {
        self.defaults = defaults
        self.lockDirectory = lockDirectory ?? credentialNamespace.map { _ in
            NativeCloudWorkspace.current.supportDirectory.appendingPathComponent("CredentialLocks", isDirectory: true)
        }
        self.credentialNamespace = credentialNamespace
    }

    var allowsLegacyKeychainFallback: Bool { credentialNamespace == nil }

    func serviceName(for service: String) -> String {
        guard let credentialNamespace else { return service }
        return "\(service).workspace.\(credentialNamespace)"
    }

    private func acquireInterprocessLock() throws -> Int32 {
        let directory: URL
        if let lockDirectory {
            directory = lockDirectory
        } else {
            guard let applicationSupport = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first else { throw KeychainError.vaultLockUnavailable }
            directory = applicationSupport.appendingPathComponent("Selective Remote", isDirectory: true)
                .appendingPathComponent("CredentialLocks", isDirectory: true)
        }
        // Keep the lexical URL stable while a directory is first created;
        // filesystem-dependent canonicalization can change on nested calls.
        let lockPath = directory.path
        if let active = Self.activeFileLock {
            guard active.path == lockPath else { throw KeychainError.vaultLockUnavailable }
            Self.activeFileLock = (active.path, active.fd, active.depth + 1)
            return active.fd
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw KeychainError.vaultLockUnavailable }
        let directoryFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directoryFD >= 0 else { throw KeychainError.vaultLockUnavailable }
        defer { Darwin.close(directoryFD) }
        var directoryInfo = stat()
        guard fstat(directoryFD, &directoryInfo) == 0,
              (directoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              directoryInfo.st_uid == getuid(), (directoryInfo.st_mode & 0o077) == 0
        else { throw KeychainError.vaultLockUnavailable }
        // Concurrent first creation on macOS can transiently return ENOENT.
        // Retry only that condition and still validate the opened inode below.
        var descriptor: Int32 = -1
        for attempt in 0..<4 {
            descriptor = openat(directoryFD, "unified-credentials.lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            if descriptor >= 0 || errno != ENOENT { break }
            if attempt < 3 { usleep(1_000) }
        }
        guard descriptor >= 0 else { throw KeychainError.vaultLockUnavailable }
        var info = stat(), pathInfo = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_uid == getuid(),
              (info.st_mode & 0o077) == 0, info.st_nlink == 1,
              fstatat(directoryFD, "unified-credentials.lock", &pathInfo, AT_SYMLINK_NOFOLLOW) == 0,
              pathInfo.st_ino == info.st_ino, pathInfo.st_dev == info.st_dev
        else { Darwin.close(descriptor); throw KeychainError.vaultLockUnavailable }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            Darwin.close(descriptor)
            if error == EWOULDBLOCK || error == EAGAIN { throw KeychainError.concurrentVaultWrite }
            throw KeychainError.vaultLockUnavailable
        }
        Self.activeFileLock = (lockPath, descriptor, 1)
        return descriptor
    }

    private func releaseInterprocessLock(_ descriptor: Int32) {
        guard let active = Self.activeFileLock, active.fd == descriptor else { preconditionFailure("Unbalanced vault lock") }
        if active.depth > 1 {
            Self.activeFileLock = (active.path, active.fd, active.depth - 1)
            return
        }
        Self.activeFileLock = nil
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }

    func withExclusiveAccess<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        return try body()
    }

    static func entryKey(for reference: KeychainCredentialReference) -> String {
        reference.service + "\u{1F}" + reference.account
    }

    static func protectedDataKey(namespace: String, key: String) -> String {
        protectedDataPrefix + namespace + "\u{1F}" + key
    }

    private static func isProtectedDataKey(_ key: String) -> Bool {
        key.hasPrefix(protectedDataPrefix)
    }

    private static func suppressionKey(_ key: String) -> String {
        protectedDataKey(namespace: "legacy-credential-tombstone.v1", key: key)
    }

    var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return index.count
    }

    func contains(reference: KeychainCredentialReference) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        let key = Self.entryKey(for: reference)
        return try loadCurrent()[key] != nil
    }

    func isLegacySuppressed(reference: KeychainCredentialReference) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        return try loadCurrent()[Self.suppressionKey(Self.entryKey(for: reference))] != nil
    }

    func read(reference: KeychainCredentialReference) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        let secrets = try loadCurrent()
        return secrets[Self.entryKey(for: reference)]
    }

    func save(_ secret: String, reference: KeychainCredentialReference) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        var secrets = try loadCurrent()
        let key = Self.entryKey(for: reference)
        secrets[key] = secret
        secrets.removeValue(forKey: Self.suppressionKey(key))
        try persist(secrets)
        var updatedIndex = index
        updatedIndex.insert(key)
        index = updatedIndex
    }

    func save(
        _ entries: [(reference: KeychainCredentialReference, secret: String)],
        removing references: [KeychainCredentialReference] = []
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        var secrets = try loadCurrent()
        var updatedIndex = index
        for reference in references {
            let key = Self.entryKey(for: reference)
            secrets.removeValue(forKey: key)
            secrets[Self.suppressionKey(key)] = "1"
            updatedIndex.remove(key)
        }
        for entry in entries {
            let key = Self.entryKey(for: entry.reference)
            secrets[key] = entry.secret
            updatedIndex.insert(key)
            secrets.removeValue(forKey: Self.suppressionKey(key))
        }
        try persist(secrets)
        index = updatedIndex
    }

    func delete(reference: KeychainCredentialReference) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        let key = Self.entryKey(for: reference)
        var secrets = try loadCurrent()
        secrets.removeValue(forKey: key)
        secrets[Self.suppressionKey(key)] = "1"
        try persist(secrets)
        var updatedIndex = index
        updatedIndex.remove(key)
        index = updatedIndex
    }

    /// Stores device-bound binary state in the same Keychain item as connection
    /// credentials. Namespaces keep Cloud state separate without creating a
    /// second Keychain ACL (and therefore a second authorization prompt).
    func readProtectedData(namespace: String, key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        guard let encoded = try loadCurrent()[Self.protectedDataKey(namespace: namespace, key: key)] else {
            return nil
        }
        guard let data = Data(base64Encoded: encoded) else { throw KeychainError.invalidData }
        return data
    }

    func saveProtectedData(_ data: Data, namespace: String, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        var secrets = try loadCurrent()
        secrets[Self.protectedDataKey(namespace: namespace, key: key)] = data.base64EncodedString()
        try persist(secrets)
    }

    func deleteProtectedData(namespace: String, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        var secrets = try loadCurrent()
        if secrets.removeValue(forKey: Self.protectedDataKey(namespace: namespace, key: key)) != nil {
            try persist(secrets)
        }
    }

    func unlock() throws {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        _ = try loadCurrent()
    }

    func exportedSecrets() throws -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        return try loadCurrent().filter { !Self.isProtectedDataKey($0.key) }
    }

    func replaceSecrets(_ secrets: [String: String]) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        let current = try loadCurrent()
        var protectedData = current.filter { Self.isProtectedDataKey($0.key) }
        for key in current.keys where !Self.isProtectedDataKey(key) && secrets[key] == nil {
            protectedData[Self.suppressionKey(key)] = "1"
        }
        for key in secrets.keys { protectedData.removeValue(forKey: Self.suppressionKey(key)) }
        let merged = secrets.merging(protectedData) { _, protectedValue in protectedValue }
        try persist(merged)
        index = Set(secrets.keys)
    }

    /// One-time migration for existing per-profile Keychain records.
    ///
    /// Security.framework does not allow `kSecReturnData` together with
    /// `kSecMatchLimitAll` for password items. We therefore enumerate only
    /// non-secret attributes first and then read each password individually.
    /// Old ad-hoc ACLs may still require a one-time macOS authorization per
    /// legacy item; once imported, future app builds use the single vault item.
    @discardableResult
    func importLegacyItems(services: [String]) throws -> CredentialVaultMigrationReport {
        guard allowsLegacyKeychainFallback else { return CredentialVaultMigrationReport() }
        lock.lock()
        defer { lock.unlock() }
        let fileLock = try acquireInterprocessLock()
        defer { releaseInterprocessLock(fileLock) }
        var secrets = try loadCurrent()
        var report = CredentialVaultMigrationReport()

        for service in Array(Set(services)).sorted() where service != Self.service {
            let accounts = try legacyAccounts(service: service)
            for account in accounts where !account.hasSuffix(".ssh-key-authorization") {
                report.discovered += 1
                let reference = KeychainCredentialReference(
                    service: service,
                    account: account
                )
                let key = Self.entryKey(for: reference)
                if secrets[key] != nil || secrets[Self.suppressionKey(key)] != nil {
                    report.alreadyStored += 1
                    continue
                }

                let read = readLegacySecret(service: service, account: account)
                if read.status == errSecSuccess {
                    guard let secret = read.value, !secret.isEmpty else { continue }
                    secrets[key] = secret
                    report.imported += 1
                } else if read.status != errSecItemNotFound {
                    // Do not abort the entire migration because one old ACL is
                    // inaccessible or the user cancelled one authorization.
                    report.failed += 1
                }
            }
        }

        if report.imported > 0 {
            try persist(secrets)
            index = Set(secrets.keys.filter { !Self.isProtectedDataKey($0) })
        }
        return report
    }

    private func legacyAccounts(service: String) throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }

        let items: [[String: Any]]
        if let array = result as? [[String: Any]] {
            items = array
        } else if let item = result as? [String: Any] {
            items = [item]
        } else {
            return []
        }
        return Array(Set(items.compactMap { $0[kSecAttrAccount as String] as? String })).sorted()
    }

    private func readLegacySecret(service: String, account: String) -> (value: String?, status: OSStatus) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return (nil, status) }
        guard let data = result as? Data,
              let value = String(data: data, encoding: .utf8)
        else { return (nil, errSecDecode) }
        return (value, errSecSuccess)
    }

    private var index: Set<String> {
        get { cachedIndex ?? Set(defaults.stringArray(forKey: indexKey) ?? []) }
        set {
            guard newValue != index else { return }
            cachedIndex = newValue
            let values = newValue.sorted()
            // UserDefaults notifies SwiftUI synchronously. Publish the display
            // cache on the main queue without making vault callers wait for it.
            DispatchQueue.main.async { [self] in defaults.set(values, forKey: indexKey) }
        }
    }

    private var suppressedLegacy: Set<String> {
        get { Set(defaults.stringArray(forKey: suppressedLegacyKey) ?? []) }
    }

    private func loadCurrent() throws -> [String: String] {
        let entries: [String: String]
        if let witness = try readFormatWitness() {
            guard let data = try readItem(service: Self.service) else { throw KeychainError.unifiedVaultDisappeared }
            let current = try Self.decodeEntries(data)
            guard current[Self.formatCheckpointKey] == witness.base64EncodedString()
            else { throw KeychainError.invalidData }
            entries = current
        } else {
            entries = try activateFormat()
        }
        observedExistingItem = true
        index = Set(entries.keys.filter { !Self.isProtectedDataKey($0) })
        return entries
    }

    // Preserve the legacy marker and dictionary format for rollback. Publish
    // the witness only after verifying the protected checkpoint in the payload.
    // An interrupted activation re-enters via the legacy migration checks.
    private func activateFormat() throws -> [String: String] {
        var entries = try Self.decodeEntries(loadLegacyVersionedItem())
        observedExistingItem = true
        let witness: Data
        if let encoded = entries[Self.formatCheckpointKey] {
            guard let existing = Data(base64Encoded: encoded),
                  existing.base64EncodedString() == encoded else { throw KeychainError.invalidData }
            witness = try Self.validateFormatWitness(existing)
        } else {
            witness = Data((Self.formatCheckpointPrefix + UUID().uuidString.lowercased()).utf8)
            entries[Self.formatCheckpointKey] = witness.base64EncodedString()
            let encoded = try JSONEncoder().encode(entries)
            try updateItem(encoded, service: Self.service)
            guard try readItem(service: Self.service) == encoded else { throw KeychainError.invalidData }
        }
        let status = SecItemUpdate(itemQuery(service: Self.migrationService) as CFDictionary,
                                   [kSecAttrGeneric as String: witness] as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return entries
    }

    // Metadata corroborates a protected checkpoint. It cannot authorize a read,
    // recover a missing payload, or replace validation of a legacy migration.
    private func readFormatWitness() throws -> Data? {
        var query = itemQuery(service: Self.migrationService)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let attributes = result as? [String: Any] else { throw KeychainError.invalidData }
        guard let value = attributes[kSecAttrGeneric as String] else { return nil }
        guard let witness = value as? Data else { throw KeychainError.invalidData }
        return witness.isEmpty ? nil : try Self.validateFormatWitness(witness)
    }

    private static func validateFormatWitness(_ data: Data) throws -> Data {
        guard let value = String(data: data, encoding: .utf8), value.hasPrefix(formatCheckpointPrefix)
        else { throw KeychainError.invalidData }
        let identifier = String(value.dropFirst(formatCheckpointPrefix.count))
        guard let uuid = UUID(uuidString: identifier), identifier == uuid.uuidString.lowercased()
        else { throw KeychainError.invalidData }
        return data
    }

    private static func decodeEntries(_ data: Data) throws -> [String: String] {
        guard let entries = try? JSONDecoder().decode([String: String].self, from: data)
        else { throw KeychainError.invalidData }
        return entries
    }

    // Cooperating callers hold the same lock during legacy migration and
    // activation. A committed legacy marker rules out reimporting lost data.
    private func loadLegacyVersionedItem() throws -> Data {
        let validatedMarker = try readItem(service: Self.migrationService).map { data in
            guard let value = String(data: data, encoding: .utf8),
                  value == "committed" || (value.hasPrefix("pending:") && value.count == 72)
            else { throw KeychainError.invalidData }
            return value
        }
        let current = try readItem(service: Self.service)
        if let marker = validatedMarker {
            if marker == "committed" {
                guard let current else { throw KeychainError.unifiedVaultDisappeared }
                return current
            }
            let expected = String(marker.dropFirst(8))
            let candidate: Data
            if let current { candidate = current }
            else { candidate = try legacySnapshot() }
            guard Self.digest(candidate) == expected,
                  (try? JSONDecoder().decode([String: String].self, from: candidate)) != nil
            else { throw KeychainError.invalidData }
            if current == nil { try addItem(candidate, service: Self.service) }
            guard try readItem(service: Self.service) == candidate else { throw KeychainError.invalidData }
            try updateItem(Data("committed".utf8), service: Self.migrationService)
            return candidate
        }
        guard current == nil, !observedExistingItem else { throw KeychainError.unifiedVaultDisappeared }
        let snapshot = try legacySnapshot()
        let marker = Data(("pending:" + Self.digest(snapshot)).utf8)
        try addItem(marker, service: Self.migrationService)
        try addItem(snapshot, service: Self.service)
        guard try readItem(service: Self.service) == snapshot else { throw KeychainError.invalidData }
        try updateItem(Data("committed".utf8), service: Self.migrationService)
        return snapshot
    }

    private func legacySnapshot() throws -> Data {
        guard allowsLegacyKeychainFallback else { return Data("{}".utf8) }
        let data = try readItem(service: Self.legacyUnifiedService) ?? Data("{}".utf8)
        guard var entries = try? JSONDecoder().decode([String: String].self, from: data) else { throw KeychainError.invalidData }
        let suppressed = suppressedLegacy
        guard !suppressed.isEmpty else { return data }
        for key in suppressed {
            guard entries[key] == nil else { throw KeychainError.invalidData }
            entries[Self.suppressionKey(key)] = "1"
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(entries)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func itemQuery(service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: serviceName(for: service), kSecAttrAccount as String: Self.account]
    }

    private func readItem(service: String) throws -> Data? {
        var query = itemQuery(service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = result as? Data else { throw KeychainError.invalidData }
        return data
    }

    private func addItem(_ data: Data, service: String) throws {
        var item = itemQuery(service: service)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    private func updateItem(_ data: Data, service: String) throws {
        let status = SecItemUpdate(itemQuery(service: service) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    private func persist(_ secrets: [String: String]) throws {
        let data = try JSONEncoder().encode(secrets)
        let key = itemQuery(service: Self.service)
        // The existing login Keychain item keeps its access control list.
        // Save the payload once to avoid asking for access a second time.
        let updateStatus = SecItemUpdate(
            key as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            observedExistingItem = true
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(updateStatus)
        }
        guard !observedExistingItem else { throw KeychainError.unifiedVaultDisappeared }
        var item = key
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
        observedExistingItem = true
    }
}
