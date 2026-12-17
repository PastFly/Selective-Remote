import CryptoKit
import Foundation

struct CommunitySignedUpdate: Equatable, Sendable {
    let manifest: SelectiveRemoteUpdateManifest
    let sha256: String
    let byteCount: Int64
    let storageEpoch: Int
    let bundleIdentifier: String
}

enum CommunityUpdateConfiguration: Sendable {
    case unconfigured
    case configured(CommunityUpdateTrust)
    case invalid
}

struct CommunityUpdateTrust: Equatable, Sendable {
    let feedURL: URL
    let prereleaseFeedURL: URL?
    let bundleIdentifier: String
    let storageEpoch: Int
    private let publicKey: Data

    private static let keyMetadata = "SelectiveRemoteCommunityUpdatePublicKey"
    private static let stableFeedMetadata = "SelectiveRemoteCommunityUpdateFeedURL"
    private static let prereleaseFeedMetadata = "SelectiveRemoteCommunityPrereleaseUpdateFeedURL"
    private static let storageEpochMetadata = "SelectiveRemoteCommunityUpdateStorageEpoch"

    private struct Envelope: Decodable {
        let payload: String
        let signature: String
    }

    private struct Payload: Decodable {
        let schemaVersion: Int
        let purpose: String
        let bundleIdentifier: String
        let channel: UpdateChannel
        let version: String
        let build: Int
        let releaseVersion: String?
        let minimumMacOS: String
        let downloadURL: URL
        let sha256: String
        let byteCount: Int64
        let storageEpoch: Int
        let releaseNotesURL: URL?
        let releaseNotesHistoryURL: URL?
        let releaseNotesHistoryENURL: URL?
    }

    init?(
        publicKey: Data,
        feedURL: URL,
        prereleaseFeedURL: URL? = nil,
        bundleIdentifier: String,
        storageEpoch: Int
    ) {
        guard publicKey.count == 32,
              (try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)) != nil,
              Self.isSecureURL(feedURL),
              prereleaseFeedURL.map(Self.isSecureURL) ?? true,
              !bundleIdentifier.isEmpty,
              storageEpoch > 0
        else { return nil }
        self.publicKey = publicKey
        self.feedURL = feedURL
        self.prereleaseFeedURL = prereleaseFeedURL
        self.bundleIdentifier = bundleIdentifier
        self.storageEpoch = storageEpoch
    }

    static func configuration(in bundle: Bundle = .main) -> CommunityUpdateConfiguration {
        let info = bundle.infoDictionary ?? [:]
        guard [keyMetadata, stableFeedMetadata, prereleaseFeedMetadata, storageEpochMetadata]
            .contains(where: { info[$0] != nil })
        else { return .unconfigured }
        guard let key = info[keyMetadata] as? String,
              let publicKey = Data(base64Encoded: key), publicKey.base64EncodedString() == key,
              let feed = info[stableFeedMetadata] as? String,
              let feedURL = URL(string: feed),
              let identifier = bundle.bundleIdentifier,
              let storageEpoch = info[storageEpochMetadata] as? Int
        else { return .invalid }

        let prereleaseURL: URL?
        if let value = info[prereleaseFeedMetadata] {
            guard let feed = value as? String, let url = URL(string: feed) else { return .invalid }
            prereleaseURL = url
        } else {
            prereleaseURL = nil
        }
        guard let trust = CommunityUpdateTrust(
            publicKey: publicKey,
            feedURL: feedURL,
            prereleaseFeedURL: prereleaseURL,
            bundleIdentifier: identifier,
            storageEpoch: storageEpoch
        ) else { return .invalid }
        return .configured(trust)
    }

    func verifiedUpdate(from data: Data, channel: UpdateChannel) throws -> CommunitySignedUpdate {
        let decoder = JSONDecoder()
        guard data.count <= 64 * 1024,
              let envelope = try? decoder.decode(Envelope.self, from: data),
              let payloadBytes = Data(base64Encoded: envelope.payload),
              let signature = Data(base64Encoded: envelope.signature),
              signature.count == 64,
              let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              verifier.isValidSignature(signature, for: payloadBytes),
              let payload = try? decoder.decode(Payload.self, from: payloadBytes),
              payload.schemaVersion == 1,
              payload.purpose == "selective-remote-community-update",
              payload.bundleIdentifier == bundleIdentifier,
              payload.channel == channel,
              payload.storageEpoch == storageEpoch,
              payload.build > 0,
              payload.byteCount > 0,
              payload.sha256.utf8.count == 64,
              payload.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              Self.isValidMinimumMacOS(payload.minimumMacOS),
              Self.isSecureURL(payload.downloadURL),
              payload.downloadURL.pathExtension.lowercased() == "dmg",
              [payload.releaseNotesURL, payload.releaseNotesHistoryURL, payload.releaseNotesHistoryENURL]
                  .compactMap({ $0 }).allSatisfy(Self.isSecureURL)
        else { throw UpdateServiceError.invalidResponse }

        let manifest = SelectiveRemoteUpdateManifest(
            version: payload.version,
            build: payload.build,
            downloadURL: payload.downloadURL,
            releaseNotesURL: payload.releaseNotesURL,
            releaseNotesHistoryURL: payload.releaseNotesHistoryURL,
            releaseNotesHistoryENURL: payload.releaseNotesHistoryENURL,
            minimumMacOS: payload.minimumMacOS,
            releaseVersion: payload.releaseVersion
        )
        return CommunitySignedUpdate(
            manifest: manifest,
            sha256: payload.sha256,
            byteCount: payload.byteCount,
            storageEpoch: payload.storageEpoch,
            bundleIdentifier: bundleIdentifier
        )
    }

    static func isSecureURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
            && url.user == nil && url.password == nil && url.fragment == nil
            && (url.port.map { (1...65535).contains($0) } ?? true)
    }

    private static func isValidMinimumMacOS(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            part.utf8.allSatisfy { (48...57).contains($0) }
                && (part.count == 1 || part.first != "0")
                && Int(part) != nil
        }
    }
}
