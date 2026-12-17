import CryptoKit
import Foundation
import SwiftUI

/// Binds a manual UI result to the endpoint/session that initiated it.
/// Both the check and projection commit run synchronously on MainActor. A later
/// logout cleanup therefore runs after this commit; no lifecycle lock is held
/// while @Published properties notify observers.
@MainActor
struct SelectiveRemoteTeamMutationDelivery {
    let endpoint: URL
    let deviceID: UUID
    private let epoch: UUID
    let owner: SelectiveRemotePublicationSession?

    init(endpoint: String, deviceID: UUID, owner: SelectiveRemotePublicationSession? = nil) throws {
        self.deviceID = deviceID
        self.endpoint = try SelectiveRemoteCloudEndpoint.normalized(endpoint)
        self.epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: self.endpoint)
        self.owner = owner
        if let owner {
            guard owner.endpoint == self.endpoint, owner.deviceID == deviceID else { throw CancellationError() }
            try owner.checkAuthorization()
        }
    }

    func check(currentEndpoint: String, currentDeviceID: UUID) throws {
        guard !Task.isCancelled, currentDeviceID == deviceID,
              try SelectiveRemoteCloudEndpoint.normalized(currentEndpoint) == endpoint,
              SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch
        else { throw CancellationError() }
        try owner?.check()
    }

    func commit(currentEndpoint: String, currentDeviceID: UUID, _ update: () -> Void) throws {
        try check(currentEndpoint: currentEndpoint, currentDeviceID: currentDeviceID)
        update()
    }

    func bind(_ snapshot: SelectiveRemoteTeamVaultMaterializedSnapshot) throws -> SelectiveRemoteTeamVaultMaterializedSnapshot {
        guard let owner else { throw SelectiveRemoteCloudError.authenticationRequired }
        try owner.check()
        var result = snapshot
        result.publicationSession = owner
        return result
    }
}

struct SelectiveRemoteTeamVaultMaterializedSnapshot: Equatable, Sendable {
    let teamID: UUID
    let teamName: String
    let role: SelectiveRemoteCloudTeamRole
    let vaultID: UUID
    let vaultName: String
    let revision: Int
    let keyGeneration: Int
    let payload: Data
    var publication: SelectiveRemotePublicationCache? = nil
    var publicationSession: SelectiveRemotePublicationSession? = nil

    func hasValidSession(for endpoint: URL?) -> Bool {
        guard let session = publicationSession else { return false }
        if let endpoint, session.endpoint != endpoint { return true }
        return (try? session.checkAuthorization()) != nil
    }
}

struct SelectiveRemoteTeamHost: Identifiable, Equatable {
    let id: UUID
    let recordID: UUID
    let teamID: UUID
    let teamName: String
    let role: SelectiveRemoteCloudTeamRole
    let vaultID: UUID
    let vaultName: String
    let revision: Int
    let keyGeneration: Int
    let modifiedAt: String
    let address: String
    let profile: ConnectionProfile
    let credentials: SelectiveRemoteTeamHostCredentials
    var publication: SelectiveRemotePublishedModelReference? = nil

    func matchesSearch(_ query: String) -> Bool {
        query.isEmpty || [
            profile.friendlyName,
            address,
            profile.username,
            teamName,
            vaultName,
            profile.group,
            profile.tags.joined(separator: " "),
            profile.connectionType.title
        ].contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

struct SelectiveRemoteTeamHostCredentials: Equatable, Sendable {
    var password: String?
    var gatewayPassword: String?

    static let empty = Self(password: nil, gatewayPassword: nil)
}

enum SelectiveRemoteTeamHostMaterializationError: Error, Equatable {
    case invalidSnapshot
    case invalidHostRecord
}

enum SelectiveRemoteTeamHostMaterializer {
    private static let browserKeys: Set<String> = ["title", "address"]
    private static let macOSKeys: Set<String> = [
        "title", "address", "username", "connectionType", "profile"
    ]
    private static let organizationKeys: Set<String> = ["folder", "tags", "description"]
    private static let maximumProfileBytes = 384 * 1024

    static func materialize(
        _ snapshot: SelectiveRemoteTeamVaultMaterializedSnapshot
    ) throws -> [SelectiveRemoteTeamHost] {
        guard snapshot.teamID.isSelectiveRemoteCloudUUID,
              snapshot.vaultID.isSelectiveRemoteCloudUUID,
              snapshot.revision > 0,
              snapshot.keyGeneration > 0,
              validName(snapshot.teamName),
              validName(snapshot.vaultName)
        else { throw SelectiveRemoteTeamHostMaterializationError.invalidSnapshot }

        let document: SelectiveRemoteVaultDocument
        do {
            document = try SelectiveRemoteVaultDocument.decode(snapshot.payload)
        } catch {
            throw SelectiveRemoteTeamHostMaterializationError.invalidSnapshot
        }

        let credentials = try materializedCredentials(document.records)
        let hostIDs = Set(document.records.filter { $0.type == .host }.map(\.id))
        guard credentials.keys.allSatisfy(hostIDs.contains) else {
            throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
        }
        return try document.records.compactMap { record in
            guard record.type == .host else { return nil }
            guard case let .object(data) = record.data,
                  let title = string(data["title"]),
                  let address = string(data["address"]),
                  validTitle(title),
                  validAddress(address)
            else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }

            var input: ConnectionProfile
            guard let keys = SelectiveRemoteVaultBrowserMetadata.coreKeys(data) else {
                throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
            }
            let structuralKeys = keys.subtracting(organizationKeys)
            if structuralKeys == browserKeys {
                input = try browserProfile(
                    recordID: record.id,
                    title: title,
                    address: address
                )
            } else if structuralKeys == macOSKeys {
                guard let username = string(data["username"]),
                      let connectionType = string(data["connectionType"]),
                      let encodedProfile = string(data["profile"]),
                      username.count <= 256,
                      !username.contains(where: { $0.isNewline }),
                      encodedProfile.utf8.count <= maximumProfileBytes * 2,
                      let profileData = Data(selectiveRemoteBase64URL: encodedProfile),
                      profileData.count <= maximumProfileBytes
                else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }

                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                guard let decoded = try? decoder.decode(ConnectionProfile.self, from: profileData),
                      decoded.id == record.id,
                      decoded.connectionType.rawValue == connectionType,
                      decoded.username == username,
                      exportedAddress(decoded) == address,
                      exportedTitle(decoded, address: address) == title
                else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }
                input = decoded
            } else {
                throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
            }
            input = try applyingOrganization(data, to: input, published: snapshot.publication != nil)

            return SelectiveRemoteTeamHost(
                id: scopedID(
                    teamID: snapshot.teamID,
                    vaultID: snapshot.vaultID,
                    recordID: record.id
                ),
                recordID: record.id,
                teamID: snapshot.teamID,
                teamName: snapshot.teamName,
                role: snapshot.role,
                vaultID: snapshot.vaultID,
                vaultName: snapshot.vaultName,
                revision: snapshot.revision,
                keyGeneration: snapshot.keyGeneration,
                modifiedAt: record.modifiedAt,
                address: address,
                profile: try sanitized(
                    input,
                    title: title,
                    runtimeID: scopedID(
                        teamID: snapshot.teamID,
                        vaultID: snapshot.vaultID,
                        recordID: record.id
                    ),
                    published: snapshot.publication != nil
                ),
                credentials: credentials[record.id] ?? .empty,
                publication: try snapshot.publication?.reference(recordID: record.id, kind: .host)
            )
        }
    }

    private static func materializedCredentials(
        _ records: [SelectiveRemoteVaultRecord]
    ) throws -> [UUID: SelectiveRemoteTeamHostCredentials] {
        var result: [UUID: SelectiveRemoteTeamHostCredentials] = [:]
        for record in records where record.type == .credential {
            // Only an explicit sourceID makes a Credential part of the Host
            // projection. Standalone Credential shapes are validated by their own
            // projection and must never hide otherwise valid Hosts.
            guard case let .object(data) = record.data,
                  data["sourceID"] != nil else { continue }
            guard SelectiveRemoteVaultBrowserMetadata.coreKeys(data)
                    == Set(["title", "username", "secret", "kind", "sourceID"]),
                  let source = string(data["sourceID"]),
                  let sourceID = UUID(uuidString: source),
                  sourceID.isSelectiveRemoteCloudUUID,
                  let secret = string(data["secret"]),
                  !secret.isEmpty,
                  secret.utf8.count <= 16_384,
                  let kind = string(data["kind"]),
                  kind == KeychainCredentialKind.rdp.rawValue
                    || kind == KeychainCredentialKind.ssh.rawValue
                    || kind == KeychainCredentialKind.gateway.rawValue
            else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }
            var value = result[sourceID] ?? .empty
            if kind == KeychainCredentialKind.gateway.rawValue {
                guard value.gatewayPassword == nil else {
                    throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
                }
                value.gatewayPassword = secret
            } else {
                guard value.password == nil else {
                    throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
                }
                value.password = secret
            }
            result[sourceID] = value
        }
        return result
    }

    static func scopedID(teamID: UUID, vaultID: UUID, recordID: UUID) -> UUID {
        let scope = [
            "selective-remote/team-host/v1",
            teamID.canonicalCloudString,
            vaultID.canonicalCloudString,
            recordID.canonicalCloudString
        ].joined(separator: "\u{0}")
        var bytes = Array(SHA256.hash(data: Data(scope.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private static func browserProfile(
        recordID: UUID,
        title: String,
        address: String
    ) throws -> ConnectionProfile {
        var profile = ConnectionProfile(connectionType: .rdp)
        profile.id = recordID
        profile.friendlyName = title

        guard address.contains("://") else {
            profile.host = address
            return profile
        }
        guard let components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(),
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }

        switch scheme {
        case "rdp", "ssh", "telnet":
            guard let host = components.host,
                  !host.isEmpty,
                  components.path.isEmpty || components.path == "/"
            else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }
            let username = components.user ?? ""
            if scheme == "rdp" {
                profile.connectionType = .rdp
                profile.host = addressHost(host, port: components.port)
                profile.username = username
            } else if scheme == "ssh" {
                profile.connectionType = .ssh
                profile.host = host
                profile.username = username
                profile.sshPort = components.port ?? 22
            } else {
                profile.connectionType = .telnet
                profile.host = host
                profile.sshPort = components.port ?? 23
            }
        case "serial":
            guard components.host == nil,
                  components.user == nil,
                  components.port == nil,
                  components.path.hasPrefix("/dev/cu.")
            else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }
            profile.connectionType = .serial
            profile.serialDevicePath = components.path
        default:
            throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
        }
        return profile
    }

    private static func sanitized(
        _ input: ConnectionProfile,
        title: String,
        runtimeID: UUID,
        published: Bool = false
    ) throws -> ConnectionProfile {
        guard input.id.isSelectiveRemoteCloudUUID,
              input.username.count <= 256,
              !input.username.contains(where: { $0.isNewline }),
              input.gatewayHost.utf8.count <= 2_048,
              input.gatewayUsername.utf8.count <= 256,
              !input.gatewayHost.contains(where: { $0.isNewline }),
              !input.gatewayUsername.contains(where: { $0.isNewline }),
              validFolder(input.group, published: published),
              input.folderOrderPath.count <= SelectiveRemoteHostFolderPath.maximumDepth,
              input.folderOrderPath.allSatisfy({ (0 ... 10_000).contains($0) }),
              input.tags.count <= 64,
              Set(input.tags).count == input.tags.count,
              input.tags.allSatisfy(validTag),
              input.profileDescription.utf8.count <= 2_048,
              !input.profileDescription.contains(where: { $0.isNewline })
        else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }

        switch input.connectionType {
        case .rdp:
            guard validEndpoint(input.host) else {
                throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
            }
        case .ssh, .telnet:
            guard validEndpoint(input.host), (1 ... 65_535).contains(input.sshPort) else {
                throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
            }
        case .serial:
            guard input.serialDevicePath.hasPrefix("/dev/cu."),
                  input.serialDevicePath.utf8.count <= 2_048,
                  !input.serialDevicePath.contains(where: { $0.isNewline }),
                  TerminalTransportService.supportedBaudRates.contains(input.serialBaudRate),
                  (5 ... 8).contains(input.serialDataBits),
                  (1 ... 2).contains(input.serialStopBits)
            else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }
        }

        var safe = ConnectionProfile(connectionType: input.connectionType)
        safe.id = runtimeID
        safe.friendlyName = title
        safe.host = input.host
        safe.username = input.username
        safe.sshPort = input.sshPort
        safe.sshTerminalProtocol = .ssh
        safe.sshAuthenticationMode = .automatic
        safe.sshHostKeyPolicy = input.sshHostKeyPolicy
        safe.sshCompression = input.sshCompression
        safe.sshKeepAliveSeconds = min(max(input.sshKeepAliveSeconds, 0), 3_600)
        safe.serialDevicePath = input.serialDevicePath
        safe.serialBaudRate = input.serialBaudRate
        safe.serialDataBits = input.serialDataBits
        safe.serialParity = input.serialParity
        safe.serialStopBits = input.serialStopBits
        safe.serialFlowControl = input.serialFlowControl
        safe.gatewayHost = input.gatewayHost
        safe.gatewayUsername = input.gatewayUsername
        safe.windowsScale = input.windowsScale
        safe.rdpQuality = input.rdpQuality
        safe.certificatePolicy = input.certificatePolicy == .ignore
            ? .trustOnFirstUse
            : input.certificatePolicy
        safe.clipboardMode = .disabled
        safe.audioMode = .muted
        safe.redirectMicrophone = false
        safe.redirectCamera = false
        safe.redirectPrinters = false
        safe.redirectedFolders = []
        safe.sshIdentityID = nil
        safe.sshProxyMode = .none
        safe.sshProxyHost = ""
        safe.sshProxyUsername = ""
        safe.sshJumpHostProfileID = nil
        safe.sshAgentForwarding = false
        safe.sshStartupSnippetID = nil
        safe.sshStartupSnippetMode = .disabled
        safe.sshStartupSnippetAfterReconnect = false
        safe.terminalVariables = []
        safe.portForwards = []
        safe.selectedDisplayIDs = []
        safe.primaryDisplayID = nil
        safe.displayLayoutMode = .automatic
        safe.virtualDisplayOrigins = [:]
        safe.customKeyMappings = []
        safe.isFavorite = false
        safe.autoReconnect = false
        safe.reconnectAfterWake = false
        safe.adminSession = false
        safe.startFullScreen = false
        safe.rdpWindowMode = .fixedWindow
        safe.windowWidth = min(max(input.windowWidth, 640), 16_384)
        safe.windowHeight = min(max(input.windowHeight, 480), 16_384)
        safe.detectedOperatingSystem = ""
        safe.detectedOperatingSystemID = ""
        safe.detectedOperatingSystemLike = ""
        safe.operatingSystemDetectedAt = nil
        safe.group = input.group
        safe.sortIndex = input.sortIndex
        safe.folderOrderPath = input.folderOrderPath
        safe.tags = input.tags
        safe.profileDescription = input.profileDescription
        safe.createdAt = Date(timeIntervalSince1970: 0)
        safe.lastConnectedAt = nil
        return safe
    }

    fileprivate static func exportedAddress(_ profile: ConnectionProfile) -> String {
        profile.connectionType == .serial ? profile.serialDevicePath : profile.host
    }

    fileprivate static func exportedTitle(_ profile: ConnectionProfile, address: String) -> String {
        let normalized = profile.friendlyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((normalized.isEmpty ? address : normalized).prefix(120))
    }

    private static func addressHost(_ host: String, port: Int?) -> String {
        let value = host.contains(":") ? "[\(host)]" : host
        return port.map { "\(value):\($0)" } ?? value
    }

    private static func string(_ value: SelectiveRemoteJSONValue?) -> String? {
        guard case let .string(result) = value else { return nil }
        return result
    }

    private static func applyingOrganization(
        _ data: [String: SelectiveRemoteJSONValue],
        to input: ConnectionProfile,
        published: Bool = false
    ) throws -> ConnectionProfile {
        var result = input
        if let value = data["folder"] {
            guard let folder = string(value), validFolder(folder, published: published) else {
                throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
            }
            result.group = folder
        }
        if let value = data["description"] {
            guard let description = string(value), description.utf8.count <= 2_048,
                  !description.contains(where: { $0.isNewline })
            else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }
            result.profileDescription = description
        }
        if let value = data["tags"] {
            guard case let .array(values) = value else {
                throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord
            }
            let tags = values.compactMap(string)
            guard tags.count == values.count, tags.count <= 24,
                  Set(tags).count == tags.count, tags.allSatisfy(validTag)
            else { throw SelectiveRemoteTeamHostMaterializationError.invalidHostRecord }
            result.tags = tags
        }
        return result
    }

    private static func validName(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !normalized.isEmpty
            && normalized == value
            && value.count <= 120
            && !value.contains(where: { $0.isNewline })
    }

    private static func validTitle(_ value: String) -> Bool {
        validName(value)
    }

    private static func validOptionalName(_ value: String) -> Bool {
        value.isEmpty || validName(value)
    }
    private static func validFolder(_ value: String, published: Bool) -> Bool {
        value.isEmpty || (published ? (try? SelectiveRemoteLegacyResourceMapper.folderComponents(value)) != nil : validOptionalName(value))
    }

    private static func validTag(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !normalized.isEmpty
            && normalized == value
            && value.count <= 64
            && !value.contains(where: { $0.isNewline })
    }

    private static func validAddress(_ value: String) -> Bool {
        validEndpoint(value)
    }

    private static func validEndpoint(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !normalized.isEmpty
            && normalized == value
            && value.utf8.count <= 2_048
            && !value.contains(where: { $0.isNewline })
    }
}

