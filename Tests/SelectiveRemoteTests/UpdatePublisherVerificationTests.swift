import Foundation
import Testing
@testable import SelectiveRemote

struct UpdatePublisherVerificationTests {
    private let expected = UpdatePublisherIdentity(
        bundleIdentifier: "local.selectiveremote",
        teamIdentifier: "ABCDE12345"
    )

    @Test("Exact Developer ID Application publisher is accepted")
    func exactPublisherAccepted() {
        let evidence = UpdatePublisherEvidence(
            integrityValid: true,
            bundleIdentifier: "local.selectiveremote",
            teamIdentifier: "ABCDE12345",
            signatureKind: .developerIDApplication
        )

        #expect(UpdatePublisherPolicy.accepts(evidence, expected: expected))
    }

    @Test("Wrong TeamIdentifier is rejected")
    func wrongTeamRejected() {
        let evidence = UpdatePublisherEvidence(
            integrityValid: true,
            bundleIdentifier: "local.selectiveremote",
            teamIdentifier: "ZZZZZ99999",
            signatureKind: .developerIDApplication
        )

        #expect(!UpdatePublisherPolicy.accepts(evidence, expected: expected))
    }

    @Test("Wrong Developer ID identity kind is rejected")
    func wrongDeveloperIdentityRejected() {
        let evidence = UpdatePublisherEvidence(
            integrityValid: true,
            bundleIdentifier: "local.selectiveremote",
            teamIdentifier: "ABCDE12345",
            signatureKind: .otherCertificate
        )

        #expect(!UpdatePublisherPolicy.accepts(evidence, expected: expected))
    }

    @Test("Ad-hoc signature is rejected")
    func adHocRejected() {
        let evidence = UpdatePublisherEvidence(
            integrityValid: true,
            bundleIdentifier: "local.selectiveremote",
            teamIdentifier: nil,
            signatureKind: .adHoc
        )

        #expect(!UpdatePublisherPolicy.accepts(evidence, expected: expected))
    }

    @Test("Unsigned application is rejected")
    func unsignedRejected() {
        let evidence = UpdatePublisherEvidence(
            integrityValid: false,
            bundleIdentifier: "local.selectiveremote",
            teamIdentifier: nil,
            signatureKind: .unsigned
        )

        #expect(!UpdatePublisherPolicy.accepts(evidence, expected: expected))
    }

    @Test("Correct bundle identifier with a different publisher is rejected")
    func correctBundleWrongPublisherRejected() {
        let evidence = UpdatePublisherEvidence(
            integrityValid: true,
            bundleIdentifier: "local.selectiveremote",
            teamIdentifier: "OTHER12345",
            signatureKind: .developerIDApplication
        )

        #expect(!UpdatePublisherPolicy.accepts(evidence, expected: expected))
    }

    @Test("Tampered application is rejected")
    func tamperedApplicationRejected() {
        let evidence = UpdatePublisherEvidence(
            integrityValid: false,
            bundleIdentifier: "local.selectiveremote",
            teamIdentifier: "ABCDE12345",
            signatureKind: .developerIDApplication
        )

        #expect(!UpdatePublisherPolicy.accepts(evidence, expected: expected))
    }

    @Test("Publisher requirement binds Apple Developer ID, bundle, and exact TeamIdentifier")
    func publisherRequirementIsExact() {
        let requirement = expected.requirementSource

        #expect(requirement.contains(#"anchor apple generic"#))
        #expect(requirement.contains(#"identifier "local.selectiveremote""#))
        #expect(requirement.contains(#"certificate leaf[subject.OU] = "ABCDE12345""#))
        #expect(requirement.contains("1.2.840.113635.100.6.1.13"))
        #expect(requirement.contains("1.2.840.113635.100.6.2.6"))
    }

