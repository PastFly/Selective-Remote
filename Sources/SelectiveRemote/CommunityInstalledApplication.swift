import Darwin
import Foundation

struct CommunityInstalledApplication: Codable, Equatable {
    static let destination = URL(filePath: "/Applications/Selective Remote.app", directoryHint: .isDirectory)
    private static let defaultsKey = "SelectiveRemote.update.confirmedCommunityInstall.v1"

    private let directory: String
    let requirement: String

    static func verify(
        running: URL,
        installed: URL = destination,
        runningCodeMatches: (String) -> Bool = UpdatePublisherVerifier.runningCommunityCodeMatches
    ) -> Self? {
        guard let directory = CommunityUpdateDirectoryIdentity(at: installed)?.persistentValue,
              let requirement = try? UpdatePublisherVerifier.communityRequirement(at: installed),
              runningCodeMatches(requirement)
        else { return nil }

        // The installed location is chosen by the updater. A system-provided view
        // must have the same signed bundle without supplying a filesystem path.
        if running != installed {
            guard (try? UpdatePublisherVerifier.communityRequirement(at: running)) == requirement
            else { return nil }
        }
        guard CommunityUpdateDirectoryIdentity(at: installed)?.persistentValue == directory else { return nil }
        return Self(directory: directory, requirement: requirement)
    }

    func stillIdentifies(_ installed: URL, matching snapshot: stat? = nil) -> Bool {
        CommunityUpdateDirectoryIdentity(at: installed, matching: snapshot)?.persistentValue == directory
    }

    func remember(in defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }

    static func confirmed(
        running: URL,
        installed: URL = destination,
        defaults: UserDefaults = .standard,
        runningCodeMatches: (String) -> Bool = UpdatePublisherVerifier.runningCommunityCodeMatches
    ) -> Self? {
        guard let encoded = defaults.data(forKey: defaultsKey),
              let known = try? JSONDecoder().decode(Self.self, from: encoded),
              known.stillIdentifies(installed),
              let verified = verify(running: running, installed: installed, runningCodeMatches: runningCodeMatches),
              verified == known
        else { return nil }
        return verified
    }
}