struct SelectiveRemoteTeamHostMaterializationIssue: Identifiable, Equatable {
    enum Category: Equatable {
        case invalidSnapshot
        case invalidHostRecord
        case unknown

        // A materialization error alone is not evidence of an admission or membership problem.
        var allowsDeviceRecovery: Bool { false }
        var allowsTeamManagementRecovery: Bool { false }
    }

    let id: String
    let teamName: String?
    let vaultName: String?
    let category: Category
    let lastAttempt: Date
    let safeDiagnostic: String?
}

enum SelectiveRemoteTeamHostShapeDiagnostic {
    // Only fixed schema field names and aggregate statuses leave this method. Never
    // include record values, record IDs, unknown field names, or decoded profiles.
    private static let knownFields: Set<String> = [
        "title", "address", "username", "connectionType", "profile",
        "folder", "tags", "description", "port", "protocol",
        "secret", "kind", "sourceID", "favorite"
    ]
    private static let hostCore: Set<String> = ["title", "address"]
    private static let nativeCore: Set<String> = [
        "title", "address", "username", "connectionType", "profile"
    ]
    private static let organization: Set<String> = ["folder", "tags", "description"]

    static func describe(_ snapshot: SelectiveRemoteTeamVaultMaterializedSnapshot) -> String {
        guard let document = try? SelectiveRemoteVaultDocument.decode(snapshot.payload) else {
            return "Vault document: schema/record decode failed; no record values shown"
        }
        let hosts = document.records.filter { $0.type == .host }
        let credentials = document.records.filter { $0.type == .credential }
        let snippets = document.records.filter { $0.type == .snippet }
        var lines = [
            "Vault schema v\(SelectiveRemoteVaultDocument.schemaVersion); Host records: \(hosts.count); Credential records: \(credentials.count); Snippet records: \(snippets.count)"
        ]
        for (index, record) in hosts.prefix(8).enumerated() {
            lines.append(recordLine(record, label: "Host \(index + 1)"))
        }
        for (index, record) in credentials.prefix(8).enumerated() {
            lines.append(recordLine(record, label: "Credential \(index + 1)"))
        }
        if hosts.count > 8 || credentials.count > 8 {
            lines.append("Additional records omitted")
        }
        lines.append("Snippet projection: \((try? SelectiveRemoteTeamSnippetMaterializer.materialize(snapshot)) != nil ? "readable" : "invalid")")
        lines.append("Credential projection: \((try? SelectiveRemoteTeamCredentialMaterializer.materialize(snapshot)) != nil ? "readable" : "invalid or Host dependent")")
        return lines.joined(separator: "\n")
    }

    private static func recordLine(_ record: SelectiveRemoteVaultRecord, label: String) -> String {
        guard case let .object(data) = record.data else {
            return "\(label): data is not an object"
        }
        let allKeys = Set(data.keys)
        let keys = SelectiveRemoteVaultBrowserMetadata.coreKeys(data) ?? allKeys
        let visible = allKeys.intersection(knownFields).sorted().joined(separator: ", ")
        let unknownCount = allKeys.subtracting(knownFields).count
        let shape: String
        var validation = ""
        if data["favorite"] != nil,
           SelectiveRemoteVaultBrowserMetadata.coreKeys(data) == nil {
            validation = "favorite metadata has invalid type"
        }
        if record.type == .host {
            let core = keys.subtracting(organization)
            if core == hostCore { shape = "browser" }
            else if core == nativeCore { shape = "native" }
            else { shape = "unsupported" }
            if core == nativeCore {
                if case let .string(encoded)? = data["profile"],
                   encoded.utf8.count <= 512_000,
                   let profileData = Data(selectiveRemoteBase64URL: encoded) {
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    if let profile = try? decoder.decode(ConnectionProfile.self, from: profileData) {
                        var mismatches: [String] = []
                        if profile.id != record.id { mismatches.append("identity") }
                        if case let .string(type)? = data["connectionType"],
                           type != profile.connectionType.rawValue { mismatches.append("connectionType") }
                        if case let .string(username)? = data["username"],
                           username != profile.username { mismatches.append("username") }
                        if case let .string(address)? = data["address"] {
                            if address != SelectiveRemoteTeamHostMaterializer.exportedAddress(profile) {
                                mismatches.append("address")
                            }
                            if case let .string(title)? = data["title"],
                               title != SelectiveRemoteTeamHostMaterializer.exportedTitle(profile, address: address) {
                                mismatches.append("title")
                            }
                        }
                        validation = mismatches.isEmpty ? "profile outer fields match"
                            : "profile outer-field mismatch: \(mismatches.joined(separator: ", "))"
                    } else {
                        validation = "profile JSON decode failed"
                    }
                } else {
                    validation = "profile base64 decode failed"
                }
            }
        } else {
            shape = keys.contains("sourceID") ? "Host-linked" : "standalone"
        }
        let suffix = validation.isEmpty ? "" : "; \(validation)"
        return "\(label): \(shape) shape; fields: [\(visible)]; unknown fields: \(unknownCount); version entries: \(record.version.counters.count)\(suffix)"
    }
}

enum SelectiveRemoteTeamHostWarningCopy {
    static func status(count: Int, english: Bool) -> String? {
        guard count > 0 else { return nil }
        return "\(english ? "Needs attention" : "Требует внимания") · \(count)"
    }

    static func summary(count: Int = 1, english: Bool) -> String {
        if count == 1 {
            return english ? "Hosts from one team could not be displayed" : "Не удалось показать хосты одной команды"
        }
        return english
            ? "Hosts from \(count) Team Vaults could not be displayed"
            : "Не удалось показать хосты из \(count) Team Vaults"
    }

    static func explanation(count: Int = 1, english: Bool) -> String {
        if count == 1 {
            return english
                ? "Selective Remote could not safely read the hosts from one Team Vault, so they are temporarily hidden. Other data was not changed."
                : "Selective Remote не смог безопасно прочитать хосты одного Team Vault, поэтому они временно скрыты. Остальные данные не изменены."
        }
        return english
            ? "Selective Remote could not safely read the hosts from these Team Vaults, so they are temporarily hidden. Other data was not changed."
            : "Selective Remote не смог безопасно прочитать хосты этих Team Vaults, поэтому они временно скрыты. Остальные данные не изменены."
    }

    static func details(english: Bool) -> String {
        "\(summary(english: english))\n\(explanation(english: english))"
    }

    static func category(_ category: SelectiveRemoteTeamHostMaterializationIssue.Category, english: Bool) -> String {
        switch category {
        case .invalidSnapshot:
            english ? "Vault data could not be read safely" : "Не удалось безопасно прочитать данные Vault"
        case .invalidHostRecord:
            english ? "Host data is not in the expected format" : "Данные хостов имеют неожиданный формат"
        case .unknown:
            english ? "The cause could not be determined" : "Причину не удалось определить"
        }
    }
}

