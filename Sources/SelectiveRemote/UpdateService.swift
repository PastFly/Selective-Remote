import Foundation

enum UpdateChannel: String, CaseIterable, Codable, Sendable, Identifiable {
    case stable
    case prerelease

    var id: String { rawValue }
}

struct SelectiveRemoteUpdateManifest: Codable, Equatable, Sendable {
    let version: String
    let build: Int
    let downloadURL: URL
    let releaseNotesURL: URL?
    let releaseNotesHistoryURL: URL?
    let releaseNotesHistoryENURL: URL?
    let minimumMacOS: String?
    let releaseVersion: String?

    var displayVersion: String { releaseVersion ?? version }

    init(
        version: String,
        build: Int,
        downloadURL: URL,
        releaseNotesURL: URL?,
        releaseNotesHistoryURL: URL?,
        releaseNotesHistoryENURL: URL?,
        minimumMacOS: String?,
        releaseVersion: String? = nil
    ) {
        self.version = version
        self.build = build
        self.downloadURL = downloadURL
        self.releaseNotesURL = releaseNotesURL
        self.releaseNotesHistoryURL = releaseNotesHistoryURL
        self.releaseNotesHistoryENURL = releaseNotesHistoryENURL
        self.minimumMacOS = minimumMacOS
        self.releaseVersion = releaseVersion
    }
}

struct GitHubUpdateRelease: Equatable, Sendable {
    struct Download: Equatable, Sendable {
        let url: URL
        let sha256: String
    }

    let version: String
    let pageURL: URL
    let download: Download?
}

enum UpdateCheckResult: Equatable, Sendable {
    case upToDate
    case available(SelectiveRemoteUpdateManifest)
    case incompatible(SelectiveRemoteUpdateManifest)
    case communityAvailable(CommunitySignedUpdate)
    case githubRelease(GitHubUpdateRelease)
}

enum UpdateServiceError: LocalizedError, Sendable {
    case feedNotConfigured
    case invalidCommunityConfiguration
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .feedNotConfigured:
            UpdateLocalization.text(
                ru: "Канал обновлений ещё не настроен. При сборке задайте SELECTIVEREMOTE_UPDATE_FEED_URL.",
                en: "The update channel is not configured yet. Set SELECTIVEREMOTE_UPDATE_FEED_URL when building the app."
            )
        case .invalidCommunityConfiguration:
            UpdateLocalization.text(
                ru: "Настройки подписанных обновлений Community некорректны.",
                en: "Signed Community updates are configured incorrectly."
            )
        case .invalidResponse:
            UpdateLocalization.text(
                ru: "Сервер обновлений вернул некорректный ответ",
                en: "The update server returned an invalid response."
            )
        }
    }
}

enum UpdateService {
    typealias LoadResponse = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let githubRepository = "PastFly/Selective-Remote"
    private static let githubReleasePageSize = 20
    private static let githubLatestReleaseURL = URL(
        string: "https://api.github.com/repos/\(githubRepository)/releases/latest"
    )!
    private static let githubReleaseListURL = URL(
        string: "https://api.github.com/repos/\(githubRepository)/releases?per_page=\(githubReleasePageSize)"
    )!

    private struct ReleaseVersion: Comparable {
        let number: [Int]
        let beta: Int?

        var channel: UpdateChannel { beta == nil ? .stable : .prerelease }

        init?(_ value: String) {
            let parts = value.components(separatedBy: "-beta.")
            let components = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2, components.count == 3 else { return nil }
            let number = components.compactMap(Self.canonicalNumber)
            guard number.count == 3 else { return nil }

            if parts.count == 2 {
                guard let beta = Self.canonicalNumber(parts[1][...]), beta > 0 else { return nil }
                self.beta = beta
            } else {
                self.beta = nil
            }
            self.number = number
        }

        private static func canonicalNumber(_ value: Substring) -> Int? {
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
                  value.count == 1 || value.first != "0"
            else { return nil }
            return Int(value)
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.number != rhs.number { return lhs.number.lexicographicallyPrecedes(rhs.number) }
            switch (lhs.beta, rhs.beta) {
            case let (.some(lhsBeta), .some(rhsBeta)): return lhsBeta < rhsBeta
            case (.some, nil): return true
            default: return false
            }
        }
    }

