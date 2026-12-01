import CryptoKit
import Foundation
import Testing
@testable import SelectiveRemote

struct CommunityUpdateTrustTests {
    private struct Payload: Encodable {
        var schemaVersion = 1
        var purpose = "selective-remote-community-update"
        var bundleIdentifier = "local.selectiveremote"
        var channel = UpdateChannel.stable
        var version = "0.32.13"
        var build = 176
        var releaseVersion: String?
        var minimumMacOS = "15.0"
        var downloadURL = "https://updates.example.invalid/SelectiveRemote-0.32.13-arm64.dmg"
        var sha256 = String(repeating: "a", count: 64)
        var byteCount: Int64 = 41_200_000
        var storageEpoch = 1
    }

    private let stableURL = URL(string: "https://updates.example.invalid/stable.json")!
    private let prereleaseURL = URL(string: "https://updates.example.invalid/prerelease.json")!
    private let supportedMac = OperatingSystemVersion(majorVersion: 15, minorVersion: 7, patchVersion: 0)

    private func trust(
        key: Curve25519.Signing.PrivateKey,
        storageEpoch: Int = 1
    ) throws -> CommunityUpdateTrust {
        try #require(CommunityUpdateTrust(
            publicKey: key.publicKey.rawRepresentation,
            feedURL: stableURL,
            prereleaseFeedURL: prereleaseURL,
            bundleIdentifier: "local.selectiveremote",
            storageEpoch: storageEpoch
        ))
    }

    private func signedFeed(
        _ payload: Payload,
        key: Curve25519.Signing.PrivateKey,
        replacingPayloadWith replacement: Payload? = nil
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bytes = try encoder.encode(payload)
        let signature = try key.signature(for: bytes)
        let wrappedBytes = try replacement.map { try encoder.encode($0) } ?? bytes
        return try encoder.encode([
            "payload": wrappedBytes.base64EncodedString(),
            "signature": signature.base64EncodedString()
        ])
    }

    private func response(_ url: URL, data: Data = Data(), status: Int = 200) -> (Data, URLResponse) {
        (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    @Test func signedStableUpdateWorksWithoutDeveloperID() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let payload = Payload()
        let feed = try signedFeed(payload, key: key)
        let result = try await UpdateService.check(
            feedURL: nil,
            allowsInAppInstallation: false,
            currentVersion: "0.32.12",
            currentBuild: 175,
            currentMacOS: supportedMac,
            communityConfiguration: .configured(try trust(key: key)),
            load: { request in
                let url = try #require(request.url)
                #expect(url == stableURL)
                return response(url, data: feed)
            }
        )

        guard case let .communityAvailable(update) = result else {
            Issue.record("Expected a signed Community update")
            return
        }
        #expect(update.manifest.version == payload.version)
        #expect(update.manifest.build == payload.build)
        #expect(update.sha256 == payload.sha256)
        #expect(update.byteCount == payload.byteCount)
        #expect(update.storageEpoch == payload.storageEpoch)
        #expect(update.bundleIdentifier == payload.bundleIdentifier)
    }

    @Test func tamperedPayloadBlocksUnpinnedAndOfficialFallback() async throws {
        let key = Curve25519.Signing.PrivateKey()
        var changed = Payload()
        changed.byteCount -= 1
        let feed = try signedFeed(Payload(), key: key, replacingPayloadWith: changed)
        let trust = try trust(key: key)
        await #expect(throws: UpdateServiceError.self) {
            try await UpdateService.check(
                feedURL: URL(string: "https://updates.example.invalid/official.json"),
                allowsInAppInstallation: true,
                currentVersion: "0.32.12",
                currentBuild: 175,
                currentMacOS: supportedMac,
                communityConfiguration: .configured(trust),
                load: { request in
                    let url = try #require(request.url)
                    #expect(url == stableURL)
                    return response(url, data: feed)
                }
            )
        }
    }

    @Test func signedFeedRejectsInvalidBindingsAndArtifactMetadata() throws {
        let key = Curve25519.Signing.PrivateKey()
        let trust = try trust(key: key)
        let wrongKey = Curve25519.Signing.PrivateKey()
        let wrongSignature = try signedFeed(Payload(), key: wrongKey)
        #expect(throws: UpdateServiceError.self) {
            try trust.verifiedUpdate(from: wrongSignature, channel: .stable)
        }

        let invalidEdits: [(inout Payload) -> Void] = [
            { $0.schemaVersion = 2 },
            { $0.purpose = "other-payload" },
            { $0.bundleIdentifier = "local.other-app" },
            { $0.channel = .prerelease },
            { $0.storageEpoch = 2 },
            { $0.byteCount = 0 },
            { $0.sha256 = "not-a-digest" },
            { $0.downloadURL = "http://updates.example.invalid/update.dmg" },
            { $0.downloadURL = "https://trusted.example.invalid@other.example.invalid/update.dmg" },
            { $0.downloadURL = "https://updates.example.invalid/update.zip?name=update.dmg" },
            { $0.minimumMacOS = "15.any" }
        ]
        for edit in invalidEdits {
            var payload = Payload()
            edit(&payload)
            let feed = try signedFeed(payload, key: key)
            #expect(throws: UpdateServiceError.self) {
                try trust.verifiedUpdate(from: feed, channel: .stable)
            }
        }
    }

    @Test func signedCandidatesUseChannelSemanticVersionCompatibilityAndBuildFloor() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let trust = try trust(key: key)
        var beta = Payload(channel: .prerelease, version: "0.32.14", build: 177)
        beta.releaseVersion = "0.32.14-beta.1"
        let stable = try signedFeed(Payload(), key: key)
        let newerBeta = try signedFeed(beta, key: key)
        beta.minimumMacOS = "16.0"
        let incompatibleBeta = try signedFeed(beta, key: key)
        let betaWithLowerBuild = try signedFeed(Payload(
            channel: .prerelease, version: "0.32.14", build: 175,
            releaseVersion: "0.32.14-beta.1"
        ), key: key)

        func check(_ channel: UpdateChannel, prerelease: Data) async throws -> UpdateCheckResult {
            try await UpdateService.check(
                feedURL: nil,
                channel: channel,
                allowsInAppInstallation: false,
                currentVersion: "0.32.12",
                currentBuild: 175,
                currentMacOS: supportedMac,
                communityConfiguration: .configured(trust),
                load: { request in
                    let url = try #require(request.url)
                    if url == stableURL { return response(url, data: stable) }
                    #expect(url == prereleaseURL)
                    #expect(channel == .prerelease)
                    return response(url, data: prerelease)
                }
            )
        }
        let preferredBeta = try trust.verifiedUpdate(from: newerBeta, channel: .prerelease)
        let preferredStable = try trust.verifiedUpdate(from: stable, channel: .stable)
        #expect(try await check(.prerelease, prerelease: newerBeta) == .communityAvailable(preferredBeta))
        #expect(try await check(.stable, prerelease: newerBeta) == .communityAvailable(preferredStable))
        #expect(try await check(.prerelease, prerelease: incompatibleBeta) == .communityAvailable(preferredStable))
        #expect(try await check(.prerelease, prerelease: betaWithLowerBuild) == .communityAvailable(preferredStable))
    }

    @Test func optionalPrereleaseNotFoundUsesSignedStable() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let trust = try trust(key: key)
        let stable = try signedFeed(Payload(), key: key)
        let expected = try trust.verifiedUpdate(from: stable, channel: .stable)
        let result = try await UpdateService.check(
            feedURL: nil, channel: .prerelease, allowsInAppInstallation: false,
            currentVersion: "0.32.12", currentBuild: 175, currentMacOS: supportedMac,
            communityConfiguration: .configured(trust),
            load: { request in
                let url = try #require(request.url)
                if url == stableURL { return response(url, data: stable) }
                #expect(url == prereleaseURL)
                return response(url, status: 404)
            }
        )
        #expect(result == .communityAvailable(expected))
    }

    @Test func stableNotFoundAndMalformedPrereleaseFailClosed() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let trust = try trust(key: key)
        let stable = try signedFeed(Payload(), key: key)

        await #expect(throws: UpdateServiceError.self) {
            try await UpdateService.check(
                feedURL: nil, channel: .prerelease, allowsInAppInstallation: false,
                currentVersion: "0.32.12", currentBuild: 175, currentMacOS: supportedMac,
                communityConfiguration: .configured(trust),
                load: { request in
                    let url = try #require(request.url)
                    #expect(url == stableURL)
                    return response(url, status: 404)
                }
            )
        }

        await #expect(throws: UpdateServiceError.self) {
            try await UpdateService.check(
                feedURL: nil, channel: .prerelease, allowsInAppInstallation: false,
                currentVersion: "0.32.12", currentBuild: 175, currentMacOS: supportedMac,
                communityConfiguration: .configured(trust),
                load: { request in
                    let url = try #require(request.url)
                    if url == stableURL { return response(url, data: stable) }
                    #expect(url == prereleaseURL)
                    return response(url, data: stable)
                }
            )
        }
    }

    @Test func currentSignedFeedDoesNotRequestLegacyDiscovery() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let trust = try trust(key: key)
        let feed = try signedFeed(Payload(), key: key)
        let result = try await UpdateService.check(
            feedURL: nil, allowsInAppInstallation: false,
            currentVersion: "0.32.13", currentBuild: 176, currentMacOS: supportedMac,
            communityConfiguration: .configured(trust),
            load: { request in
                let url = try #require(request.url)
                #expect(url == stableURL)
                return response(url, data: feed)
            }
        )
        #expect(result == .upToDate)
    }

    @Test func newerIncompatibleSignedFeedKeepsMinimumMacOS() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let trust = try trust(key: key)
        let feed = try signedFeed(Payload(minimumMacOS: "16.0"), key: key)
        let expected = try trust.verifiedUpdate(from: feed, channel: .stable)
        let result = try await UpdateService.check(
            feedURL: nil, allowsInAppInstallation: false,
            currentVersion: "0.32.12", currentBuild: 175, currentMacOS: supportedMac,
            communityConfiguration: .configured(trust),
            load: { request in
                let url = try #require(request.url)
                #expect(url == stableURL)
                return response(url, data: feed)
            }
        )
        #expect(result == .incompatible(expected.manifest))
    }

    @Test func invalidPinnedConfigurationDoesNotRequestAnyFeed() async throws {
        await #expect(throws: UpdateServiceError.self) {
            try await UpdateService.check(
                feedURL: URL(string: "https://updates.example.invalid/official.json"),
                allowsInAppInstallation: true,
                currentVersion: "0.32.12", currentBuild: 175, currentMacOS: supportedMac,
                communityConfiguration: .invalid,
                load: { _ in
                    Issue.record("An invalid pinned configuration must not load a feed")
                    throw CancellationError()
                }
            )
        }
    }

    @Test func bundleConfigurationDistinguishesAbsentPartialAndValidMetadata() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pinned = [
            "SelectiveRemoteCommunityUpdatePublicKey": key.publicKey.rawRepresentation.base64EncodedString(),
            "SelectiveRemoteCommunityUpdateFeedURL": stableURL.absoluteString,
            "SelectiveRemoteCommunityUpdateStorageEpoch": 1,
        ] as [String: Any]
        guard case .unconfigured = try bundleConfiguration([:]) else {
            Issue.record("A legacy bundle should be unconfigured")
            return
        }
        guard case .invalid = try bundleConfiguration(["SelectiveRemoteCommunityPrereleaseUpdateFeedURL": ""]) else {
            Issue.record("Partial signed configuration should be invalid")
            return
        }
        var malformed = pinned
        malformed["SelectiveRemoteCommunityPrereleaseUpdateFeedURL"] = "http://updates.example.invalid/prerelease.json"
        guard case .invalid = try bundleConfiguration(malformed) else {
            Issue.record("A non-HTTPS preview should invalidate signed configuration")
            return
        }
        guard case let .configured(stableOnly) = try bundleConfiguration(pinned) else {
            Issue.record("A valid stable-only configuration should be recognized")
            return
        }
        #expect(stableOnly.feedURL == stableURL)
        #expect(stableOnly.prereleaseFeedURL == nil)

        var withPreview = pinned
        withPreview["SelectiveRemoteCommunityPrereleaseUpdateFeedURL"] = prereleaseURL.absoluteString
        guard case let .configured(both) = try bundleConfiguration(withPreview) else {
            Issue.record("Both valid signed channels should be recognized")
            return
        }
        #expect(both.prereleaseFeedURL == prereleaseURL)
    }

    private func bundleConfiguration(_ settings: [String: Any]) throws -> CommunityUpdateConfiguration {
        let files = FileManager.default
        let path = files.temporaryDirectory.appendingPathComponent("\(UUID()).app", isDirectory: true)
        let contents = path.appendingPathComponent("Contents", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: path) }
        var info = settings
        info["CFBundleIdentifier"] = "local.selectiveremote"
        info["CFBundlePackageType"] = "APPL"
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try #require(Bundle(url: path))
        return CommunityUpdateTrust.configuration(in: bundle)
    }

    @Test func cancellationInSignedFeedDoesNotFallBackToPublicGitHub() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let trust = try trust(key: key)
        await #expect(throws: CancellationError.self) {
            try await UpdateService.check(
                feedURL: nil,
                allowsInAppInstallation: false,
                currentVersion: "0.32.12",
                currentBuild: 175,
                currentMacOS: supportedMac,
                communityConfiguration: .configured(trust),
                load: { request in
                    #expect(request.url == stableURL)
                    throw CancellationError()
                }
            )
        }
    }
}
