import Foundation

/// A process keeps its selected storage for its entire lifetime.
struct NativeCloudWorkspace: @unchecked Sendable {
    static let legacyID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    let profile: Profile
    let supportDirectory: URL
    // UserDefaults is safe to use from more than one thread. Keep one instance per process workspace.
    let defaults: UserDefaults

    var isLegacy: Bool { profile.id == Self.legacyID }
    var credentialNamespace: String? { isLegacy ? nil : profile.id.canonicalCloudString }

    static let registry = Registry(
        legacySupport: (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support"))
            .appending(path: "SelectiveRemote"),
        preferencePrefix: (Bundle.main.bundleIdentifier ?? "local.selectiveremote") + ".workspace",
        legacyDefaults: .standard
    )

    private static let launch = Result {
        if !hasWorkspaceRegistry { return registry.legacyWorkspace }
        return try registry.activeWorkspace()
    }

    static var hasWorkspaceRegistry: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func prepareLaunch() throws {
        let workspace = try launch.get()
        if let owner = workspace.profile.owner {
            workspace.defaults.set(owner.endpoint, forKey: "SelectiveRemote.cloud.endpoint.v1")
            workspace.defaults.set(owner.deviceID.canonicalCloudString, forKey: "SelectiveRemote.cloud.device-id.v1")
        }
    }

    static var current: Self {
        // Resolve recoverable startup errors before constructing the application model.
        guard let workspace = try? launch.get() else { fatalError("Unable to resolve local workspace") }
        return workspace
    }

    static func checkCloudEndpoint(_ endpoint: URL) throws {
        guard hasWorkspaceRegistry else { return }
        try registry.checkEndpoint(current.profile.id, endpoint: endpoint)
    }

    static func bindCloudIdentity(endpoint: URL, accountID: UUID, deviceID: UUID) throws {
        guard hasWorkspaceRegistry else { return }
        try registry.bind(current.profile.id, endpoint: endpoint, accountID: accountID, deviceID: deviceID)
    }

    static func currentOwner() throws -> Owner? {
        guard hasWorkspaceRegistry else { return nil }
        return try registry.owner(current.profile.id)
    }

    struct Owner: Codable, Equatable, Sendable {
        let endpoint: String
        let accountID: UUID
        let deviceID: UUID
    }

    struct Profile: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let name: String?
        fileprivate(set) var owner: Owner?
    }

    enum RegistryError: LocalizedError, Equatable {
        case damagedRegistry, invalidName, missingProfile, differentIdentity, missingDeviceKey

        var errorDescription: String? { message(english: UpdateLocalization.usesEnglish) }

        func message(english: Bool) -> String {
            func text(ru: String, en: String) -> String { english ? en : ru }
            return switch self {
            case .damagedRegistry, .missingProfile:
                text(ru: "Не удалось открыть список локальных профилей.", en: "Couldn't open the list of local profiles.")
            case .invalidName:
                text(ru: "Введите название локального профиля длиной до 80 символов.", en: "Enter a local profile name of up to 80 characters.")
            case .differentIdentity:
                text(ru: "Этот профиль привязан к другому аккаунту или устройству Cloud.", en: "This local profile belongs to a different Cloud account or device.")
            case .missingDeviceKey:
                text(ru: "Ключ устройства для этого профиля отсутствует в Keychain.", en: "This profile's device key is missing from Keychain.")
            }
        }
    }

    struct Registry: @unchecked Sendable {
        private struct State: Codable {
            var version = 1
            var activeID = legacyID
            var profiles = [Profile(id: legacyID, name: nil, owner: nil)]
        }

        private static let lock = NSLock()
        let legacySupport: URL
        let preferencePrefix: String
        let legacyDefaults: UserDefaults

        var registryFile: URL { legacySupport.appending(path: "Local Workspaces.json") }
        private var scopedSupport: URL { legacySupport.appending(path: "Local Workspaces", directoryHint: .isDirectory) }

        fileprivate var legacyWorkspace: NativeCloudWorkspace {
            NativeCloudWorkspace(profile: State().profiles[0], supportDirectory: legacySupport, defaults: legacyDefaults)
        }

        func activeWorkspace() throws -> NativeCloudWorkspace {
            try Self.lock.withLock {
                let state = try read()
                guard let profile = state.profiles.first(where: { $0.id == state.activeID }) else {
                    throw RegistryError.damagedRegistry
                }
                guard profile.id != legacyID else {
                    return NativeCloudWorkspace(profile: profile, supportDirectory: legacySupport, defaults: legacyDefaults)
                }
                let namespace = profile.id.canonicalCloudString
                guard let defaults = UserDefaults(suiteName: preferencePrefix + "." + namespace) else {
                    throw RegistryError.damagedRegistry
                }
                let directory = scopedSupport.appending(path: namespace, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                return NativeCloudWorkspace(profile: profile, supportDirectory: directory, defaults: defaults)
            }
        }

        func profiles() throws -> [Profile] {
            try Self.lock.withLock { try read().profiles }
        }

        func selectedID() throws -> UUID {
            try Self.lock.withLock { try read().activeID }
        }

        func createProfile(name: String) throws -> Profile {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 80, name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw RegistryError.invalidName
            }
            return try Self.lock.withLock {
                var state = try read()
                let profile = Profile(id: UUID(), name: name, owner: nil)
                state.profiles.append(profile)
                try save(state)
                return profile
            }
        }

        func select(_ id: UUID) throws {
            try Self.lock.withLock {
                var state = try read()
                guard state.profiles.contains(where: { $0.id == id }) else { throw RegistryError.missingProfile }
                state.activeID = id
                try save(state)
            }
        }

        func bind(_ id: UUID, endpoint: URL, accountID: UUID, deviceID: UUID) throws {
            let identity = Owner(endpoint: try SelectiveRemoteCloudEndpoint.normalized(endpoint.absoluteString).absoluteString,
                                 accountID: accountID, deviceID: deviceID)
            try Self.lock.withLock {
                var state = try read()
                guard let index = state.profiles.firstIndex(where: { $0.id == id }) else { throw RegistryError.missingProfile }
                if let assigned = state.profiles[index].owner {
                    guard assigned == identity else { throw RegistryError.differentIdentity }
                    return
                }
                state.profiles[index].owner = identity
                try save(state)
            }
        }

        func checkEndpoint(_ id: UUID, endpoint: URL) throws {
            if let owner = try owner(id), owner.endpoint != endpoint.absoluteString { throw RegistryError.differentIdentity }
        }

        func owner(_ id: UUID) throws -> Owner? {
            try Self.lock.withLock {
                guard let profile = try read().profiles.first(where: { $0.id == id }) else {
                    throw RegistryError.missingProfile
                }
                return profile.owner
            }
        }

        private func read() throws -> State {
            let data: Data
            do { data = try Data(contentsOf: registryFile) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                guard !FileManager.default.fileExists(atPath: scopedSupport.path) else { throw RegistryError.damagedRegistry }
                return State()
            }
            guard let state = try? JSONDecoder().decode(State.self, from: data), state.version == 1,
                  state.profiles.first?.id == legacyID,
                  Set(state.profiles.map(\.id)).count == state.profiles.count,
                  state.profiles.contains(where: { $0.id == state.activeID })
            else { throw RegistryError.damagedRegistry }
            return state
        }

        private func save(_ state: State) throws {
            try FileManager.default.createDirectory(at: legacySupport, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: registryFile, options: .atomic)
        }
    }
}