    private struct OfficialUpdate {
        let manifest: SelectiveRemoteUpdateManifest
        let version: ReleaseVersion
        let supported: Bool

        func isPreferred(over other: Self) -> Bool {
            if supported != other.supported { return supported }
            return version > other.version
        }
    }

    private struct CommunityUpdate {
        let release: GitHubUpdateRelease
        let version: ReleaseVersion
    }

    private struct GitHubReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let digest: String?
        }

        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, assets
        }
    }

    private struct GitHubListedRelease: Decodable {
        let release: GitHubReleaseResponse?

        init(from decoder: Decoder) {
            release = try? GitHubReleaseResponse(from: decoder)
        }
    }

    static func check(
        feedURL: URL?,
        prereleaseFeedURL: URL? = nil,
        channel: UpdateChannel = .stable,
        allowsInAppInstallation: Bool,
        currentVersion: String,
        currentBuild: Int,
        currentReleaseVersion: String? = nil,
        currentMacOS: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        communityConfiguration: CommunityUpdateConfiguration = .unconfigured,
        load: LoadResponse = { try await URLSession.shared.data(for: $0) }
    ) async throws -> UpdateCheckResult {
        try Task.checkCancellation()
        guard let installedNumber = ReleaseVersion(currentVersion), installedNumber.channel == .stable
        else { throw UpdateServiceError.invalidResponse }
        let installed = currentReleaseVersion.flatMap(ReleaseVersion.init).flatMap {
            $0.number == installedNumber.number ? $0 : nil
        } ?? installedNumber

        switch communityConfiguration {
        case let .configured(trust):
            return try await checkSignedCommunityFeeds(
                trust: trust,
                channel: channel,
                installed: installed,
                currentBuild: currentBuild,
                currentMacOS: currentMacOS,
                load: load
            )
        case .invalid:
            throw UpdateServiceError.invalidCommunityConfiguration
        case .unconfigured:
            break
        }

        var officialResult: Result<OfficialUpdate?, Error> = .success(nil)
        if allowsInAppInstallation {
            officialResult = try await checkOfficialFeeds(
                feedURL: feedURL,
                prereleaseFeedURL: prereleaseFeedURL,
                channel: channel,
                installed: installed,
                currentBuild: currentBuild,
                currentMacOS: currentMacOS,
                load: load
            )
            if case let .success(.some(update)) = officialResult, update.supported {
                return .available(update.manifest)
            }
        }

        let community: CommunityUpdate?
        do {
            community = try await checkCommunity(channel: channel, installed: installed, load: load)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard allowsInAppInstallation, case let .success(official) = officialResult else { throw error }
            return official.map { .incompatible($0.manifest) } ?? .upToDate
        }
        if let community {
            if case let .success(.some(official)) = officialResult, community.version <= official.version {
                return .incompatible(official.manifest)
            }
            return .githubRelease(community.release)
        }
        return try officialResult.get().map { .incompatible($0.manifest) } ?? .upToDate
    }

    private static func checkSignedCommunityFeeds(
        trust: CommunityUpdateTrust,
        channel: UpdateChannel,
        installed: ReleaseVersion,
        currentBuild: Int,
        currentMacOS: OperatingSystemVersion,
        load: LoadResponse
    ) async throws -> UpdateCheckResult {
        var feeds = [(trust.feedURL, UpdateChannel.stable)]
        if channel == .prerelease, let prereleaseFeedURL = trust.prereleaseFeedURL {
            feeds.append((prereleaseFeedURL, .prerelease))
        }

        var latest: (update: CommunitySignedUpdate, version: ReleaseVersion, supported: Bool)?
        for (url, feedChannel) in feeds {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            let (data, response) = try await load(request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse,
                  let responseURL = http.url,
                  CommunityUpdateTrust.isSecureURL(responseURL)
            else { throw UpdateServiceError.invalidResponse }
            if feedChannel == .prerelease, http.statusCode == 404 { continue }
            guard (200..<300).contains(http.statusCode) else { throw UpdateServiceError.invalidResponse }

            let update = try trust.verifiedUpdate(from: data, channel: feedChannel)
            let manifest = update.manifest
            guard let number = ReleaseVersion(manifest.version), number.channel == .stable,
                  let version = ReleaseVersion(manifest.displayVersion), version.number == number.number,
                  version.channel == feedChannel
            else { throw UpdateServiceError.invalidResponse }
            guard version >= installed, manifest.build > currentBuild else { continue }

            let supported = isMacOSSupported(minimumVersion: manifest.minimumMacOS, currentVersion: currentMacOS)
            let isPreferred = latest.map {
                supported == $0.supported ? version > $0.version : supported
            } ?? true
            if isPreferred {
                latest = (update, version, supported)
            }
        }
        guard let latest else { return .upToDate }
        return latest.supported ? .communityAvailable(latest.update) : .incompatible(latest.update.manifest)
    }

    private static func checkOfficialFeeds(
        feedURL: URL?,
        prereleaseFeedURL: URL?,
        channel: UpdateChannel,
        installed: ReleaseVersion,
        currentBuild: Int,
        currentMacOS: OperatingSystemVersion,
        load: LoadResponse
    ) async throws -> Result<OfficialUpdate?, Error> {
        var feeds: [(URL, UpdateChannel)] = []
        if let feedURL { feeds.append((feedURL, .stable)) }
        if channel == .prerelease, let prereleaseFeedURL { feeds.append((prereleaseFeedURL, .prerelease)) }
        var latest: OfficialUpdate?
        var loadedAnyFeed = false
        var firstError: Error?
        for (url, feedChannel) in feeds {
            do {
                let update = try await checkOfficialFeed(
                    feedURL: url,
                    channel: feedChannel,
                    installed: installed,
                    currentBuild: currentBuild,
                    currentMacOS: currentMacOS,
                    load: load
                )
                loadedAnyFeed = true
                if let update, latest.map(update.isPreferred(over:)) ?? true { latest = update }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if firstError == nil { firstError = error }
            }
        }
        return loadedAnyFeed ? .success(latest) : .failure(firstError ?? UpdateServiceError.feedNotConfigured)
    }

    private static func checkOfficialFeed(
        feedURL: URL,
        channel: UpdateChannel,
        installed: ReleaseVersion,
        currentBuild: Int,
        currentMacOS: OperatingSystemVersion,
        load: LoadResponse
    ) async throws -> OfficialUpdate? {
        var request = URLRequest(url: feedURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (data, response) = try await load(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw UpdateServiceError.invalidResponse }

        let manifest = try JSONDecoder().decode(SelectiveRemoteUpdateManifest.self, from: data)
        guard let number = ReleaseVersion(manifest.version), number.channel == .stable,
              let version = ReleaseVersion(manifest.displayVersion), version.number == number.number,
              manifest.build >= 0
        else { throw UpdateServiceError.invalidResponse }
        guard version.channel == channel else { return nil }

        if number.number == installed.number {
            guard manifest.build > currentBuild, version >= installed else { return nil }
        } else {
            guard version > installed else { return nil }
        }
        return OfficialUpdate(
            manifest: manifest, version: version,
            supported: isMacOSSupported(minimumVersion: manifest.minimumMacOS, currentVersion: currentMacOS)
        )
    }

    private static func checkCommunity(
        channel: UpdateChannel,
        installed: ReleaseVersion,
        load: LoadResponse
    ) async throws -> CommunityUpdate? {
        let stable = try await communityResult {
            guard let data = try await githubData(at: githubLatestReleaseURL, load: load) else { return nil }
            let release = try JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
            return communityUpdate(release, channel: .stable, installed: installed)
        }
        guard channel == .prerelease else { return try stable.get() }
        let beta = try await communityResult {
            guard let data = try await githubData(at: githubReleaseListURL, load: load) else { return nil }
            let releases = try JSONDecoder().decode([GitHubListedRelease].self, from: data)
            return releases.prefix(githubReleasePageSize).compactMap { item in
                item.release.flatMap { communityUpdate($0, channel: .prerelease, installed: installed) }
            }.max { $0.version < $1.version }
        }
        let candidates = [try? stable.get(), try? beta.get()].compactMap { $0 }
        if let latest = candidates.max(by: { $0.version < $1.version }) { return latest }
        _ = try stable.get()
        _ = try beta.get()
        return nil
    }

    private static func communityResult(
        _ check: () async throws -> CommunityUpdate?
    ) async throws -> Result<CommunityUpdate?, Error> {
        do {
            let result = try await check()
            return .success(result)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return .failure(error)
        }
    }

    private static func githubData(at url: URL, load: LoadResponse) async throws -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await load(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw UpdateServiceError.invalidResponse }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw UpdateServiceError.invalidResponse }
        return data
    }

    private static func communityUpdate(
        _ release: GitHubReleaseResponse,
        channel: UpdateChannel,
        installed: ReleaseVersion
    ) -> CommunityUpdate? {
        let tag = release.tagName
        let versionText = String(tag.dropFirst())
        guard !release.draft, release.prerelease == (channel == .prerelease), tag.first == "v",
              let version = ReleaseVersion(versionText), version.channel == channel, version > installed
        else { return nil }
        let assetName = "SelectiveRemote-\(versionText)-arm64.dmg"
        guard let asset = release.assets.first(where: { $0.name == assetName && $0.state == "uploaded" }),
              let pageURL = URL(string: "https://github.com/\(githubRepository)/releases/tag/\(tag)")
        else { return nil }

        let download: GitHubUpdateRelease.Download?
        if let digest = asset.digest, digest.utf8.count == 71,
           digest.range(of: #"^sha256:[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil,
           let url = URL(string: "https://github.com/\(githubRepository)/releases/download/\(tag)/\(assetName)") {
            download = .init(url: url, sha256: String(digest.dropFirst(7)).lowercased())
        } else {
            download = nil
        }
        guard channel == .stable || download != nil else { return nil }
        // Only the configured publisher feed can produce an installable manifest.
        return CommunityUpdate(
            release: GitHubUpdateRelease(version: versionText, pageURL: pageURL, download: download),
            version: version
        )
    }

    static func configuredFeedURL(channel: UpdateChannel = .stable, bundle: Bundle = .main) throws -> URL {
        let key = channel == .stable ? "SelectiveRemoteUpdateFeedURL" : "SelectiveRemotePrereleaseUpdateFeedURL"
        guard let raw = bundle.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil
        else { throw UpdateServiceError.feedNotConfigured }
        return url
    }

    static func configuredReleaseVersion(bundle: Bundle = .main) -> String? {
        guard let value = bundle.object(forInfoDictionaryKey: "SelectiveRemoteReleaseVersion") as? String,
              ReleaseVersion(value) != nil else { return nil }
        return value
    }

    static func isNewer(
        candidateVersion: String,
        candidateBuild: Int,
        currentVersion: String,
        currentBuild: Int
    ) -> Bool {
        let comparison = compareVersions(candidateVersion, currentVersion)
        if comparison != .orderedSame {
            return comparison == .orderedDescending
        }
        return candidateBuild > currentBuild
    }

    static func isMacOSSupported(
        minimumVersion: String?,
        currentVersion: OperatingSystemVersion
    ) -> Bool {
        guard let minimumVersion,
              !minimumVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return true }

        let current = [
            currentVersion.majorVersion,
            currentVersion.minorVersion,
            currentVersion.patchVersion
        ].map(String.init).joined(separator: ".")
        return compareVersions(current, minimumVersion) != .orderedAscending
    }

    private static func compareVersions(_ lhsVersion: String, _ rhsVersion: String) -> ComparisonResult {
        let lhsComponents = numericComponents(lhsVersion)
        let rhsComponents = numericComponents(rhsVersion)
        let count = max(lhsComponents.count, rhsComponents.count)
        for index in 0..<count {
            let lhs = index < lhsComponents.count ? lhsComponents[index] : 0
            let rhs = index < rhsComponents.count ? rhsComponents[index] : 0
            if lhs < rhs { return .orderedAscending }
            if lhs > rhs { return .orderedDescending }
        }
        return .orderedSame
    }

    private static func numericComponents(_ version: String) -> [Int] {
        version.split(separator: ".").map { component in
            Int(component.prefix(while: { $0.isNumber })) ?? 0
        }
    }
}
