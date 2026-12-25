import Darwin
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

    @Test("Community launch receipts match the installed inode even without launch arguments")
    func communityStartupReceiptIsScoped() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let bundle = root.appending(path: "Selective Remote.app", directoryHint: .isDirectory)
        try files.createDirectory(at: bundle, withIntermediateDirectories: false)
        var installed = stat()
        try #require(lstat(bundle.path, &installed) == 0)
        let installID = "\(installed.st_dev):\(installed.st_ino)\n"
        let stage = root.appending(path: ".selective-remote-update.fixture", directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let expected = stage.appending(path: "Expected")
        try "0:0\n".write(to: expected, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: expected.path)
        let started = stage.appending(path: "Started")
        try UpdateInstallationScript.recordCommunityStartup("Started", bundleURL: bundle)
        #expect(!files.fileExists(atPath: started.path))

        try installID.write(to: expected, atomically: false, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stage.path)
        try UpdateInstallationScript.recordCommunityStartup("Started", bundleURL: bundle)
        #expect(!files.fileExists(atPath: started.path))

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stage.path)
        let outside = root.appending(path: "Private")
        try files.moveItem(at: stage, to: outside)
        try files.createSymbolicLink(at: stage, withDestinationURL: outside)
        try UpdateInstallationScript.recordCommunityStartup("Started", bundleURL: bundle)
        #expect(!files.fileExists(atPath: outside.appending(path: "Started").path))
        try files.removeItem(at: stage)
        try files.moveItem(at: outside, to: stage)

        let initializing = stage.appending(path: "Initializing")
        try files.createSymbolicLink(at: initializing, withDestinationURL: expected)
        #expect(throws: UpdateInstallationScript.StartupReceiptError.self) {
            try UpdateInstallationScript.recordCommunityStartup("Initializing", bundleURL: bundle)
        }
        try files.removeItem(at: initializing)
        try UpdateInstallationScript.recordCommunityStartup("Initializing", bundleURL: bundle)
        #expect(files.fileExists(atPath: initializing.path))
        #expect(!files.fileExists(atPath: started.path))
        try UpdateInstallationScript.recordCommunityStartup("Started", bundleURL: bundle)
        #expect(files.fileExists(atPath: started.path))

        try files.removeItem(at: started)
        try Data().write(to: stage.appending(path: "Restoring"))
        #expect(throws: UpdateInstallationScript.StartupReceiptError.self) {
            try UpdateInstallationScript.recordCommunityStartup("Started", bundleURL: bundle)
        }
        #expect(!files.fileExists(atPath: started.path))
    }

    @Test("An update directory keeps its identity across a rename")
    func communityDirectoryIdentityRejectsReplacementsAndLinks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let before = root.appending(path: "Before", directoryHint: .isDirectory)
        let after = root.appending(path: "After", directoryHint: .isDirectory)
        try files.createDirectory(at: before, withIntermediateDirectories: false)
        let identity = try #require(CommunityUpdateDirectoryIdentity(at: before))
        let persistent = try #require(identity.persistentValue)
        let volume = try #require(before.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
        #expect(persistent.hasPrefix(volume.lowercased() + ":"))
        var info = stat()
        try #require(lstat(before.path, &info) == 0)
        #expect(identity.matches("\(info.st_dev):\(info.st_ino)"))

        try files.moveItem(at: before, to: after)
        #expect(CommunityUpdateDirectoryIdentity(at: after)?.matches(persistent) == true)
        try files.createDirectory(at: before, withIntermediateDirectories: false)
        #expect(CommunityUpdateDirectoryIdentity(at: before)?.matches(persistent) == false)
        try files.removeItem(at: before)
        try files.createSymbolicLink(at: before, withDestinationURL: after)
        #expect(CommunityUpdateDirectoryIdentity(at: before) == nil)
    }

    @Test("Community updater exposes recovery before atomic publication and checks readiness before cleanup")
    func communityPublicationIsRecoverable() throws {
        let script = UpdateInstallationScript.make()
        let copy = try #require(script.range(of: #"/usr/bin/ditto --extattr --qtn "$SRC" "$CANDIDATE""#))
        let verify = try #require(script.range(
            of: #"/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$CANDIDATE""#
        ))
        let link = try #require(script.range(of: #""$HANDOFF" link "$WORK/Resume.command" "$RECOVERY_LINK""#))
        let publish = try #require(script.range(of: #""$HANDOFF" publish "$DST" "$ORIGIN" "$CANDIDATE""#))
        let pending = try #require(script.range(of: #"0) "$WORK/Resume.command" || true ;;"#))
        #expect(copy.lowerBound < verify.lowerBound)
        #expect(verify.lowerBound < link.lowerBound)
        #expect(link.lowerBound < publish.lowerBound)
        #expect(publish.lowerBound < pending.lowerBound)

        let discard = try #require(script.range(of: #""$WORK/UpdateHandoff" discard-unpublished "$DST""#))
        let launch = try #require(script.range(of: #""$WORK/UpdateHandoff" launch "$DST""#))
        let confirmed = try #require(script.range(of: #"[ -f "$WORK/Started" ]"#))
        let remove = try #require(script.range(of: #"/bin/rm -rf "$WORK""#, range: confirmed.upperBound..<script.endIndex))
        #expect(discard.lowerBound < launch.lowerBound)
        #expect(launch.lowerBound < confirmed.lowerBound)
        #expect(confirmed.lowerBound < remove.lowerBound)
    }

    @Test("A failed Community relaunch can reveal the verified installed app in Finder")
    func communityLaunchFailureRevealsVerifiedInstalledCopy() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let controller = try String(
            contentsOf: root.appending(path: "Native/CommunityUpdateHandoff.swift"),
            encoding: .utf8
        )
        #expect(controller.contains("if failed, !self.update.started() { self.showLaunchNotice(failed: true) }"))
        #expect(controller.contains("showLaunchNotice(failed: false)"))
        #expect(controller.contains("LaunchNotice.resolve(failed: failed, verified: update.canLaunch())"))
        #expect(controller.contains("canRevealInstalledApp: notice.canReveal"))
        #expect(controller.contains("action = #selector(revealInstalledApp)"))

        let start = try #require(controller.range(of: "@objc private func revealInstalledApp()"))
        let end = try #require(controller.range(of: "\n    }", range: start.upperBound..<controller.endIndex))
        let reveal = controller[start.lowerBound..<end.upperBound]
        let verification = try #require(reveal.range(of: "guard update.canLaunch()"))
        let selection = try #require(reveal.range(of: "activateFileViewerSelecting([update.destination])"))
        #expect(verification.lowerBound < selection.lowerBound)
        #expect(reveal.contains("!diskRestored"))
        #expect(!reveal.contains("update.previous"))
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