    @Test("Mounted DMG must match the advertised build and release channel")
    func mountedReleaseMatchesSelectedUpdate() {
        let stable = SelectiveRemoteUpdateManifest(
            version: "0.32.13",
            build: 178,
            downloadURL: URL(string: "https://example.test/stable.dmg")!,
            releaseNotesURL: nil,
            releaseNotesHistoryURL: nil,
            releaseNotesHistoryENURL: nil,
            minimumMacOS: nil
        )
        let preview = SelectiveRemoteUpdateManifest(
            version: "0.32.13",
            build: 178,
            downloadURL: URL(string: "https://example.test/preview.dmg")!,
            releaseNotesURL: nil,
            releaseNotesHistoryURL: nil,
            releaseNotesHistoryENURL: nil,
            minimumMacOS: nil,
            releaseVersion: "0.32.13-beta.2"
        )
        var info = [
            "CFBundleShortVersionString": "0.32.13",
            "CFBundleVersion": "178",
        ]
        #expect(UpdateBundleRelease.matches(info, manifest: stable))
        #expect(!UpdateBundleRelease.matches(info, manifest: preview))

        info["SelectiveRemoteReleaseVersion"] = "0.32.13-beta.2"
        #expect(UpdateBundleRelease.matches(info, manifest: preview))
        #expect(!UpdateBundleRelease.matches(info, manifest: stable))
        info["CFBundleVersion"] = "177"
        #expect(!UpdateBundleRelease.matches(info, manifest: preview))
        info["CFBundleVersion"] = "178"
        info["CFBundleShortVersionString"] = "0.32.12"
        #expect(!UpdateBundleRelease.matches(info, manifest: preview))
    }

    @Test("Community startup leaves a receipt only in the private install directory")
    func communityStartupReceiptIsScoped() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let bundle = root.appending(path: "Selective Remote.app", directoryHint: .isDirectory)
        let stage = root.appending(path: ".selective-remote-update.fixture", directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let args = ["SelectiveRemote", "--selective-remote-update-started", stage.path]
        UpdateInstallationScript.acknowledgeCommunityLaunch(bundleURL: bundle.appending(path: "Different.app"),
                                                             arguments: args)
        let started = stage.appending(path: "Started")
        #expect(!files.fileExists(atPath: started.path))

        let link = root.appending(path: ".selective-remote-update.link")
        try files.createSymbolicLink(at: link, withDestinationURL: stage)
        UpdateInstallationScript.acknowledgeCommunityLaunch(
            bundleURL: bundle, arguments: ["SelectiveRemote", "--selective-remote-update-started", link.path]
        )
        #expect(!files.fileExists(atPath: started.path))

        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stage.path)
        UpdateInstallationScript.acknowledgeCommunityLaunch(bundleURL: bundle, arguments: args)
        #expect(!files.fileExists(atPath: started.path))
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stage.path)
        UpdateInstallationScript.acknowledgeCommunityLaunch(bundleURL: bundle, arguments: args)
        #expect(files.fileExists(atPath: started.path))
    }

    @Test("Transactional installer verifies and opens the replacement before deleting its backup")
    func postCopyPublisherVerificationPrecedesBackupDeletion() throws {
        let script = UpdateInstallationScript.make()
        let copy = try #require(script.range(of: #"/usr/bin/ditto --extattr --qtn "$SRC" "$CANDIDATE""#))
        let verify = try #require(script.range(of: #"/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$DST""#))
        let launch = try #require(script.range(of: #"/usr/bin/open "$DST""#, range: verify.upperBound..<script.endIndex))
        let deleteBackup = try #require(script.range(of: #"/bin/rm -rf "$BACKUP""#, range: verify.upperBound..<script.endIndex))

        let preflight = try #require(script.range(
            of: #"/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$CANDIDATE""#
        ))
        let move = try #require(script.range(of: #"/bin/mv -h "$DST" "$BACKUP""#))
        #expect(copy.lowerBound < preflight.lowerBound)
        #expect(preflight.lowerBound < move.lowerBound)
        #expect(move.lowerBound < verify.lowerBound)
        #expect(verify.lowerBound < launch.lowerBound)
        #expect(launch.lowerBound < deleteBackup.lowerBound)
    }

    @Test("Mounted update verifies both the installed trust root and candidate before install")
    func installedAndCandidatePublisherVerificationIsPresent() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let installer = try String(
            contentsOf: root.appendingPathComponent(
                "Sources/SelectiveRemote/UpdateInstaller.swift"
            ),
            encoding: .utf8
        )
        let current = try #require(installer.range(
            of: "at: Bundle.main.bundleURL"
        ))
        let candidate = try #require(installer.range(
            of: "verifyApplication(at: appURL"
        ))
        let mounted = try #require(installer.range(
            of: "return MountedSelectiveRemoteUpdate("
        ))

        #expect(current.lowerBound < candidate.lowerBound)
        #expect(candidate.lowerBound < mounted.lowerBound)
    }
}