@MainActor
final class SelectiveRemoteTeamHostStore: ObservableObject {
    static let shared = SelectiveRemoteTeamHostStore()

    @Published private(set) var hosts: [SelectiveRemoteTeamHost] = []
    @Published private(set) var vaults: [SelectiveRemoteTeamHostVaultContext] = []
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var synchronizedVaultCount = 0
    @Published private(set) var invalidVaultCount = 0
    @Published private(set) var materializationIssues: [SelectiveRemoteTeamHostMaterializationIssue] = []

    private var snapshots: [String: SelectiveRemoteTeamVaultMaterializedSnapshot] = [:]

    init() {}

    func replace(
        with snapshots: [SelectiveRemoteTeamVaultMaterializedSnapshot],
        now: Date = Date()
    ) {
        self.snapshots = Dictionary(
            snapshots.map { (scopeKey(teamID: $0.teamID, vaultID: $0.vaultID), $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        rebuild(now: now)
    }

    func replaceVault(
        with snapshot: SelectiveRemoteTeamVaultMaterializedSnapshot,
        now: Date = Date()
    ) {
        snapshots[scopeKey(teamID: snapshot.teamID, vaultID: snapshot.vaultID)] = snapshot
        rebuild(now: now)
    }

    func removeVault(teamID: UUID, vaultID: UUID, expectedSession: SelectiveRemotePublicationSession? = nil) {
        if let expectedSession, let current = snapshots[scopeKey(teamID: teamID, vaultID: vaultID)]?.publicationSession,
           !current.sameAuthorization(as: expectedSession) { return }
        snapshots.removeValue(forKey: scopeKey(teamID: teamID, vaultID: vaultID)); rebuild(now: Date())
    }

    func session(teamID: UUID, vaultID: UUID) -> SelectiveRemotePublicationSession? {
        snapshots[scopeKey(teamID: teamID, vaultID: vaultID)]?.publicationSession
    }

    func clearInvalidSessions(endpoint: URL?) {
        let kept = snapshots.values.filter { $0.hasValidSession(for: endpoint) }
        if kept.count != snapshots.count { replace(with: Array(kept)) }
    }

    func clear() {
        snapshots = [:]
        hosts = []
        vaults = []
        synchronizedVaultCount = 0
        invalidVaultCount = 0
        materializationIssues = []
        lastUpdatedAt = nil
    }

    private func rebuild(now: Date) {
        var nextHosts: [SelectiveRemoteTeamHost] = []
        var nextVaults: [SelectiveRemoteTeamHostVaultContext] = []
        var invalid = 0
        var issues: [SelectiveRemoteTeamHostMaterializationIssue] = []
        for snapshot in snapshots.values {
            do {
                nextHosts += try SelectiveRemoteTeamHostMaterializer.materialize(snapshot)
                nextVaults.append(.init(
                    id: SelectiveRemoteTeamHostMaterializer.scopedID(
                        teamID: snapshot.teamID,
                        vaultID: snapshot.vaultID,
                        recordID: snapshot.vaultID
                    ),
                    teamID: snapshot.teamID,
                    teamName: snapshot.teamName,
                    role: snapshot.role,
                    vaultID: snapshot.vaultID,
                    vaultName: snapshot.vaultName
                ))
            } catch {
                invalid += 1
                let category: SelectiveRemoteTeamHostMaterializationIssue.Category
                switch error as? SelectiveRemoteTeamHostMaterializationError {
                case .invalidSnapshot: category = .invalidSnapshot
                case .invalidHostRecord: category = .invalidHostRecord
                case nil: category = .unknown
                }
                func safeName(_ value: String) -> String? {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    return !trimmed.isEmpty && trimmed == value && value.count <= 120
                        && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                        ? value : nil
                }
                issues.append(.init(
                    id: scopeKey(teamID: snapshot.teamID, vaultID: snapshot.vaultID),
                    teamName: safeName(snapshot.teamName),
                    vaultName: safeName(snapshot.vaultName),
                    category: category,
                    lastAttempt: now,
                    safeDiagnostic: SelectiveRemoteTeamHostShapeDiagnostic.describe(snapshot)
                ))
            }
        }
        hosts = nextHosts.sorted {
            let left = [$0.teamName, $0.vaultName, $0.profile.friendlyName]
                .map { $0.localizedLowercase }
            let right = [$1.teamName, $1.vaultName, $1.profile.friendlyName]
                .map { $0.localizedLowercase }
            return left == right
                ? $0.recordID.canonicalCloudString < $1.recordID.canonicalCloudString
                : left.lexicographicallyPrecedes(right)
        }
        vaults = nextVaults.sorted {
            [$0.teamName.localizedLowercase, $0.vaultName.localizedLowercase]
                .lexicographicallyPrecedes(
                    [$1.teamName.localizedLowercase, $1.vaultName.localizedLowercase]
                )
        }
        synchronizedVaultCount = snapshots.count - invalid
        invalidVaultCount = invalid
        materializationIssues = issues.sorted { $0.id < $1.id }
        lastUpdatedAt = now
    }

    private func scopeKey(teamID: UUID, vaultID: UUID) -> String {
        "\(teamID.canonicalCloudString)/\(vaultID.canonicalCloudString)"
    }
}

enum SelectiveRemoteTeamHostSortMode: String, CaseIterable, Identifiable {
    case manual
    case nameAscending
    case nameDescending
    case address
    case vault

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: UpdateLocalization.text(ru: "Вручную", en: "Manual")
        case .nameAscending: UpdateLocalization.text(ru: "Название: А–Я", en: "Name: A–Z")
        case .nameDescending: UpdateLocalization.text(ru: "Название: Я–А", en: "Name: Z–A")
        case .address: UpdateLocalization.text(ru: "Адрес", en: "Address")
        case .vault: UpdateLocalization.text(ru: "Хранилище", en: "Vault")
        }
    }

    func comesBefore(_ lhs: SelectiveRemoteTeamHost, _ rhs: SelectiveRemoteTeamHost) -> Bool {
        switch self {
        case .manual:
            if lhs.profile.sortIndex != rhs.profile.sortIndex {
                return lhs.profile.sortIndex < rhs.profile.sortIndex
            }
            return lhs.profile.friendlyName.localizedCaseInsensitiveCompare(
                rhs.profile.friendlyName
            ) == .orderedAscending
        case .nameAscending:
            return lhs.profile.friendlyName.localizedCaseInsensitiveCompare(
                rhs.profile.friendlyName
            ) == .orderedAscending
        case .nameDescending:
            return lhs.profile.friendlyName.localizedCaseInsensitiveCompare(
                rhs.profile.friendlyName
            ) == .orderedDescending
        case .address:
            let addressOrder = lhs.address.localizedCaseInsensitiveCompare(rhs.address)
            if addressOrder != .orderedSame {
                return addressOrder == .orderedAscending
            }
            return lhs.profile.friendlyName.localizedCaseInsensitiveCompare(
                rhs.profile.friendlyName
            ) == .orderedAscending
        case .vault:
            let vaultOrder = lhs.vaultName.localizedCaseInsensitiveCompare(rhs.vaultName)
            if vaultOrder != .orderedSame {
                return vaultOrder == .orderedAscending
            }
            if lhs.vaultID != rhs.vaultID {
                return lhs.vaultID.uuidString < rhs.vaultID.uuidString
            }
            let hostOrder = lhs.profile.friendlyName.localizedCaseInsensitiveCompare(
                rhs.profile.friendlyName
            )
            return hostOrder == .orderedSame
                ? lhs.recordID.uuidString < rhs.recordID.uuidString
                : hostOrder == .orderedAscending
        }
    }
}

enum SelectiveRemoteTeamHostVaultFilter {
    static let preferenceKey = "SelectiveRemote.team-host.vault-filter.v1"

    static func key(for vault: SelectiveRemoteTeamHostVaultContext) -> String {
        SelectiveRemoteTeamVaultFilterState.key(for: vault)
    }

    static func key(for host: SelectiveRemoteTeamHost) -> String {
        SelectiveRemoteTeamVaultFilterState.key(teamID: host.teamID, vaultID: host.vaultID)
    }

    static func decode(_ raw: String) -> Set<String> {
        SelectiveRemoteTeamVaultFilterState.decode(raw)
    }

    static func encode(_ keys: Set<String>) -> String {
        SelectiveRemoteTeamVaultFilterState.encode(keys)
    }

    static func effectiveKeys(
        raw: String, available: [SelectiveRemoteTeamHostVaultContext]
    ) -> Set<String> {
        SelectiveRemoteTeamVaultFilterState.effectiveKeys(raw: raw, available: available)
    }

    static func includes(_ host: SelectiveRemoteTeamHost, selected: Set<String>) -> Bool {
        SelectiveRemoteTeamVaultFilterState.includes(
            teamID: host.teamID, vaultID: host.vaultID, selected: selected
        )
    }

    static func search(
        _ vaults: [SelectiveRemoteTeamHostVaultContext], query: String
    ) -> [SelectiveRemoteTeamHostVaultContext] {
        SelectiveRemoteTeamVaultFilterState.search(vaults, query: query)
    }

    static func selectAllFiltered(
        raw: String, vaults: [SelectiveRemoteTeamHostVaultContext]
    ) -> String {
        SelectiveRemoteTeamVaultFilterState.selectAllFiltered(raw: raw, vaults: vaults)
    }

    static func toggle(raw: String, key: String) -> String {
        SelectiveRemoteTeamVaultFilterState.toggle(raw: raw, key: key)
    }

    static func clearAll() -> String { SelectiveRemoteTeamVaultFilterState.clearAll() }
}

struct SelectiveRemoteTeamVaultFilterControl<Vault: SelectiveRemoteTeamVaultFilterItem>: View {
    let vaults: [Vault]
    @Binding var rawSelection: String
    @State private var isPresented = false
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedVaultKey: String?

    private var selectedKeys: Set<String> {
        SelectiveRemoteTeamVaultFilterState.effectiveKeys(raw: rawSelection, available: vaults)
    }

    private var filteredVaults: [Vault] {
        SelectiveRemoteTeamVaultFilterState.search(vaults, query: searchText)
    }

    private var filteredKeys: [String] {
        filteredVaults.map {
            SelectiveRemoteTeamVaultFilterState.key(
                teamID: $0.teamID, vaultID: $0.vaultID
            )
        }
    }

    private func moveFocus(_ direction: SelectiveRemoteTeamVaultFilterState.FocusDirection) {
        if let next = SelectiveRemoteTeamVaultFilterState.nextFocus(
            current: focusedVaultKey, keys: filteredKeys, direction: direction
        ) {
            focusedVaultKey = next
        } else {
            focusedVaultKey = nil
            searchFocused = true
        }
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                if !selectedKeys.isEmpty {
                    Text("\(selectedKeys.count)")
                        .font(.caption.bold())
                }
            }
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .help(UpdateLocalization.text(ru: "Фильтр Team Vault", en: "Filter Team Vaults"))
        .accessibilityLabel(selectedKeys.isEmpty
            ? UpdateLocalization.text(ru: "Все Vault", en: "All Vaults")
            : UpdateLocalization.text(ru: "Выбрано Vault: \(selectedKeys.count)",
                                      en: "Vaults selected: \(selectedKeys.count)"))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(UpdateLocalization.text(ru: "Хранилища Team", en: "Team Vaults"))
                    .font(.headline)
                TextField(
                    UpdateLocalization.text(ru: "Поиск Vault", en: "Search Vaults"),
                    text: $searchText
                )
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onKeyPress(.downArrow) {
                    moveFocus(.down)
                    return .handled
                }
                .onKeyPress(.escape) {
                    isPresented = false
                    return .handled
                }

