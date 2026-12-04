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

    @Test("A partial copy leaves the original app at its installed path")
    func partialCopyLeavesOriginalInstalled() throws {
        let result = try runInstaller(failingAt: "copy")

        #expect(result.exitCode != 0)
        #expect(result.events == ["copy:original", "open:original", "detach"])
        #expect(result.installedPayload == "original")
        #expect(result.downloadRetained)
        #expect(result.stagingCount == 0)
    }

    @Test("Publisher refusal leaves the original app at its installed path")
    func publisherRefusalLeavesOriginalInstalled() throws {
        let result = try runInstaller(failingAt: "verify")

        #expect(result.exitCode != 0)
        #expect(result.events == ["copy:original", "verify:original", "open:original", "detach"])
        #expect(result.installedPayload == "original")
        #expect(result.downloadRetained)
        #expect(result.stagingCount == 0)
    }

    @Test("The installer verifies the staged app before replacing the original")
    func stagedApplicationIsVerifiedBeforeReplacement() throws {
        let result = try runInstaller()

        #expect(result.exitCode == 0)
        #expect(result.events == ["copy:original", "verify:original", "open:candidate", "detach"])
        #expect(result.installedPayload == "candidate")
        #expect(!result.downloadRetained)
        #expect(result.stagingCount == 0)
    }

    @Test("A failed open restores the original app and retains the download")
    func failedOpenRestoresOriginal() throws {
        let result = try runInstaller(failingAt: "open")

        #expect(result.exitCode != 0)
        #expect(result.events == ["copy:original", "verify:original", "open:candidate", "open:original", "detach"])
        #expect(result.installedPayload == "original")
        #expect(result.downloadRetained)
        #expect(result.stagingCount == 0)
    }

    @Test("The original backup survives when both promotion and restoration fail")
    func failedPromotionKeepsUnrestoredBackup() throws {
        let result = try runInstaller(failingAt: "promote-and-restore")

        #expect(result.exitCode != 0)
        #expect(result.events == ["copy:original", "verify:original", "move-refused:candidate", "move-refused:original", "detach"])
        #expect(result.installedPayload == nil)
        #expect(result.downloadRetained)
        #expect(result.stagingCount == 1)
        #expect(result.backupPayloads == ["original"])
    }

    @Test("The installer keeps the backup if a different bundle appears during launch")
    func changedDestinationKeepsBackup() throws {
        let result = try runInstaller(failingAt: "destination-changed")

        #expect(result.exitCode != 0)
        #expect(result.events == ["copy:original", "verify:original", "open:candidate", "detach"])
        #expect(result.installedPayload == "other")
        #expect(result.downloadRetained)
        #expect(result.stagingCount == 1)
        #expect(result.backupPayloads == ["original"])
    }

    @Test("The installer leaves the original app in place if it was reopened during staging")
    func reopenedOriginalIsNotReplaced() throws {
        let result = try runInstaller(failingAt: "reopened")

        #expect(result.exitCode != 0)
        #expect(result.events == ["copy:original", "verify:original", "detach"])
        #expect(result.installedPayload == "original")
        #expect(result.downloadRetained)
        #expect(result.stagingCount == 0)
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

    private struct InstallerRun {
        let exitCode: Int32
        let events: [String]
        let installedPayload: String?
        let downloadRetained: Bool
        let stagingCount: Int
        let backupPayloads: [String]
    }

    private func runInstaller(failingAt failure: String = "") throws -> InstallerRun {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("Official update test \(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }

        let installed = root.appendingPathComponent("Installed App.app")
        let source = root.appendingPathComponent("Mounted App.app")
        let download = root.appendingPathComponent("Downloaded image.dmg")
        let receipt = root.appendingPathComponent("events")
        let scriptURL = root.appendingPathComponent("installer.sh")
        for (bundle, payload) in [(installed, "original"), (source, "candidate")] {
            try files.createDirectory(at: bundle, withIntermediateDirectories: false)
            try payload.write(to: bundle.appendingPathComponent("payload"), atomically: false, encoding: .utf8)
        }
        try "test download".write(to: download, atomically: false, encoding: .utf8)

        // The script still carries out the real filesystem transaction. Intercept
        // disk image handling, copying, signature validation and Launch Services.
        let fakeTool = #"""
        #!/bin/sh
        set -eu
        observe() {
            payload=absent
            if [ -f "$TEST_INSTALLED/payload" ]; then
                payload=$(/bin/cat "$TEST_INSTALLED/payload")
            fi
            printf '%s:%s\n' "$1" "$payload" >> "$TEST_RECEIPT"
        }
        case "$(/usr/bin/basename "$0")" in
            ditto)
                observe copy
                [ "$1" = "$TEST_SOURCE" ]
                /bin/mkdir -p "$2"
                if [ "$TEST_FAILURE" = copy ]; then
                    printf partial > "$2/payload"
                    exit 51
                fi
                /bin/cp "$1/payload" "$2/payload"
                ;;
            codesign)
                observe verify
                [ "$#" = 6 ]
                [ "$1" = --verify ]
                [ "$2" = --deep ]
                [ "$3" = --strict ]
                [ "$4" = -R ]
                [ "$5" = "$TEST_REQUIREMENT" ]
                [ "$(/bin/cat "$6/payload")" = candidate ]
                [ "$TEST_FAILURE" != verify ] || exit 52
                ;;
            open)
                observe open
                [ "$#" = 1 ]
                [ "$1" = "$TEST_INSTALLED" ]
                if [ "$TEST_FAILURE" = open ] && [ "$payload" = candidate ]; then
                    exit 53
                fi
                if [ "$TEST_FAILURE" = destination-changed ] && [ "$payload" = candidate ]; then
                    /bin/mv "$TEST_INSTALLED" "$TEST_SOURCE/displaced"
                    /bin/mkdir "$TEST_INSTALLED"
                    printf other > "$TEST_INSTALLED/payload"
                fi
                ;;
            hdiutil)
                [ "$#" = 2 ]
                [ "$1" = detach ]
                [ "$2" = "$TEST_MOUNT" ]
                printf 'detach\n' >> "$TEST_RECEIPT"
                ;;
            ps)
                [ "$#" = 4 ]
                [ "$1" = -A ] && [ "$2" = -ww ] && [ "$3" = -o ] && [ "$4" = comm= ] || exit 55
                if [ "$TEST_FAILURE" = reopened ]; then
                    printf '%s\n' "$TEST_EXECUTABLE"
                fi
                ;;
            mv)
                if [ "$TEST_FAILURE" = promote-and-restore ] && [ "$2" = "$TEST_INSTALLED" ]; then
                    printf 'move-refused:%s\n' "$(/bin/cat "$1/payload")" >> "$TEST_RECEIPT"
                    exit 54
                fi
                exec /bin/mv "$@"
                ;;
        esac
        """#
        var script = UpdateInstallationScript.make()
        for command in ["/usr/bin/ditto", "/usr/bin/codesign", "/usr/bin/open", "/usr/bin/hdiutil", "/bin/mv", "/bin/ps"] {
            let name = URL(fileURLWithPath: command).lastPathComponent
            try #require(script.contains(command))
            let tool = root.appendingPathComponent(name)
            try fakeTool.write(to: tool, atomically: false, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
            let quotedTool = "'" + tool.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            script = script.replacingOccurrences(of: command, with: quotedTool)
        }
        try script.write(to: scriptURL, atomically: false, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let mount = root.appendingPathComponent("Mount point")
        let requirement = expected.requirementArgument
        let installedExecutable = installed.appendingPathComponent("Contents/MacOS/SelectiveRemote").path
        process.arguments = [scriptURL.path, "2147483647", source.path, installed.path, mount.path,
                             download.path, "1", requirement, installedExecutable]
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "TEST_INSTALLED": installed.path,
            "TEST_SOURCE": source.path,
            "TEST_MOUNT": mount.path,
            "TEST_RECEIPT": receipt.path,
            "TEST_REQUIREMENT": requirement,
            "TEST_EXECUTABLE": installedExecutable,
            "TEST_FAILURE": failure,
        ]
        try process.run()
        process.waitUntilExit()
        let directories = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]).filter {
            try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        }
        let staging = directories.filter {
            $0.lastPathComponent != installed.lastPathComponent && $0.lastPathComponent != source.lastPathComponent
        }
        let backupPayloads = try staging.compactMap { stage -> String? in
            let marker = stage.appendingPathComponent("Previous.app/payload")
            return files.fileExists(atPath: marker.path) ? try String(contentsOf: marker, encoding: .utf8) : nil
        }
        let installedMarker = installed.appendingPathComponent("payload")
        return InstallerRun(
            exitCode: process.terminationStatus,
            events: try String(contentsOf: receipt, encoding: .utf8).split(separator: "\n").map(String.init),
            installedPayload: files.fileExists(atPath: installedMarker.path)
                ? try String(contentsOf: installedMarker, encoding: .utf8) : nil,
            downloadRetained: files.fileExists(atPath: download.path),
            stagingCount: staging.count,
            backupPayloads: backupPayloads
        )
    }
}
