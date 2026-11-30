import Foundation
import Testing
@testable import SelectiveRemote

struct UpdateServiceTests {
    private static let feedURL = URL(string: "https://updates.example.test/updates.json")!
    private static let githubURL = URL(
        string: "https://api.github.com/repos/PastFly/Selective-Remote/releases/latest"
    )!
    private static let prereleaseFeedURL = URL(string: "https://updates.example.test/updates-prerelease.json")!
    private static let githubListURL = URL(
        string: "https://api.github.com/repos/PastFly/Selective-Remote/releases?per_page=20"
    )!
    private static let digest = String(repeating: "ab", count: 32)
    private static let macOS15 = OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)

    private struct GitHubRelease: Sendable {
        var tag = "v0.32.1"
        var draft = false
        var prerelease = false
        var asset = "SelectiveRemote-0.32.1-arm64.dmg"
        var state = "uploaded"
        var digest: String?

        static func beta(_ version: String) -> Self {
            Self(tag: "v\(version)", prerelease: true, asset: "SelectiveRemote-\(version)-arm64.dmg",
                 digest: "sha256:" + UpdateServiceTests.digest)
        }

        func object() -> [String: Any] {
            var assetFields = ["name": asset, "state": state, "browser_download_url": "https://example.test/ignore.dmg"]
            assetFields["digest"] = digest
            return [
                "tag_name": tag,
                "draft": draft,
                "prerelease": prerelease,
                "assets": [assetFields],
                "html_url": "https://example.test/ignore-this-url"
            ]
        }

        func data() throws -> Data { try JSONSerialization.data(withJSONObject: object()) }
    }

    private static func response(
        url: URL,
        status: Int = 200,
        data: Data = Data()
    ) throws -> (Data, URLResponse) {
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: nil
        ))
        return (data, response)
    }

    private static func manifest(
        version: String, build: Int = 164, minimum: String = "15.0", releaseVersion: String? = nil
    ) -> SelectiveRemoteUpdateManifest {
        SelectiveRemoteUpdateManifest(
            version: version,
            build: build,
            downloadURL: URL(string: "https://updates.example.test/update.dmg")!,
            releaseNotesURL: nil,
            releaseNotesHistoryURL: nil,
            releaseNotesHistoryENURL: nil,
            minimumMacOS: minimum,
            releaseVersion: releaseVersion
        )
    }

    @Test func staleOfficialFeedStillReportsThePublishedGitHubRelease() async throws {
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, allowsInAppInstallation: true, currentVersion: "0.32.0", currentBuild: 163
        ) { request in
            if request.url == Self.feedURL {
                return try Self.response(url: Self.feedURL, data: JSONEncoder().encode(Self.manifest(version: "0.31.0")))
            }
            #expect(request.url == Self.githubURL)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
            return try Self.response(url: Self.githubURL, data: GitHubRelease().data())
        }
        #expect(result == .githubRelease(GitHubUpdateRelease(
            version: "0.32.1",
            pageURL: URL(string: "https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.1")!,
            download: nil
        )))
    }

    @Test func pinnedPublisherKeepsTheInAppInstallationPath() async throws {
        let manifest = Self.manifest(version: "0.32.1")
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, allowsInAppInstallation: true, currentVersion: "0.32.0", currentBuild: 163,
            currentMacOS: Self.macOS15
        ) { request in
            #expect(request.url == Self.feedURL)
            return try Self.response(url: Self.feedURL, data: JSONEncoder().encode(manifest))
        }
        #expect(result == .available(manifest))
    }

    @Test(arguments: [nil, "sha256:abcd", "sha256:" + String(repeating: "g", count: 64)] as [String?])
    func missingOrInvalidDigestOffersOnlyTheReleasePage(_ digest: String?) async throws {
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, allowsInAppInstallation: false, currentVersion: "0.32.0", currentBuild: 163
        ) { request in
            #expect(request.url == Self.githubURL)
            return try Self.response(url: Self.githubURL, data: GitHubRelease(digest: digest).data())
        }
        guard case let .githubRelease(release) = result else {
            Issue.record("Expected the manual GitHub release")
            return
        }
        #expect(release.version == "0.32.1")
        #expect(release.download == nil)
    }

    @Test func communityDownloadsFromTheCanonicalAssetURLWithThePublishedHash() async throws {
        let digest = String(repeating: "AB", count: 32)
        let result = try await UpdateService.check(
            feedURL: nil, allowsInAppInstallation: false, currentVersion: "0.32.0", currentBuild: 163
        ) { request in
            #expect(request.url == Self.githubURL)
            return try Self.response(url: Self.githubURL, data: GitHubRelease(digest: "sha256:" + digest).data())
        }
        guard case let .githubRelease(release) = result else {
            Issue.record("Expected the downloadable Community release")
            return
        }
        #expect(release.download?.url.absoluteString ==
                "https://github.com/PastFly/Selective-Remote/releases/download/v0.32.1/SelectiveRemote-0.32.1-arm64.dmg")
        #expect(release.download?.sha256 == digest.lowercased())
    }

    @Test func releaseWithKnownIncompatibleMinimumRemainsIncompatible() async throws {
        let manifest = Self.manifest(version: "0.32.1", minimum: "26.0")
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, allowsInAppInstallation: true, currentVersion: "0.32.0", currentBuild: 163,
            currentMacOS: Self.macOS15
        ) { request in
            if request.url == Self.feedURL {
                return try Self.response(url: Self.feedURL, data: JSONEncoder().encode(manifest))
            }
            return try Self.response(url: Self.githubURL, data: GitHubRelease().data())
        }
        #expect(result == .incompatible(manifest))
    }

    @Test(arguments: [false, true])
    func successfulOfficialCheckSurvivesGitHubRateLimit(_ requiresNewerMacOS: Bool) async throws {
        let manifest = Self.manifest(
            version: requiresNewerMacOS ? "0.32.1" : "0.32.0",
            minimum: requiresNewerMacOS ? "26.0" : "15.0"
        )
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, allowsInAppInstallation: true, currentVersion: "0.32.0", currentBuild: 164,
            currentMacOS: Self.macOS15
        ) { request in
            if request.url == Self.feedURL {
                return try Self.response(url: Self.feedURL, data: JSONEncoder().encode(manifest))
            }
            #expect(request.url == Self.githubURL)
            return try Self.response(url: Self.githubURL, status: 403)
        }
        #expect(result == (requiresNewerMacOS ? .incompatible(manifest) : .upToDate))
    }

    @Test func signedBuildReportsFailureWhenBothSourcesFail() async {
        await #expect(throws: UpdateServiceError.self) {
            try await UpdateService.check(
                feedURL: Self.feedURL, allowsInAppInstallation: true, currentVersion: "0.32.0", currentBuild: 164,
                currentMacOS: Self.macOS15
            ) { request in
                let url = try #require(request.url)
                return try Self.response(url: url, status: 503)
            }
        }
    }

    @Test(arguments: [false, true])
    func cancellationStopsUpdateCheck(_ cancelsOfficialFeed: Bool) async {
        await #expect(throws: CancellationError.self) {
            try await UpdateService.check(
                feedURL: Self.feedURL, allowsInAppInstallation: true, currentVersion: "0.32.0", currentBuild: 164,
                currentMacOS: Self.macOS15
            ) { request in
                if request.url == Self.feedURL {
                    if cancelsOfficialFeed { throw CancellationError() }
                    let manifest = Self.manifest(version: "0.32.0")
                    return try Self.response(url: Self.feedURL, data: JSONEncoder().encode(manifest))
                }
                #expect(!cancelsOfficialFeed)
                #expect(request.url == Self.githubURL)
                throw CancellationError()
            }
        }
    }

    @Test(arguments: [
        GitHubRelease(draft: true),
        GitHubRelease(prerelease: true),
        GitHubRelease(tag: "v0.32.1-rc.1"),
        GitHubRelease(asset: "SelectiveRemote-0.32.1-arm64.dmg.sha256"),
        GitHubRelease(state: "starter"),
        GitHubRelease(tag: "v0.32.0", asset: "SelectiveRemote-0.32.0-arm64.dmg"),
        GitHubRelease(tag: "v0.31.0", asset: "SelectiveRemote-0.31.0-arm64.dmg")
    ])
    private func ineligibleReleaseDoesNotOfferAnUpdate(_ release: GitHubRelease) async throws {
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, allowsInAppInstallation: false, currentVersion: "0.32.0", currentBuild: 163
        ) { _ in
            try Self.response(url: Self.githubURL, data: release.data())
        }
        #expect(result == .upToDate)
    }

    @Test func networkFailureIsNotReportedAsCurrent() async {
        await #expect(throws: UpdateServiceError.self) {
            try await UpdateService.check(
                feedURL: Self.feedURL, allowsInAppInstallation: false, currentVersion: "0.32.0", currentBuild: 163
            ) { _ in
                try Self.response(url: Self.githubURL, status: 403)
            }
        }
    }

    @Test func stableIgnoresBetaFeedsAndBetaCandidates() async throws {
        let beta = Self.manifest(version: "0.32.2", releaseVersion: "0.32.2-beta.3")
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, prereleaseFeedURL: Self.prereleaseFeedURL, allowsInAppInstallation: true,
            currentVersion: "0.32.1", currentBuild: 163, currentMacOS: Self.macOS15
        ) { request in
            switch request.url {
            case Self.feedURL:
                return try Self.response(url: Self.feedURL, data: JSONEncoder().encode(beta))
            case Self.githubURL:
                return try Self.response(url: Self.githubURL, data: GitHubRelease.beta(beta.displayVersion).data())
            default:
                Issue.record("Stable requested a pre-release source")
                throw UpdateServiceError.invalidResponse
            }
        }
        #expect(result == .upToDate)
    }

    @Test(arguments: [false, true])
    func prereleaseChoosesTheNewestEligibleOfficialRelease(_ finalIsNewer: Bool) async throws {
        let final = Self.manifest(version: "0.32.2", build: 165)
        let betaNumber = finalIsNewer ? "0.32.2" : "0.32.3"
        let beta = Self.manifest(version: betaNumber, build: 166, releaseVersion: betaNumber + "-beta.10")
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, prereleaseFeedURL: Self.prereleaseFeedURL, channel: .prerelease,
            allowsInAppInstallation: true, currentVersion: "0.32.1", currentBuild: 164, currentMacOS: Self.macOS15
        ) { request in
            let url = try #require(request.url)
            #expect(url == Self.feedURL || url == Self.prereleaseFeedURL)
            return try Self.response(url: url, data: JSONEncoder().encode(url == Self.feedURL ? final : beta))
        }
        #expect(result == .available(finalIsNewer ? final : beta))
    }

    @Test func prereleaseStillOffersACompatibleStableUpdate() async throws {
        let final = Self.manifest(version: "0.32.2")
        let beta = Self.manifest(version: "0.32.3", minimum: "26.0", releaseVersion: "0.32.3-beta.1")
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, prereleaseFeedURL: Self.prereleaseFeedURL, channel: .prerelease,
            allowsInAppInstallation: true, currentVersion: "0.32.1", currentBuild: 163, currentMacOS: Self.macOS15
        ) { request in
            let url = try #require(request.url)
            #expect(url == Self.feedURL || url == Self.prereleaseFeedURL)
            return try Self.response(url: url, data: JSONEncoder().encode(url == Self.feedURL ? final : beta))
        }
        #expect(result == .available(final))
    }

    @Test(arguments: [169, 170, 171])
    func finalOfInstalledBetaMustNotDowngradeItsBuild(_ finalBuild: Int) async throws {
        let final = Self.manifest(version: "0.32.2", build: finalBuild)
        let result = try await UpdateService.check(
            feedURL: Self.feedURL, allowsInAppInstallation: true, currentVersion: "0.32.2", currentBuild: 170,
            currentReleaseVersion: "0.32.2-beta.2", currentMacOS: Self.macOS15
        ) { request in
            if request.url == Self.feedURL {
                return try Self.response(url: Self.feedURL, data: JSONEncoder().encode(final))
            }
            #expect(request.url == Self.githubURL)
            return try Self.response(url: Self.githubURL, status: 404)
        }
        #expect(result == (finalBuild <= 170 ? .upToDate : .available(final)))
    }

    @Test func mismatchedOfficialLabelDoesNotBecomeAnInstallableUpdate() async {
        await #expect(throws: UpdateServiceError.self) {
            try await UpdateService.check(
                feedURL: nil, prereleaseFeedURL: Self.prereleaseFeedURL, channel: .prerelease,
                allowsInAppInstallation: true, currentVersion: "0.32.1", currentBuild: 164
            ) { request in
                let url = try #require(request.url)
                if url == Self.prereleaseFeedURL {
                    let mismatched = Self.manifest(version: "0.32.2", releaseVersion: "0.32.3-beta.1")
                    return try Self.response(url: url, data: JSONEncoder().encode(mismatched))
                }
                return try Self.response(url: url, status: 404)
            }
        }
    }

    @Test func communityUsesNewestValidPublishedBetaAndItsCanonicalDownload() async throws {
        let betaTwo = GitHubRelease.beta("0.32.2-beta.2"), betaTen = GitHubRelease.beta("0.32.2-beta.10")
        var badHash = GitHubRelease.beta("0.32.2-beta.13"), draft = GitHubRelease.beta("0.32.2-beta.14")
        var wrongName = GitHubRelease.beta("0.32.2-beta.15"), incorrectFlag = GitHubRelease.beta("0.32.2-beta.16")
        badHash.digest = "sha256:1234"
        draft.draft = true
        wrongName.asset = "SelectiveRemote-0.32.2-arm64.dmg"
        incorrectFlag.prerelease = false
        let releases = [betaTwo, badHash, draft, wrongName, incorrectFlag, betaTen].map { $0.object() }
        let data = try JSONSerialization.data(withJSONObject: releases + [["tag_name": "bad"]])
        let result = try await UpdateService.check(
            feedURL: nil, channel: .prerelease, allowsInAppInstallation: false,
            currentVersion: "0.32.1", currentBuild: 164
        ) { request in
            if request.url == Self.githubURL {
                return try Self.response(url: Self.githubURL, data: GitHubRelease().data())
            }
            #expect(request.url == Self.githubListURL)
            return try Self.response(url: Self.githubListURL, data: data)
        }
        guard case let .githubRelease(release) = result else {
            Issue.record("Expected a downloadable Community beta")
            return
        }
        #expect(release.version == "0.32.2-beta.10")
        #expect(release.download?.sha256 == Self.digest)
        #expect(release.download?.url.absoluteString ==
            "https://github.com/PastFly/Selective-Remote/releases/download/v0.32.2-beta.10/SelectiveRemote-0.32.2-beta.10-arm64.dmg")
    }

    @Test(arguments: [200, 503])
    func communityCanAdvanceFromABetaToTheStableRelease(_ listStatus: Int) async throws {
        let beta = GitHubRelease.beta("0.32.1-beta.10")
        let result = try await UpdateService.check(
            feedURL: nil, channel: .prerelease, allowsInAppInstallation: false, currentVersion: "0.32.1",
            currentBuild: 164, currentReleaseVersion: "0.32.1-beta.9"
        ) { request in
            if request.url == Self.githubListURL {
                let data = try JSONSerialization.data(withJSONObject: [beta.object()])
                return try Self.response(url: Self.githubListURL, status: listStatus, data: data)
            }
            return try Self.response(url: Self.githubURL, data: GitHubRelease().data())
        }
        guard case let .githubRelease(release) = result else {
            Issue.record("Expected the stable Community release")
            return
        }
        #expect(release.version == "0.32.1")
    }

    @Test(arguments: [nil, "0.32.2-beta.10"] as [String?])
    func communityDoesNotRepeatAnInstalledBetaOrDowngradeAnInstalledStable(_ packagedVersion: String?) async throws {
        let beta = GitHubRelease.beta("0.32.2-beta.10")
        let result = try await UpdateService.check(
            feedURL: nil, channel: .prerelease, allowsInAppInstallation: false, currentVersion: "0.32.2",
            currentBuild: 164, currentReleaseVersion: packagedVersion
        ) { request in
            if request.url == Self.githubListURL {
                let data = try JSONSerialization.data(withJSONObject: [beta.object()])
                return try Self.response(url: Self.githubListURL, data: data)
            }
            return try Self.response(url: Self.githubURL, data: GitHubRelease().data())
        }
        #expect(result == .upToDate)
    }

    @Test func cancellationStopsBeforeUsingAnotherSource() async {
        await #expect(throws: CancellationError.self) {
            try await UpdateService.check(
                feedURL: Self.feedURL, prereleaseFeedURL: Self.prereleaseFeedURL, channel: .prerelease,
                allowsInAppInstallation: true, currentVersion: "0.32.1", currentBuild: 164
            ) { request in
                let url = try #require(request.url)
                if url == Self.feedURL { return try Self.response(url: url, status: 503) }
                #expect(url == Self.prereleaseFeedURL)
                throw CancellationError()
            }
        }
    }

}
