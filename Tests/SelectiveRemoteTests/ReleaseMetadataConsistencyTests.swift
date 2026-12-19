import Foundation
import Testing
@testable import SelectiveRemote

private func releaseAssignment(
    _ key: String,
    in source: String,
    quoted: Bool = false
) -> String? {
    let matches = source
        .split(separator: "\n")
        .compactMap { line -> String? in
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == key else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
    guard matches.count == 1, let value = matches.first else { return nil }
    if !quoted { return value }
    guard value.count >= 2, value.first == "\"", value.last == "\"" else { return nil }
    return String(value.dropFirst().dropLast())
}

private func canonicalReleaseNumber(_ value: String?) -> Int? {
    guard let value, let number = Int(value), number >= 0, String(number) == value else { return nil }
    return number
}

@Test("Community packaging and RU/EN changelogs stay synchronized")
func releaseMetadataStaysSynchronized() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    let buildScript = try String(
        contentsOf: root.appendingPathComponent("scripts/build_app.sh"),
        encoding: .utf8
    )
    let testDMGMetadata = try String(
        contentsOf: root.appendingPathComponent("scripts/tests/community_dmg_metadata.py"),
        encoding: .utf8
    )

    let version = try #require(releaseAssignment("VERSION", in: buildScript, quoted: true))
    let components = version.components(separatedBy: ".")
    #expect(components.count == 3)
    #expect(components.allSatisfy { canonicalReleaseNumber($0) != nil })

    let build = try #require(canonicalReleaseNumber(releaseAssignment("BUILD_NUMBER", in: buildScript, quoted: true)))
    let baseline = try #require(canonicalReleaseNumber(releaseAssignment("BASELINE_BUILD", in: testDMGMetadata)))
    let previousTest = try #require(canonicalReleaseNumber(releaseAssignment("PREVIOUS_TEST_BUILD", in: testDMGMetadata)))
    let testBuild = try #require(canonicalReleaseNumber(releaseAssignment("TEST_BUILD", in: testDMGMetadata)))
    #expect(build > max(baseline, previousTest))
    #expect(testBuild > build)

    let changelog = try String(
        contentsOf: root.appendingPathComponent("CHANGELOG.md"),
        encoding: .utf8
    )
    let changelogEN = try String(
        contentsOf: root.appendingPathComponent("CHANGELOG_EN.md"),
        encoding: .utf8
    )
    #expect(changelog.hasPrefix("## \(version)\n"))
    #expect(changelogEN.hasPrefix("## \(version)\n"))
}