                Button {
                    rawSelection = SelectiveRemoteTeamVaultFilterState.clearAll()
                } label: {
                    Label(
                        UpdateLocalization.text(ru: "Все Vault", en: "All Vaults"),
                        systemImage: selectedKeys.isEmpty ? "checkmark.circle.fill" : "circle"
                    )
                }
                .buttonStyle(.plain)

                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(filteredVaults) { vault in
                            let key = SelectiveRemoteTeamVaultFilterState.key(for: vault)
                            Button {
                                rawSelection = SelectiveRemoteTeamVaultFilterState.toggle(
                                    raw: rawSelection, key: key
                                )
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: selectedKeys.contains(key)
                                          ? "checkmark.square.fill" : "square")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(vault.vaultName).fontWeight(.medium)
                                        Text(vault.teamName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(vault.teamName) / \(vault.vaultName)")
                            .accessibilityValue(selectedKeys.contains(key)
                                ? UpdateLocalization.text(ru: "Выбрано", en: "Selected")
                                : UpdateLocalization.text(ru: "Не выбрано", en: "Not selected"))
                            .focused($focusedVaultKey, equals: key)
                            .onKeyPress(.upArrow) {
                                moveFocus(.up)
                                return .handled
                            }
                            .onKeyPress(.downArrow) {
                                moveFocus(.down)
                                return .handled
                            }
                            .onKeyPress(.escape) {
                                isPresented = false
                                return .handled
                            }
                        }
                    }
                }
                .frame(height: 260)

                HStack {
                    Text(UpdateLocalization.text(
                        ru: "Выбрано: \(selectedKeys.count)",
                        en: "Selected: \(selectedKeys.count)"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(UpdateLocalization.text(ru: "Очистить", en: "Clear All")) {
                        rawSelection = SelectiveRemoteTeamVaultFilterState.clearAll()
                    }
                    .disabled(SelectiveRemoteTeamVaultFilterState.decode(rawSelection).isEmpty)
                }
                HStack {
                    Button(UpdateLocalization.text(ru: "Выбрать найденные", en: "Select All Filtered")) {
                        rawSelection = SelectiveRemoteTeamVaultFilterState.selectAllFiltered(
                            raw: rawSelection, vaults: filteredVaults
                        )
                    }
                    .disabled(filteredVaults.isEmpty)
                    Button(UpdateLocalization.text(ru: "Очистить найденные", en: "Clear Filtered")) {
                        rawSelection = SelectiveRemoteTeamVaultFilterState.clearFiltered(
                            raw: rawSelection, vaults: filteredVaults
                        )
                    }
                    .disabled(filteredKeys.allSatisfy { !selectedKeys.contains($0) })
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
            }
            .padding(14)
            .frame(width: 360)
            .onAppear { searchFocused = true }
        }
    }
}

enum SelectiveRemoteTeamHostRequestedAction: Equatable {
    case connect
    case create
    case createFolder
    case duplicate
    case edit
    case delete
    case personalSettings
}

struct SelectiveRemoteTeamHostActionRequest: Equatable {
    let hostID: UUID
    let action: SelectiveRemoteTeamHostRequestedAction
}

private struct SelectiveRemoteTeamHostWarningDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SelectiveRemoteTeamHostStore
    let isRetrying: Bool
    let retryFailed: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(
                SelectiveRemoteTeamHostWarningCopy.summary(
                    count: store.materializationIssues.count, english: UpdateLocalization.usesEnglish
                ),
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.headline)
            .foregroundStyle(.primary)

            Text(SelectiveRemoteTeamHostWarningCopy.explanation(
                count: store.materializationIssues.count, english: UpdateLocalization.usesEnglish
            ))
            .fixedSize(horizontal: false, vertical: true)

            if store.materializationIssues.count > 3 {
                ScrollView {
                    issueRows
                }
                .frame(maxHeight: 240)
            } else {
                issueRows
            }

            if retryFailed {
                Label(UpdateLocalization.text(
                    ru: "Повторная синхронизация не завершилась. Подождите и повторите позже; сведения об ошибке показаны выше.",
                    en: "Sync did not complete. Wait and retry later; the issue details are shown above."
                ), systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            }

            HStack {
                Button(UpdateLocalization.text(ru: "Повторить синхронизацию", en: "Retry Sync"),
                       systemImage: "arrow.clockwise") { onRetry() }
                    .disabled(isRetrying)
                if isRetrying { ProgressView().controlSize(.small) }
                Spacer()
                Button(UpdateLocalization.text(ru: "Закрыть", en: "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 520)
        .onChange(of: store.materializationIssues.count) { _, count in
            if count == 0 { dismiss() }
        }
    }

    private var issueRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.materializationIssues) { issue in
                VStack(alignment: .leading, spacing: 5) {
                    Text(issue.vaultName.map { vault in
                        issue.teamName.map { "\($0) / \(vault)" } ?? vault
                    } ?? UpdateLocalization.text(
                        ru: "Имя хранилища недоступно", en: "Vault name unavailable"
                    ))
                    .font(.headline)
                    Text(SelectiveRemoteTeamHostWarningCopy.category(
                        issue.category, english: UpdateLocalization.usesEnglish
                    ))
                    .foregroundStyle(.secondary)
                    if let diagnostic = issue.safeDiagnostic {
                        Text(diagnostic)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(diagnostic)
                    }
                    Text(UpdateLocalization.text(
                        ru: "Последняя попытка: \(UpdateLocalization.dateTime(issue.lastAttempt))",
                        en: "Last attempt: \(UpdateLocalization.dateTime(issue.lastAttempt))"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

struct SelectiveRemoteTeamHostsView: View {
    @ObservedObject private var publication = SelectiveRemotePublicationPresentation.shared
    @ObservedObject var store: SelectiveRemoteTeamHostStore
    @ObservedObject var model: AppModel
    @ObservedObject private var language = AppLanguageStore.shared
    @Binding var selectedHostID: UUID?
    @Binding var requestedAction: SelectiveRemoteTeamHostActionRequest?
    @Binding var searchText: String
    let route: SelectiveRemoteTeamHostsRoute?
    @ObservedObject private var personalSettingsStore =
        SelectiveRemoteTeamHostPersonalSettingsStore.shared
    let onOpenTerminal: (SelectiveRemoteTeamHost, String, String?) -> Void
    let onOpenSFTP: (SelectiveRemoteTeamHost, String, String?) -> Void
    let onShowPersonal: () -> Void

    @State private var warningDetailsPresented = false
    @State private var warningRetryInProgress = false
    @State private var warningRetryFailed = false
    @FocusState private var warningButtonFocused: Bool
    @State private var username = ""
    @State private var password = ""
    @State private var gatewayPassword = ""
    @State private var connectionFieldsHostID: UUID?
    @State private var editorRequest: SelectiveRemoteTeamHostEditorRequest?
    @State private var personalSettingsHost: SelectiveRemoteTeamHost?
    @State private var hostPendingDeletion: SelectiveRemoteTeamHost?
    @State private var isMutating = false
    @State private var mutationMessage: SelectiveRemoteTeamHostMutationMessage?
    @State private var teamHostDropTargetID: String?
    @State private var selectedFolder = ""
    @State private var newFolderName = ""
    @State private var showsFolderCreator = false
    @AppStorage("SelectiveRemote.team-host.navigator-visible.v1", store: NativeCloudWorkspace.current.defaults)
    private var hostNavigatorVisible = true
    @AppStorage("SelectiveRemote.team-host.detail-visible.v1", store: NativeCloudWorkspace.current.defaults)
    private var hostDetailVisible = true
    @AppStorage("SelectiveRemote.team-host.display-mode.v1", store: NativeCloudWorkspace.current.defaults)
    private var displayMode = ProfileCollectionDisplayMode.list
    @AppStorage("SelectiveRemote.team-host.sort-mode.v1", store: NativeCloudWorkspace.current.defaults)
    private var sortMode = SelectiveRemoteTeamHostSortMode.manual
    @AppStorage(SelectiveRemoteTeamHostVaultFilter.preferenceKey, store: NativeCloudWorkspace.current.defaults)
    private var selectedVaultsRaw = ""
    @State private var expandedTeamIDs = Set(
        (NativeCloudWorkspace.current.defaults.stringArray(
            forKey: "SelectiveRemote.team-host.expanded-teams.v1"
        ) ?? []).compactMap { UUID(uuidString: $0) }
    )
    @State private var expandedFolderKeys = Set(
        NativeCloudWorkspace.current.defaults.stringArray(
            forKey: "SelectiveRemote.team-host.expanded-folders.v1"
        ) ?? []
    )
    @AppStorage("SelectiveRemote.cloud.endpoint.v1", store: NativeCloudWorkspace.current.defaults) private var endpoint = SelectiveRemoteCloudEndpoint.production
    @AppStorage("SelectiveRemote.cloud.device-id.v1", store: NativeCloudWorkspace.current.defaults) private var storedDeviceID = ""

    private let identityManager = SelectiveRemoteTeamDeviceIdentityManager()

    private func retryHiddenTeamHosts() {
        guard !warningRetryInProgress else { return }
        warningRetryInProgress = true
        warningRetryFailed = false
        Task { @MainActor in
            defer { warningRetryInProgress = false }
            do {
                let report = try await SelectiveRemoteTeamVaultAutoSync.shared
                    .synchronizeConfiguredAccountNow()
                warningRetryFailed = report.failures > 0 || !store.materializationIssues.isEmpty
            } catch {
                warningRetryFailed = true
            }
        }
    }

    private var selectedHost: SelectiveRemoteTeamHost? {
        store.hosts.first { $0.id == selectedHostID && (route?.contains($0) ?? true) }
    }

    private var writableVaults: [SelectiveRemoteTeamHostVaultContext] {
        store.vaults.filter {
            (route?.includes(teamID: $0.teamID, vaultID: $0.vaultID) ?? true) &&
                !SelectiveRemotePublicationPresentation.shared.isPublished(teamID: $0.teamID, vaultID: $0.vaultID) &&
                SelectiveRemoteTeamHostDocumentMutation.isWritable(role: $0.role)
        }
    }

    private var folderNames: [String] {
        Array(Set(vaultFilteredHosts.map { $0.profile.group }))
            .sorted { folderTitle($0).localizedCaseInsensitiveCompare(folderTitle($1)) == .orderedAscending }
    }

    private var vaultFilteredHosts: [SelectiveRemoteTeamHost] {
        if let route { return store.hosts.filter(route.contains) }
        let selected = SelectiveRemoteTeamHostVaultFilter.effectiveKeys(
            raw: selectedVaultsRaw, available: store.vaults
        )
        return store.hosts.filter {
            SelectiveRemoteTeamHostVaultFilter.includes($0, selected: selected)
        }
    }

    private var teamIDs: [UUID] {
        Array(Set(visibleHosts.map(\.teamID))).sorted { left, right in
            let leftName = store.hosts.first(where: { $0.teamID == left })?.teamName ?? ""
            let rightName = store.hosts.first(where: { $0.teamID == right })?.teamName ?? ""
            return leftName.localizedCaseInsensitiveCompare(rightName) == .orderedAscending
        }
    }

    private func teamName(_ teamID: UUID) -> String {
        store.hosts.first(where: { $0.teamID == teamID })?.teamName
            ?? UpdateLocalization.text(ru: "Команда", en: "Team")
    }

    private func folders(in teamID: UUID) -> [String] {
        SelectiveRemoteHostFolderOrganizer.visibleFolderPaths(
            profiles: visibleHosts.filter { $0.teamID == teamID }.map(\.profile)
        )
    }

    private func outlineItems(in teamID: UUID) -> [SelectiveRemoteTeamHostOutlineItem] {
        SelectiveRemoteTeamHostOutlineItem.roots(
            teamID: teamID,
            hosts: visibleHosts.filter { $0.teamID == teamID },
            areInIncreasingOrder: { lhs, rhs in teamHostComesBefore(lhs, rhs) }
        )
    }

    private var visibleHosts: [SelectiveRemoteTeamHost] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return vaultFilteredHosts.filter { host in
            (selectedFolder.isEmpty || host.profile.group == selectedFolder) && host.matchesSearch(query)
        }
        .sorted { lhs, rhs in teamHostComesBefore(lhs, rhs) }
    }

    var body: some View {
        GeometryReader { available in
          let catalogVisible = SelectiveRemoteHostCatalogLayout.showsCatalog(
              preference: hostNavigatorVisible,
              availableWidth: available.size.width,
              detailVisible: hostDetailVisible
          )
          HSplitView {
            if catalogVisible {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(SelectiveRemoteWorkspaceChrome.accent.opacity(0.14))
                            Image(systemName: "person.3.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(SelectiveRemoteWorkspaceChrome.accentStrong)
                        }
                        .frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("TEAM VAULT")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .tracking(1.3)
                                .foregroundStyle(SelectiveRemoteWorkspaceChrome.accentStrong)
                            Text(route?.title ?? UpdateLocalization.text(
                                ru: "Все командные хосты",
                                en: "All Team Hosts"
                            ))
                            .font(.headline)
                            .lineLimit(1)
                            Text(UpdateLocalization.text(
                                ru: "Команды, папки и быстрый выбор",
                                en: "Teams, folders, and quick selection"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(route == nil ? store.hosts.count : vaultFilteredHosts.count)")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(SelectiveRemoteWorkspaceChrome.accentStrong)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                SelectiveRemoteWorkspaceChrome.accent.opacity(0.11),
                                in: Capsule()
                            )
                        Button {
                            hostDetailVisible.toggle()
                        } label: {
                            Image(systemName: "sidebar.right")
                        }
                        .buttonStyle(.borderless)
                        .help(hostDetailVisible
                            ? UpdateLocalization.text(
                                ru: "Свернуть карточку Team Host",
                                en: "Collapse Team Host details"
                            )
                            : UpdateLocalization.text(
                                ru: "Показать карточку Team Host",
                                en: "Show Team Host details"
                            )
                        )
                        Button {
                            hostDetailVisible = true
                            hostNavigatorVisible = false
                        } label: {
                            Image(systemName: "sidebar.left")
                        }
                        .buttonStyle(.borderless)
                        .help(UpdateLocalization.text(
                            ru: "Свернуть список Team Hosts",
                            en: "Collapse Team Host list"
                        ))
                    }
                    .padding(16)
                    .background(SelectiveRemoteWorkspaceChrome.accent.opacity(0.035))
                    teamHostNavigatorToolbar
                    Divider()

                    if store.hosts.isEmpty {
                        ContentUnavailableView(
                            UpdateLocalization.text(
                                ru: "Team Hosts пока не синхронизированы",
                                en: "Team Hosts have not synchronized yet"
                            ),
                            systemImage: "person.2.slash",
                            description: Text(UpdateLocalization.text(
                                ru: "Разблокируйте приложение и дождитесь безопасного Team Vault sync.",
                                en: "Unlock the app and wait for a safe Team Vault sync."
                            ))
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contextMenu { teamHostEmptySpaceContextMenu }
                    } else if visibleHosts.isEmpty {
                        ContentUnavailableView(
                            UpdateLocalization.text(ru: "Team Hosts не найдены", en: "No Team Hosts Found"),
                            systemImage: "line.3.horizontal.decrease",
                            description: Text(UpdateLocalization.text(
                                ru: "Измените поиск, папку или фильтр Vault.",
                                en: "Change the search, folder or Vault filter."
                            ))
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contextMenu { teamHostEmptySpaceContextMenu }
                    } else {
                        teamHostNavigatorCollection
                    }

                    Divider()
                    HStack(spacing: 8) {
                        if let lastUpdatedAt = store.lastUpdatedAt {
                            Label {
                                Text(lastUpdatedAt, style: .time)
                            } icon: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                        }
                        Spacer()
                        Menu {
                            Button(UpdateLocalization.text(ru: "Все папки", en: "All Folders")) {
                                selectedFolder = ""
                            }
                            Divider()
                            ForEach(folderNames.filter { !$0.isEmpty }, id: \.self) { folder in
                                Button(folder) { selectedFolder = folder }
                            }
                        } label: {
                            Label(
                                selectedFolder.isEmpty
                                    ? UpdateLocalization.text(ru: "Все папки", en: "All Folders")
                                    : selectedFolder,
                                systemImage: "line.3.horizontal.decrease.circle"
                            )
                        }

                        if let warning = SelectiveRemoteTeamHostWarningCopy.status(
                            count: store.invalidVaultCount,
                            english: UpdateLocalization.usesEnglish
                        ) {
                            Button {
                                warningDetailsPresented = true
                            } label: {
                                Label(warning, systemImage: "exclamationmark.triangle.fill")
                            }
                            .buttonStyle(.bordered)
                            .focused($warningButtonFocused)
                            .accessibilityLabel(warning)
                            .help(UpdateLocalization.text(
                                ru: "Показать причину и безопасные действия",
                                en: "Show the cause and safe actions"
                            ))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                }
                .frame(
                    minWidth: 290,
                    idealWidth: 350,
                    maxWidth: hostDetailVisible ? 440 : .infinity
                )
            }

            if hostDetailVisible || !hostNavigatorVisible {
                Group {
                    if let host = selectedHost {
                        hostDetail(host)
                    } else {
                        ContentUnavailableView(
                            UpdateLocalization.text(ru: "Выберите Team Host", en: "Select a Team Host"),
                            systemImage: "person.2"
                        )
                    }
                }
                .frame(
                    minWidth: SelectiveRemoteSplitColumnLayout.detailMinimumWidth(
                        preferred: 480,
                        availableWidth: available.size.width,
                        leadingVisible: catalogVisible,
                        leadingMinimumWidth: 290
                    ),
                    maxWidth: .infinity, maxHeight: .infinity
                )
                .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
                    if !hostNavigatorVisible || available.size.width < 760 {
                        Button {
                            hostNavigatorVisible = true
                            if available.size.width < 760 {
                                hostDetailVisible = false
                            }
                        } label: {
                            Label(
                                UpdateLocalization.text(ru: "Командные хосты", en: "Team Hosts"),
                                systemImage: "sidebar.left"
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(.horizontal, 10)
                        .padding(.top, 7)
                        .help(UpdateLocalization.text(
                            ru: "Показать список командных хостов",
                            en: "Show Team Host list"
                        ))
                    }
                }
            }
          }
        }
        .safeAreaInset(edge: .bottom) {
            let keys = route.map { target in
                Set(store.vaults.filter { target.includes(teamID: $0.teamID, vaultID: $0.vaultID) }
                    .map(SelectiveRemoteTeamHostVaultFilter.key(for:)))
            } ?? SelectiveRemoteTeamHostVaultFilter.effectiveKeys(raw: selectedVaultsRaw, available: store.vaults)
            SelectiveRemotePublishedFolderStrip(type: "host", selectedVaultKeys: keys)
        }
        .onAppear {
            normalizeSelection()
            restoreOrInitializeExpansion()
            handleRequestedAction()
        }
        .onChange(of: requestedAction) { _, _ in
            handleRequestedAction()
        }
        .onChange(of: selectedVaultsRaw) { _, _ in
            if !selectedFolder.isEmpty && !folderNames.contains(selectedFolder) {
                selectedFolder = ""
            }
        }
        .onChange(of: store.hosts.map { "\($0.id.uuidString):\($0.profile.group)" }) { _, _ in
            normalizeSelection()
            sanitizeExpansion()
        }
        .onChange(of: expandedTeamIDs) { _, value in
            guard route == nil else { return }
            NativeCloudWorkspace.current.defaults.set(
                value.map(\.canonicalCloudString).sorted(),
                forKey: "SelectiveRemote.team-host.expanded-teams.v1"
            )
        }
        .onChange(of: expandedFolderKeys) { _, value in
            guard route == nil else { return }
            NativeCloudWorkspace.current.defaults.set(
                value.sorted(),
                forKey: "SelectiveRemote.team-host.expanded-folders.v1"
            )
        }
        .onChange(of: selectedHostID) { _, id in
            if connectionFieldsHostID != id { resetConnectionFields() }
        }
        .sheet(item: $editorRequest) { request in
            SelectiveRemoteTeamHostEditorView(request: request) { profile, credentials in
                mutate(
                    request.host.map {
                        .update(recordID: $0.recordID, profile: profile, credentials: credentials)
                    } ?? .create(profile, credentials),
                    context: request.context,
                    selectedRecordID: profile.id
                )
            }
        }
        .sheet(isPresented: $showsFolderCreator) {
            VStack(alignment: .leading, spacing: 14) {
                Label(UpdateLocalization.text(ru: "Новая папка", en: "New Folder"), systemImage: "folder.badge.plus")
                    .font(.title2.bold())
                Text(UpdateLocalization.text(
                    ru: "Выбранный Team Host будет перемещён в новую папку этого Vault.",
                    en: "The selected Team Host will move into a new folder in this Vault."
                ))
                .foregroundStyle(.secondary)
                TextField(UpdateLocalization.text(ru: "Название папки", en: "Folder Name"), text: $newFolderName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel")) { showsFolderCreator = false }
                    Button(UpdateLocalization.text(ru: "Создать и переместить", en: "Create and Move")) {
                        createFolderForSelectedHost()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(SelectiveRemoteHostFolderPath.normalize(newFolderName).isEmpty)
                }
            }
            .padding(24)
            .frame(minWidth: 440)
        }
        .sheet(item: $personalSettingsHost, onDismiss: resetConnectionFields) { host in
            SelectiveRemoteTeamHostPersonalSettingsView(
                host: host,
                endpoint: endpoint,
                store: personalSettingsStore
            )
        }
        .sheet(isPresented: $warningDetailsPresented, onDismiss: {
            warningButtonFocused = true
        }) {
            SelectiveRemoteTeamHostWarningDetailsView(
                store: store,
                isRetrying: warningRetryInProgress,
                retryFailed: warningRetryFailed,
                onRetry: retryHiddenTeamHosts
            )
        }
        .confirmationDialog(
            UpdateLocalization.text(ru: "Удалить Team Host?", en: "Delete Team Host?"),
            isPresented: Binding(
                get: { hostPendingDeletion != nil },
                set: { if !$0 { hostPendingDeletion = nil } }
            ),
            presenting: hostPendingDeletion
        ) { host in
            Button(
                UpdateLocalization.text(ru: "Удалить", en: "Delete"),
                role: .destructive
            ) {
                if let context = context(for: host) {
                    mutate(
                        .delete(recordID: host.recordID),
                        context: context,
                        selectedRecordID: nil
                    )
                }
                hostPendingDeletion = nil
            }
            Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), role: .cancel) {}
        } message: { host in
            Text(host.profile.friendlyName)
        }
        .alert(item: $mutationMessage) { value in
            Alert(
                title: Text(value.isError
                    ? UpdateLocalization.text(ru: "Team Host не изменён", en: "Team Host Not Changed")
                    : UpdateLocalization.text(ru: "Team Host обновлён", en: "Team Host Updated")
                ),
                message: Text(value.text),
                dismissButton: .default(Text("OK"))
            )
        }
        .overlay {
            if isMutating {
                ZStack {
                    Color.black.opacity(0.12)
                    ProgressView(UpdateLocalization.text(
                        ru: "Шифрование и синхронизация…",
                        en: "Encrypting and synchronizing…"
                    ))
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .ignoresSafeArea()
            }
        }
    }

    private var teamHostNavigatorToolbar: some View {
        VStack(spacing: 9) {
            Picker("", selection: Binding(
                get: { "team" },
                set: { value in
                    if value == "personal" { onShowPersonal() }
                }
            )) {
                Text(HostScopeLabels.personal)
                    .tag("personal")
                Text(HostScopeLabels.team)
                    .tag("team")
            }
            .pickerStyle(.segmented)
            .id(language.selection)
            .labelsHidden()

            HStack(spacing: 8) {
            SelectiveRemoteMeasuredPriorityToolbar {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        UpdateLocalization.text(
                            ru: "Поиск командных хостов",
                            en: "Search Team Hosts"
                        ),
                        text: $searchText
                    )
                    .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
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
                    ForEach(writableVaults) { vault in
                        Button("\(vault.teamName) / \(vault.vaultName)") {
                            editorRequest = .init(context: vault, host: nil)
                        }
                    }
                } label: {
                    SelectiveRemoteCompactAddMenuLabel()
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(writableVaults.isEmpty || isMutating)
                .help(UpdateLocalization.text(
                    ru: "Добавить Host в Team Vault",
                    en: "Add a Host to a Team Vault"
                ))

                ProfileCollectionDisplayModePicker(selection: $displayMode)

                Menu {
                    Picker(
                        UpdateLocalization.text(ru: "Сортировка", en: "Sort"),
                        selection: $sortMode
                    ) {
                        ForEach(SelectiveRemoteTeamHostSortMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .help(UpdateLocalization.text(
                    ru: "Сортировка Team Hosts",
                    en: "Sort Team Hosts"
                ))
              }
            } priority: {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(writableVaults) { vault in
                            Button("\(vault.teamName) / \(vault.vaultName)") {
                                editorRequest = .init(context: vault, host: nil)
                            }
                        }
                    } label: { SelectiveRemoteCompactAddMenuLabel() }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(writableVaults.isEmpty || isMutating)
                    ProfileCollectionDisplayModePicker(selection: $displayMode)
                    Menu {
                        Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"), selection: $sortMode) {
                            ForEach(SelectiveRemoteTeamHostSortMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .help(UpdateLocalization.text(ru: "Сортировка Team Hosts", en: "Sort Team Hosts"))
                }
            } primary: {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(writableVaults) { vault in
                            Button("\(vault.teamName) / \(vault.vaultName)") {
                                editorRequest = .init(context: vault, host: nil)
                            }
                        }
                    } label: { SelectiveRemoteCompactAddMenuLabel() }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(writableVaults.isEmpty || isMutating)
                    Menu {
                        Picker(UpdateLocalization.text(ru: "Вид", en: "View"), selection: $displayMode) {
                            ForEach(ProfileCollectionDisplayMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                        Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"), selection: $sortMode) {
                            ForEach(SelectiveRemoteTeamHostSortMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .help(UpdateLocalization.text(ru: "Действия с Team Hosts", en: "Team Host actions"))
                }
            } overflow: {
                Menu {
                    if !writableVaults.isEmpty {
                        Menu(UpdateLocalization.text(ru: "Новый Host", en: "New Host")) {
                            ForEach(writableVaults) { vault in
                                Button("\(vault.teamName) / \(vault.vaultName)") {
                                    editorRequest = .init(context: vault, host: nil)
                                }
                            }
                        }
                    }
                    Picker(UpdateLocalization.text(ru: "Вид", en: "View"), selection: $displayMode) {
                        ForEach(ProfileCollectionDisplayMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    Picker(UpdateLocalization.text(ru: "Сортировка", en: "Sort"), selection: $sortMode) {
                        ForEach(SelectiveRemoteTeamHostSortMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .help(UpdateLocalization.text(ru: "Действия с Team Hosts", en: "Team Host actions"))
            }
            if route == nil {
                SelectiveRemoteTeamVaultFilterControl(
                    vaults: store.vaults, rawSelection: $selectedVaultsRaw
                )
            }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var teamHostNavigatorCollection: some View {
        if displayMode == .list {
            List {
                ForEach(teamIDs, id: \.self) { teamID in
                    DisclosureGroup(isExpanded: expansionBinding(for: teamID)) {
                        SelectiveRemotePersistentOutlineRows(
                            items: outlineItems(in: teamID),
                            children: \.children,
                            expandedIDs: $expandedFolderKeys
                        ) { item in
                            switch item.kind {
                            case let .folder(path, name):
                                let targetID = teamHostFolderDropTargetID(
                                    teamID: teamID,
                                    path: path
                                )
                                Label(name, systemImage: path.isEmpty ? "tray" : "folder")
                                    .contextMenu {
                                        Button(CloudAccessLocalization.text("Кто имеет доступ…", "Who has access…"), systemImage: "person.crop.circle.badge.checkmark") {
                                            AccessResourceEntry.showPublishedFolder(teamID: teamID, path: path, type: "host")
                                        }
                                    }
                                    .draggable(teamFolderDragValue(teamID: teamID, path: path))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .background {
                                        teamHostDropHighlight(for: targetID)
                                    }
                                    .dropDestination(for: String.self) { values, location in
                                        setTeamHostDropTarget(nil)
                                        return moveTeamItem(
                                            values, toFolder: path, targetTeamID: teamID,
                                            beforeFolder: location.y < 12 ? path : nil
                                        )
                                    } isTargeted: { isTargeted in
                                        setTeamHostDropTarget(isTargeted ? targetID : nil)
                                    }
                            case let .host(host):
                                let targetID = teamHostHostDropTargetID(host.id)
                                SelectiveRemoteDraggableHostCard(
                                    identity: SelectiveRemoteHostDragIdentity.teamHost(host.id).value,
                                    navigationScope: "team-catalog",
                                    previewTitle: host.profile.friendlyName,
                                    select: {
                                        if selectedHostID != host.id { selectedHostID = host.id }
                                    },
                                    activate: { connectFromCard(host) }
                                ) {
                                    hostRow(host)
                                }
                                    .tag(host.id)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .contentShape(Rectangle())
                                    .focusEffectDisabled()
                                    .contextMenu { teamHostContextMenu(host) }
                                    .overlay(alignment: .top) {
                                        teamHostInsertionIndicator(for: targetID)
                                    }
                                    .dropDestination(for: String.self) { values, _ in
                                        setTeamHostDropTarget(nil)
                                        return moveTeamItem(
                                            values,
                                            toFolder: host.profile.group,
                                            targetTeamID: teamID,
                                            before: host.id
                                        )
                                    } isTargeted: { isTargeted in
                                        setTeamHostDropTarget(isTargeted ? targetID : nil)
                                    }
                            }
                        }
                    } label: {
                        let targetID = teamHostTeamDropTargetID(teamID)
                        Label(teamName(teamID), systemImage: "person.3.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .background {
                                teamHostDropHighlight(for: targetID)
                            }
                            .dropDestination(for: String.self) { values, _ in
                                setTeamHostDropTarget(nil)
                                return moveTeamItem(values, toFolder: "", targetTeamID: teamID)
                            } isTargeted: { isTargeted in
                                setTeamHostDropTarget(isTargeted ? targetID : nil)
                            }
                    }
                }
            }
            .listStyle(.sidebar)
            .id("team-host-list-\(displayMode.rawValue)-\(hostDetailVisible)")
            .contextMenu { teamHostEmptySpaceContextMenu }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(teamIDs, id: \.self) { teamID in
                        Label(teamName(teamID), systemImage: "person.3.fill")
                            .font(.headline)
                        ForEach(folders(in: teamID), id: \.self) { folder in
                            VStack(alignment: .leading, spacing: 8) {
                                Label(
                                    folderTitle(folder),
                                    systemImage: folder.isEmpty ? "tray" : "folder"
                                )
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .draggable(teamFolderDragValue(teamID: teamID, path: folder))

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 190), spacing: 10)],
                                    spacing: 10
                                ) {
                                    ForEach(visibleHosts.filter {
                                        $0.teamID == teamID && $0.profile.group == folder
                                    }) { host in
                                        SelectiveRemoteDraggableHostCard(
                                            identity: SelectiveRemoteHostDragIdentity.teamHost(host.id).value,
                                            navigationScope: "team-catalog",
                                            previewTitle: host.profile.friendlyName,
                                            select: {
                                                if selectedHostID != host.id { selectedHostID = host.id }
                                            },
                                            activate: { connectFromCard(host) }
                                        ) {
                                            teamHostGridCard(host)
                                        }
                                        .contextMenu { teamHostContextMenu(host) }
                                        .overlay(alignment: .top) {
                                            teamHostInsertionIndicator(
                                                for: teamHostHostDropTargetID(host.id)
                                            )
                                        }
                                        .dropDestination(for: String.self) { values, _ in
                                            setTeamHostDropTarget(nil)
                                            return moveTeamItem(
                                                values,
                                                toFolder: host.profile.group,
                                                targetTeamID: teamID,
                                                before: host.id
                                            )
                                        } isTargeted: { isTargeted in
                                            setTeamHostDropTarget(
                                                isTargeted
                                                    ? teamHostHostDropTargetID(host.id)
                                                    : nil
                                            )
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .background {
                                teamHostDropHighlight(
                                    for: teamHostFolderDropTargetID(
                                        teamID: teamID, path: folder
                                    )
                                )
                            }
                            .dropDestination(for: String.self) { values, location in
                                setTeamHostDropTarget(nil)
                                return moveTeamItem(
                                    values, toFolder: folder, targetTeamID: teamID,
                                    beforeFolder: location.y < 12 ? folder : nil
                                )
                            } isTargeted: { isTargeted in
                                setTeamHostDropTarget(
                                    isTargeted
                                        ? teamHostFolderDropTargetID(
                                            teamID: teamID, path: folder
                                        ) : nil
                                )
                            }
                        }
                    }
                }
                .padding(12)
            }
            .contextMenu { teamHostEmptySpaceContextMenu }
        }
    }

    @ViewBuilder
    private var teamHostEmptySpaceContextMenu: some View {
        if !writableVaults.isEmpty && !isMutating {
            Menu(UpdateLocalization.text(ru: "Новый Host", en: "New Host")) {
                ForEach(writableVaults) { vault in
                    Button("\(vault.teamName) / \(vault.vaultName)") {
                        editorRequest = .init(context: vault, host: nil)
                    }
                }
            }
            if let host = selectedHost,
               host.publication == nil && SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
                Button(UpdateLocalization.text(ru: "Новая папка", en: "New Folder"), systemImage: "folder.badge.plus") {
                    newFolderName = ""
                    showsFolderCreator = true
                }
            }
        }
    }

    private func createFolderForSelectedHost() {
        guard let host = selectedHost,
              let context = context(for: host),
              SelectiveRemoteTeamHostDocumentMutation.isWritable(role: context.role),
              !isMutating
        else { return }
        let component = SelectiveRemoteHostFolderPath.normalize(newFolderName)
        guard !component.isEmpty else { return }
        var profile = host.profile
        profile.group = SelectiveRemoteHostFolderPath.normalize(
            [selectedFolder, component].filter { !$0.isEmpty }.joined(separator: "/")
        )
        mutate(.organize([.init(recordID: host.recordID, profile: profile,
                                expectedModifiedAt: host.modifiedAt)]),
               context: context, selectedRecordID: host.recordID)
        showsFolderCreator = false
    }

    private func teamHostGridCard(_ host: SelectiveRemoteTeamHost) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Image(systemName: host.profile.connectionType.systemImage)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                Spacer()
                if selectedHostID == host.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            Text(host.profile.friendlyName)
                .font(.headline)
                .lineLimit(2)
            Text(host.address)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(host.vaultName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .padding(12)
        .selectiveRemoteWorkspaceSurface(
            cornerRadius: 12,
            selected: selectedHostID == host.id
        )
        .contentShape(Rectangle())
    }

    private func teamHostComesBefore(
        _ lhs: SelectiveRemoteTeamHost,
        _ rhs: SelectiveRemoteTeamHost
    ) -> Bool {
        sortMode.comesBefore(lhs, rhs)
    }

    private func handleRequestedAction() {
        guard let request = requestedAction,
              let host = store.hosts.first(where: { $0.id == request.hostID })
        else { return }
        if request.action != .connect { selectedHostID = host.id }
        hostDetailVisible = true
        switch request.action {
        case .connect:
            connectFromCard(host)
        case .create:
            if let context = context(for: host),
               SelectiveRemoteTeamHostDocumentMutation.isWritable(role: context.role) {
                editorRequest = .newDraft(in: host.profile.group, context: context)
            }
        case .createFolder:
            if host.publication == nil && SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
                newFolderName = ""
                showsFolderCreator = true
            }
        case .duplicate:
            if let context = context(for: host),
               SelectiveRemoteTeamHostDocumentMutation.isWritable(role: context.role) {
                editorRequest = .duplicateDraft(profile: host.profile, context: context)
            }
        case .edit:
            if host.publication != nil {
                AccessResourceEntry.showPublished(host.publication, title: host.profile.friendlyName, kind: .host, section: .edit)
            } else if SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role),
               let context = context(for: host) {
                editorRequest = .init(context: context, host: host)
            }
        case .delete:
            if host.publication == nil && SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
                hostPendingDeletion = host
            }
        case .personalSettings:
            personalSettingsHost = host
        }
        requestedAction = nil
    }

    private func hostRow(_ host: SelectiveRemoteTeamHost) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                host.profile.friendlyName,
                systemImage: host.profile.connectionType.systemImage
            )
            .font(.headline)
            HStack(spacing: 5) {
                Text(host.teamName)
                Text("·")
                Text(host.vaultName)
                Text("·")
                Text(host.profile.connectionType.title)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(host.address)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if !host.profile.tags.isEmpty {
                Text(host.profile.tags.map { "#\($0)" }.joined(separator: " "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .selectiveRemoteWorkspaceSurface(
            cornerRadius: 11,
            selected: selectedHostID == host.id
        )
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func teamHostContextMenu(_ host: SelectiveRemoteTeamHost) -> some View {
        Button(CloudAccessLocalization.text("Поделиться / Кто имеет доступ…", "Share / Who has access…"), systemImage: "person.crop.circle.badge.checkmark") {
            AccessResourceEntry.showPublished(host.publication, title: host.profile.friendlyName, kind: .host)
        }
        Button(
            UpdateLocalization.text(ru: "Открыть карточку", en: "Open Details"),
            systemImage: "sidebar.right"
        ) {
            revealTeamHost(host)
        }
        if host.profile.connectionType == .rdp {
            Button(
                UpdateLocalization.text(ru: "Подключить RDP", en: "Connect RDP"),
                systemImage: "display"
            ) {
                connectFromContextMenu(host)
            }
        } else {
            Button(
                UpdateLocalization.text(ru: "Открыть терминал", en: "Open Terminal"),
                systemImage: "terminal"
            ) {
                connectFromContextMenu(host)
            }
        }
        if host.profile.connectionType == .ssh {
            Button(
                UpdateLocalization.text(ru: "Открыть SFTP", en: "Open SFTP"),
                systemImage: "folder.badge.gearshape"
            ) {
                openSFTPFromContextMenu(host)
            }
        }
        Divider()
        Button(
            UpdateLocalization.text(ru: "Мои настройки", en: "My Settings"),
            systemImage: "person.crop.circle.badge.gearshape"
        ) {
            revealTeamHost(host)
            personalSettingsHost = host
        }
        if host.publication != nil {
            Button(CloudAccessLocalization.text("Изменить…", "Edit…"), systemImage: "pencil") {
                AccessResourceEntry.showPublished(host.publication, title: host.profile.friendlyName, kind: .host, section: .edit)
            }
            Button(CloudAccessLocalization.text("Переместить…", "Move…"), systemImage: "folder") {
                AccessResourceEntry.showPublished(host.publication, title: host.profile.friendlyName, kind: .host, section: .move)
            }
        }
        if host.publication == nil && SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
            Button(
                UpdateLocalization.text(ru: "Изменить", en: "Edit"),
                systemImage: "pencil"
            ) {
                revealTeamHost(host)
                if let context = context(for: host) {
                    editorRequest = .init(context: context, host: host)
                }
            }
            Button(
                UpdateLocalization.text(ru: "Удалить", en: "Delete"),
                systemImage: "trash",
                role: .destructive
            ) {
                revealTeamHost(host)
                hostPendingDeletion = host
            }
        }
    }

    private func revealTeamHost(_ host: SelectiveRemoteTeamHost) {
        selectedHostID = host.id
        hostDetailVisible = true
        resetConnectionFields()
    }

    private func contextMenuUsername(for host: SelectiveRemoteTeamHost) -> String {
        let preferred = personalSettingsStore.settings(
            for: host,
            endpoint: endpoint
        ).preferredUsername
        return preferred.isEmpty ? host.profile.username : preferred
    }

    private func connectPublished(_ host: SelectiveRemoteTeamHost, sftp: Bool = false) {
        Task { @MainActor in
            do {
                try await publication.performHostConnection(host) { credentials in
                    let user = contextMenuUsername(for: host)
                    if sftp { onOpenSFTP(host, user, credentials.password) }
                    else if host.profile.connectionType == .rdp {
                        var profile = personalSettingsStore.appliedProfile(for: host, endpoint: endpoint); profile.username = user
                        model.connectTeamHost(profile, password: credentials.password!, gatewayPassword: credentials.gatewayPassword ?? "")
                    } else { onOpenTerminal(host, user, credentials.password) }
                }
            } catch {
                let alert = NSAlert(); alert.messageText = CloudAccessLocalization.text("Подключение требует доступной части SECRET", "Connecting requires an available SECRET part")
                alert.informativeText = CloudAccessLocalization.text("Обновите публикацию и проверьте право раскрытия учётных данных для этого Mac.", "Refresh the publication and verify this Mac's permission to reveal the required credentials."); alert.runModal()
            }
        }
    }

    private func connectFromContextMenu(_ host: SelectiveRemoteTeamHost) {
        if host.publication != nil { connectPublished(host); return }
        let resolvedUsername = contextMenuUsername(for: host)
        if host.profile.connectionType == .rdp {
            var profile = personalSettingsStore.appliedProfile(
                for: host,
                endpoint: endpoint
            )
            profile.username = resolvedUsername
            model.connectTeamHost(
                profile,
                password: host.credentials.password ?? "",
                gatewayPassword: host.credentials.gatewayPassword ?? ""
            )
        } else {
            onOpenTerminal(host, resolvedUsername, host.credentials.password)
        }
    }

    private func openSFTPFromContextMenu(_ host: SelectiveRemoteTeamHost) {
        if host.publication != nil { connectPublished(host, sftp: true); return }
        onOpenSFTP(
            host,
            contextMenuUsername(for: host),
            host.credentials.password
        )
    }

    private func teamHostTeamDropTargetID(_ teamID: UUID) -> String {
        "team:\(teamID.canonicalCloudString)"
    }

    private func teamHostFolderDropTargetID(teamID: UUID, path: String) -> String {
        "folder:\(teamID.canonicalCloudString):\(SelectiveRemoteHostFolderPath.normalize(path))"
    }

    private func teamHostHostDropTargetID(_ hostID: UUID) -> String {
        "host:\(hostID.canonicalCloudString)"
    }

    @ViewBuilder
    private func teamHostDropHighlight(for targetID: String) -> some View {
        if teamHostDropTargetID == targetID {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(0.14))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1)
                }
        }
    }

    @ViewBuilder
    private func teamHostInsertionIndicator(for targetID: String) -> some View {
        if teamHostDropTargetID == targetID {
            Capsule()
                .fill(Color.accentColor)
                .frame(height: 3)
                .padding(.horizontal, 4)
                .shadow(color: Color.accentColor.opacity(0.45), radius: 3)
                .accessibilityHidden(true)
        }
    }

    private func setTeamHostDropTarget(_ targetID: String?) {
        guard teamHostDropTargetID != targetID else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            teamHostDropTargetID = targetID
        }
    }

    private func folderTitle(_ folder: String) -> String {
        folder.isEmpty
            ? UpdateLocalization.text(ru: "Без папки", en: "No Folder")
            : folder
    }

    private func hostDetail(_ host: SelectiveRemoteTeamHost) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: host.profile.connectionType.systemImage)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 54, height: 54)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(host.profile.friendlyName)
                            .font(.title2.bold())
                        Text(host.address)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(
                        UpdateLocalization.text(ru: "Мои настройки", en: "My Settings"),
                        systemImage: "person.crop.circle.badge.gearshape"
                    ) {
                        personalSettingsHost = host
                    }
                    if host.publication == nil && SelectiveRemoteTeamHostDocumentMutation.isWritable(role: host.role) {
                        Button(
                            UpdateLocalization.text(ru: "Изменить", en: "Edit"),
                            systemImage: "pencil"
                        ) {
                            if let context = context(for: host) {
                                editorRequest = .init(context: context, host: host)
                            }
                        }
                        .disabled(isMutating)
                        Button(
                            UpdateLocalization.text(ru: "Удалить", en: "Delete"),
                            systemImage: "trash",
                            role: .destructive
                        ) {
                            hostPendingDeletion = host
                        }
                        .disabled(isMutating)
                    }
                    Text(roleTitle(host.role))
                        .font(.caption.bold())
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.secondary.opacity(0.12), in: Capsule())
                }

                GroupBox(UpdateLocalization.text(ru: "Общий ресурс", en: "Shared Resource")) {
                    VStack(alignment: .leading, spacing: 9) {
                        LabeledContent(UpdateLocalization.text(ru: "Команда", en: "Team"), value: host.teamName)
                        LabeledContent("Vault", value: host.vaultName)
                        LabeledContent(
                            UpdateLocalization.text(ru: "Папка", en: "Folder"),
                            value: folderTitle(host.profile.group)
                        )
                        if !host.profile.tags.isEmpty {
                            LabeledContent(
                                UpdateLocalization.text(ru: "Теги", en: "Tags"),
                                value: host.profile.tags.map { "#\($0)" }.joined(separator: " ")
                            )
                        }
                        if !host.profile.profileDescription.isEmpty {
                            LabeledContent(
                                UpdateLocalization.text(ru: "Описание", en: "Description"),
                                value: host.profile.profileDescription
                            )
                        }
                        LabeledContent(
                            UpdateLocalization.text(ru: "Ревизия", en: "Revision"),
                            value: "\(host.revision)"
                        )
                        LabeledContent(
                            UpdateLocalization.text(ru: "Поколение ключа", en: "Key Generation"),
                            value: "\(host.keyGeneration)"
                        )
                    }
                    .padding(6)
                }

                GroupBox(UpdateLocalization.text(ru: "Подключение", en: "Connection")) {
                    VStack(alignment: .leading, spacing: 12) {
                        if host.profile.connectionType == .ssh
                            || host.profile.connectionType == .telnet {
                            LabeledContent(
                                UpdateLocalization.text(ru: "Порт", en: "Port"),
                                value: "\(host.profile.sshPort)"
                            )
                        }
                        if host.publication != nil {
                            if host.profile.connectionType == .rdp || host.profile.connectionType == .ssh {
                                LabeledContent(UpdateLocalization.text(ru: "Пользователь", en: "Username"), value: contextMenuUsername(for: host))
                                Text(UpdateLocalization.text(ru: "При подключении Mac проверит текущее право и расшифрует требуемую часть SECRET.", en: "On connect, this Mac checks current authorization and decrypts the required SECRET part."))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                        if host.profile.connectionType == .rdp
                            || host.profile.connectionType == .ssh {
                            TextField(
                                UpdateLocalization.text(ru: "Пользователь", en: "Username"),
                                text: $username
                            )
                            .textFieldStyle(.roundedBorder)
                        }
                        if host.profile.connectionType == .rdp
                            || host.profile.connectionType == .ssh {
                            SecureField(
                                host.profile.connectionType == .rdp
                                    ? UpdateLocalization.text(
                                        ru: "Пароль RDP (общий или временный)",
                                        en: "RDP Password (shared or temporary)"
                                    )
                                    : UpdateLocalization.text(
                                        ru: "Пароль SSH (общий или временный)",
                                        en: "SSH Password (shared or temporary)"
                                    ),
                                text: $password
                            )
                            .textFieldStyle(.roundedBorder)
                        }
                        if host.profile.connectionType == .rdp,
                           !host.profile.gatewayHost.isEmpty {
                            SecureField(
                                UpdateLocalization.text(
                                    ru: "Пароль Gateway (общий или временный)",
                                    en: "Gateway Password (shared or temporary)"
                                ),
                                text: $gatewayPassword
                            )
                            .textFieldStyle(.roundedBorder)
                        }
                        }

                        HStack {
                            if host.profile.connectionType == .rdp,
                               model.isSessionRunning(profileID: host.id) {
                                Button(
                                    UpdateLocalization.text(ru: "Отключить", en: "Disconnect"),
                                    role: .destructive
                                ) {
                                    model.disconnect(profileID: host.id)
                                }
                            } else {
                                Button(
                                    connectionButtonTitle(host.profile.connectionType),
                                    systemImage: host.profile.connectionType == .rdp
                                        ? "play.fill"
                                        : "terminal"
                                ) {
                                    connect(host)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(
                                    !publication.connectionEnabled(host, temporaryPassword: password)
                                )
                            }
                            if host.profile.connectionType == .ssh {
                                Button(
                                    UpdateLocalization.text(ru: "Открыть SFTP", en: "Open SFTP"),
                                    systemImage: "folder.badge.gearshape"
                                ) {
                                    if host.publication != nil { connectPublished(host, sftp: true) }
                                    else { onOpenSFTP(host, username, password.isEmpty ? nil : password) }
                                    password = host.credentials.password ?? ""
                                    gatewayPassword = host.credentials.gatewayPassword ?? ""
                                }
                            }
                            Spacer()
                        }

                        if host.publication == nil { Label(
                            UpdateLocalization.text(
                                ru: "Общие пароли приходят из зашифрованного Team Vault. Изменить или удалить их могут Owner, Admin и Editor через карточку Host; временно введённое значение не сохраняется.",
                                en: "Shared passwords come from the encrypted Team Vault. Owners, Admins, and Editors can change or remove them in the Host editor; a temporary override is not saved."
                            ),
                            systemImage: "lock.shield"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(24)
        }
    }

    private func context(
        for host: SelectiveRemoteTeamHost
    ) -> SelectiveRemoteTeamHostVaultContext? {
        store.vaults.first {
            $0.teamID == host.teamID && $0.vaultID == host.vaultID
        }
    }

    private func mutate(
        _ change: SelectiveRemoteTeamHostMutationChange,
        context: SelectiveRemoteTeamHostVaultContext,
        selectedRecordID: UUID?,
        changesAncestry: Bool = false
    ) {
        guard !SelectiveRemotePublicationPresentation.shared.isPublished(teamID: context.teamID, vaultID: context.vaultID) else { SelectiveRemotePublicationPresentation.shared.showReadOnly(); return }
        guard !isMutating else { return }
        isMutating = true
        let pendingDelivery = Result {
            guard let owner = store.session(teamID: context.teamID, vaultID: context.vaultID)
            else { throw SelectiveRemoteCloudError.authenticationRequired }
            return try SelectiveRemoteTeamMutationDelivery(endpoint: endpoint, deviceID: resolvedDeviceID(), owner: owner)
        }
        Task { @MainActor in
            defer { isMutating = false }
            do {
                let delivery = try pendingDelivery.get()
                guard let owner = delivery.owner else { throw SelectiveRemoteCloudError.authenticationRequired }
                let boundClient = SelectiveRemoteCloudAPIClient(boundPublicationSession: owner)
                try delivery.check(currentEndpoint: endpoint, currentDeviceID: resolvedDeviceID())
                let url = delivery.endpoint
                let outcome = try await AccessMoveDecision.perform(
                    changesAncestry: changesAncestry,
                    decide: {
                        try await AccessMoveDecision.fetch(
                            teamID: context.teamID, vaultID: context.vaultID,
                            endpoint: url, client: boundClient,
                            changesAncestry: true
                        )
                    },
                    persist: {
                        try delivery.check(currentEndpoint: endpoint, currentDeviceID: resolvedDeviceID())
                        let identity = try await identityManager.identity(endpoint: url, deviceID: delivery.deviceID)
                        try delivery.check(currentEndpoint: endpoint, currentDeviceID: resolvedDeviceID())
                        let service = try SelectiveRemoteTeamHostMutationService(
                            remote: boundClient, snapshots: SelectiveRemoteTeamVaultFileSnapshotStore(), session: owner)
                        return try await service.apply(change, to: context, endpoint: url, identity: identity)
                    }
                )
                guard let snapshot = outcome.result else {
                    let explanation = outcome.decision.explanation ?? CloudAccessLocalization.text(
                        "Перенос не сохранён.", "The move was not saved."
                    )
                    mutationMessage = .init(text: explanation, isError: true)
                    return
                }
                let boundSnapshot = try delivery.bind(snapshot)
                try delivery.commit(currentEndpoint: endpoint, currentDeviceID: resolvedDeviceID()) {
                    store.replaceVault(with: boundSnapshot)
                    if let selectedRecordID {
                        selectedHostID = SelectiveRemoteTeamHostMaterializer.scopedID(
                            teamID: context.teamID,
                            vaultID: context.vaultID,
                            recordID: selectedRecordID
                        )
                    } else {
                        selectedHostID = nil
                    }
                    mutationMessage = .init(
                        text: UpdateLocalization.text(
                            ru: "Зашифрованная Team Vault ревизия синхронизирована.",
                            en: "The encrypted Team Vault revision was synchronized."
                        ),
                        isError: false
                    )
                }
            } catch {
                mutationMessage = .init(text: error.localizedDescription, isError: true)
            }
        }
    }

    private func teamFolderDragValue(teamID: UUID, path: String) -> String {
        guard !path.isEmpty else { return "" }
        let vaults = Set(store.hosts.filter {
            $0.teamID == teamID &&
            ($0.profile.group == path || $0.profile.group.hasPrefix(path + "/"))
        }.map(\.vaultID))
        guard vaults.count == 1, let vaultID = vaults.first else { return "" }
        return SelectiveRemoteHostDragIdentity.teamFolder(
            vaultID: vaultID, path: path
        ).value
    }

    private func moveTeamItem(
        _ values: [String],
        toFolder rawFolder: String,
        targetTeamID: UUID,
        beforeFolder: String? = nil,
        before targetID: UUID? = nil
    ) -> Bool {
        guard !isMutating, let value = values.first else { return false }
        if value.hasPrefix("team-folder:") {
            let suffix = String(value.dropFirst("team-folder:".count))
            guard suffix.count > 37,
                  let vaultID = UUID(uuidString: String(suffix.prefix(36))),
                  suffix[suffix.index(suffix.startIndex, offsetBy: 36)] == ":"
            else { return false }
            let source = String(suffix.dropFirst(37))
            guard let host = store.hosts.first(where: {
                $0.vaultID == vaultID && $0.teamID == targetTeamID
                    && ($0.profile.group == source
                        || $0.profile.group.hasPrefix(source + "/"))
            }), let context = context(for: host),
                  SelectiveRemoteTeamHostDocumentMutation.isWritable(role: context.role)
            else { return false }
            let parent = beforeFolder == nil ? rawFolder
                : rawFolder.split(separator: "/").dropLast().joined(separator: "/")
            let scopedHosts = store.hosts.filter {
                $0.teamID == host.teamID && $0.vaultID == vaultID
            }
            let paths = scopedHosts.map { $0.profile.group }
            guard parent.isEmpty || paths.contains(where: {
                $0 == parent || $0.hasPrefix(parent + "/")
            }) else { return false }
            guard let arranged = try? SelectiveRemoteHostFolderOrganizer.move(
                profiles: scopedHosts.map(\.profile), folder: source,
                toParent: parent, before: beforeFolder
            ) else { return false }
            let updates = zip(scopedHosts, arranged).compactMap { current, profile in
                current.profile == profile ? nil
                    : SelectiveRemoteTeamHostOrganizationUpdate(
                        recordID: current.recordID, profile: profile,
                        expectedModifiedAt: current.modifiedAt
                    )
            }
            guard !updates.isEmpty else { return false }
            sortMode = .manual
            mutate(.organize(updates), context: context, selectedRecordID: host.recordID,
                   changesAncestry: updates.contains { update in
                       scopedHosts.first(where: { $0.recordID == update.recordID })?.profile.group != update.profile.group
                   })
            return true
        }
        guard !isMutating,
              value.hasPrefix("team-host:"),
              let hostID = UUID(uuidString: String(value.dropFirst("team-host:".count))),
              let host = store.hosts.first(where: { $0.id == hostID }),
              host.teamID == targetTeamID,
              let context = context(for: host),
              SelectiveRemoteTeamHostDocumentMutation.isWritable(role: context.role)
        else { return false }
        guard let plan = SelectiveRemoteTeamHostMovePlan.make(
            hosts: store.hosts, sourceID: hostID,
            targetTeamID: targetTeamID, toFolder: rawFolder,
            before: targetID
        ) else {
            if SelectiveRemoteTeamHostMovePlan.crossesVault(
                hosts: store.hosts, sourceID: hostID,
                targetTeamID: targetTeamID, toFolder: rawFolder,
                before: targetID
            ) {
                mutationMessage = .init(text: UpdateLocalization.text(
                    ru: "Папка находится в другом Team Vault. Перенос Host между Vaults не поддерживается.",
                    en: "This folder is in another Team Vault. Moving a Host between Vaults is not supported."
                ), isError: true)
            }
            return false
        }
        sortMode = .manual
        mutate(.organize(plan.updates), context: context,
               selectedRecordID: plan.selectedRecordID,
               changesAncestry: plan.updates.contains { update in
                   store.hosts.first(where: { $0.recordID == update.recordID && $0.vaultID == context.vaultID })?.profile.group != update.profile.group
               })
        return true
    }

    private func resolvedDeviceID() -> UUID {
        if let value = UUID(uuidString: storedDeviceID),
           value.isSelectiveRemoteCloudUUID {
            return value
        }
        let value = UUID()
        storedDeviceID = value.canonicalCloudString
        return value
    }

    private func expansionBinding(for teamID: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedTeamIDs.contains(teamID) },
            set: { expanded in
                if expanded { expandedTeamIDs.insert(teamID) }
                else { expandedTeamIDs.remove(teamID) }
            }
        )
    }

    private func restoreOrInitializeExpansion() {
        if let route {
            expandedTeamIDs.insert(route.teamID)
            expandedFolderKeys.formUnion(teamFolderIDs(outlineItems(in: route.teamID)))
            return
        }
        let defaults = NativeCloudWorkspace.current.defaults
        let teamKey = "SelectiveRemote.team-host.expanded-teams.v1"
        let folderKey = "SelectiveRemote.team-host.expanded-folders.v1"
        if defaults.object(forKey: teamKey) == nil {
            expandedTeamIDs = Set(store.hosts.map(\.teamID))
        }
        if defaults.object(forKey: folderKey) == nil {
            expandedFolderKeys = Set(teamIDs.flatMap { teamID in
                teamFolderIDs(outlineItems(in: teamID))
            })
        }
        sanitizeExpansion()
    }

    private func sanitizeExpansion() {
        let validTeams = Set(store.hosts.map(\.teamID))
        expandedTeamIDs.formIntersection(validTeams)
        let validFolders = Set(teamIDs.flatMap { teamID in
            teamFolderIDs(outlineItems(in: teamID))
        })
        expandedFolderKeys.formIntersection(validFolders)
    }

    private func teamFolderIDs(_ items: [SelectiveRemoteTeamHostOutlineItem]) -> [String] {
        items.flatMap { item -> [String] in
            guard let children = item.children else { return [] }
            return [item.id] + teamFolderIDs(children)
        }
    }

    private func connectFromCard(_ host: SelectiveRemoteTeamHost) {
        if selectedHostID != host.id { selectedHostID = host.id }
        if connectionFieldsHostID != host.id { resetConnectionFields() }
        connect(host)
    }

    private func connect(_ host: SelectiveRemoteTeamHost) {
        if host.publication != nil { connectPublished(host); return }
        var profile = personalSettingsStore.appliedProfile(
            for: host,
            endpoint: endpoint
        )
        profile.username = username
        if profile.connectionType == .rdp {
            model.connectTeamHost(
                profile,
                password: password,
                gatewayPassword: gatewayPassword
            )
        } else {
            onOpenTerminal(host, username, password.isEmpty ? nil : password)
        }
        password = selectedHost?.credentials.password ?? ""
        gatewayPassword = selectedHost?.credentials.gatewayPassword ?? ""
    }

    private func normalizeSelection() {
        if let selectedHost {
            if connectionFieldsHostID != selectedHost.id { resetConnectionFields() }
            return
        }
        if let route {
            selectedHostID = store.hosts.first {
                route.contains($0) && (route.hostID == nil || $0.id == route.hostID)
            }?.id
        } else {
            selectedHostID = store.hosts.first?.id
        }
        resetConnectionFields()
    }

    private func resetConnectionFields() {
        username = selectedHost.map {
            personalSettingsStore.settings(for: $0, endpoint: endpoint).preferredUsername
        } ?? ""
        password = selectedHost?.credentials.password ?? ""
        gatewayPassword = selectedHost?.credentials.gatewayPassword ?? ""
        connectionFieldsHostID = selectedHostID
    }

    private func roleTitle(_ role: SelectiveRemoteCloudTeamRole) -> String {
        role.displayRoleTitle()
    }

    private func connectionButtonTitle(_ type: ConnectionType) -> String {
        switch type {
        case .rdp: UpdateLocalization.text(ru: "Подключить RDP", en: "Connect RDP")
        case .ssh: UpdateLocalization.text(ru: "Открыть SSH", en: "Open SSH")
        case .telnet: UpdateLocalization.text(ru: "Открыть Telnet", en: "Open Telnet")
        case .serial: UpdateLocalization.text(ru: "Открыть Serial", en: "Open Serial")
        }
    }
}
