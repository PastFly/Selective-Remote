import Darwin
import Foundation

struct UpdatePublisherIdentity: Equatable, Sendable {
    let bundleIdentifier: String
    let teamIdentifier: String

    private func escapedRequirementLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: #"\"#, with: #"\\"#)
            .replacingOccurrences(of: #"""#, with: #"\""#)
    }

    var requirementSource: String {
        let bundle = escapedRequirementLiteral(bundleIdentifier)
        let team = escapedRequirementLiteral(teamIdentifier)
        return """
        anchor apple generic and identifier "\(bundle)" and \
        certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
        certificate leaf[subject.OU] = "\(team)"
        """
    }

    var requirementArgument: String { "=" + requirementSource }

    static func official(from bundle: Bundle) throws -> Self {
        guard let bundleIdentifier = bundle.bundleIdentifier,
              !bundleIdentifier.isEmpty,
              let teamIdentifier = bundle.object(
                forInfoDictionaryKey: "SelectiveRemoteExpectedTeamIdentifier"
              ) as? String,
              teamIdentifier.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
            throw UpdateInstallerError.missingPublisherIdentity
        }
        return Self(bundleIdentifier: bundleIdentifier, teamIdentifier: teamIdentifier)
    }
}

enum UpdatePublisherSignatureKind: Equatable, Sendable {
    case developerIDApplication
    case adHoc
    case otherCertificate
    case unsigned
}

struct UpdatePublisherEvidence: Equatable, Sendable {
    let integrityValid: Bool
    let bundleIdentifier: String?
    let teamIdentifier: String?
    let signatureKind: UpdatePublisherSignatureKind
}

enum UpdatePublisherPolicy {
    static func accepts(
        _ evidence: UpdatePublisherEvidence,
        expected: UpdatePublisherIdentity
    ) -> Bool {
        evidence.integrityValid
            && evidence.bundleIdentifier == expected.bundleIdentifier
            && evidence.teamIdentifier == expected.teamIdentifier
            && evidence.signatureKind == .developerIDApplication
    }
}

enum UpdatePublisherVerifier {
    static func verifyApplication(
        at applicationURL: URL,
        expected: UpdatePublisherIdentity
    ) throws {
        let candidateBundle = Bundle(url: applicationURL)
        let candidateIdentifier = candidateBundle?.bundleIdentifier

        do {
            _ = try runCodesign([
                "--verify", "--deep", "--strict", applicationURL.path,
            ])
            let signingDetails = try runCodesign([
                "-d", "--verbose=4", applicationURL.path,
            ])
            let teamIdentifier = signingDetails
                .split(separator: "\n")
                .first(where: { $0.hasPrefix("TeamIdentifier=") })
                .map { String($0.dropFirst("TeamIdentifier=".count)) }
            _ = try runCodesign([
                "--verify", "--deep", "--strict",
                "-R", expected.requirementArgument,
                applicationURL.path,
            ])
            let evidence = UpdatePublisherEvidence(
                integrityValid: true,
                bundleIdentifier: candidateIdentifier,
                teamIdentifier: teamIdentifier,
                signatureKind: .developerIDApplication
            )
            guard UpdatePublisherPolicy.accepts(evidence, expected: expected) else {
                throw UpdateInstallerError.invalidPublisherIdentity
            }
        } catch let error as UpdateInstallerError {
            throw error
        } catch {
            throw UpdateInstallerError.invalidPublisherIdentity
        }
    }

    static func communityRequirement(at applicationURL: URL) throws -> String {
        do {
            _ = try runCodesign(["--verify", "--deep", "--strict", applicationURL.path])
            let details = try runCodesign(["-d", "--verbose=4", applicationURL.path])
                .split(separator: "\n")
            guard details.contains("Signature=adhoc"),
                  let codeHash = details.first(where: { $0.hasPrefix("CDHash=") })?.dropFirst("CDHash=".count),
                  codeHash.range(of: #"^[a-f0-9]{40}$"#, options: .regularExpression) != nil
            else { throw UpdateInstallerError.invalidApplicationSignature }
            let requirement = "=cdhash H\"\(codeHash)\""
            _ = try runCodesign(["--verify", "--deep", "--strict", "-R", requirement, applicationURL.path])
            return requirement
        } catch {
            throw UpdateInstallerError.invalidApplicationSignature
        }
    }

    private static func runCodesign(_ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateInstallerError.invalidPublisherIdentity
        }
        return String(decoding: data, as: UTF8.self)
    }
}

enum UpdateBundleRelease {
    static func matches(
        _ info: [String: Any],
        manifest: SelectiveRemoteUpdateManifest
    ) -> Bool {
        guard info["CFBundleShortVersionString"] as? String == manifest.version,
              let build = info["CFBundleVersion"] as? String,
              Int(build) == manifest.build
        else { return false }

        // Stable bundles shipped before release channels have no separate release label.
        let label = info["SelectiveRemoteReleaseVersion"] ?? manifest.version
        return label as? String == (manifest.releaseVersion ?? manifest.version)
    }
}

enum UpdateInstallationScript {
    static let rollbackArgument = "--selective-remote-update-rolled-back"
    enum StartupReceiptError: Error { case unavailable }

    // Launch Services may restart this app directly from System Settings without the original arguments.
    static func recordCommunityStartup(_ marker: String, bundleURL: URL = Bundle.main.bundleURL) throws {
        guard marker == "Initializing" || marker == "Started",
              bundleURL.lastPathComponent == "Selective Remote.app"
        else { return }

        let isTranslocated = bundleURL.path.contains("/AppTranslocation/")
        guard !isTranslocated || marker == "Initializing" else { return }
        let installedBundle = isTranslocated
            ? URL(filePath: "/Applications/Selective Remote.app", directoryHint: .isDirectory)
            : bundleURL
        var installed = stat()
        guard lstat(installedBundle.path, &installed) == 0,
              installed.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { return }
        let installedID = "\(installed.st_dev):\(installed.st_ino)"
        let parent = installedBundle.deletingLastPathComponent()
        guard let directories = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: nil
        ) else { return }
        let pending = directories.filter { $0.lastPathComponent.hasPrefix(".selective-remote-update.") }
        if isTranslocated, !pending.isEmpty {
            // The copied code could still write to storage. Disallow rollback even though
            // a translocated process cannot acknowledge startup at the installed path.
            guard let runningRequirement = try? UpdatePublisherVerifier.communityRequirement(at: bundleURL),
                  runningRequirement == (try? UpdatePublisherVerifier.communityRequirement(at: installedBundle))
            else { return }
        }
        for directory in pending {
            if try writeReceipt(marker, in: directory, installedID: installedID) { return }
        }
    }

    private static func writeReceipt(_ marker: String, in directory: URL, installedID: String) throws -> Bool {
        let work = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard work >= 0 else { return false }
        defer { close(work) }
        var status = stat()
        guard fstat(work, &status) == 0, status.st_uid == getuid(), status.st_mode & 0o077 == 0
        else { return false }

        let expected = openat(work, "Expected", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard expected >= 0 else { return false }
        defer { close(expected) }
        guard fstat(expected, &status) == 0, status.st_uid == getuid(),
              status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              status.st_mode & 0o077 == 0, status.st_nlink == 1
        else { return false }
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = bytes.withUnsafeMutableBytes { read(expected, $0.baseAddress, $0.count) }
        guard count > 0, count < bytes.count,
              String(decoding: bytes.prefix(count), as: UTF8.self)
                .trimmingCharacters(in: .newlines) == installedID
        else { return false }

        if marker == "Started", !validPrivateReceipt("Initializing", in: work) {
            throw StartupReceiptError.unavailable
        }
        let receipt = openat(work, marker, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        if receipt >= 0 {
            close(receipt)
            return true
        }
        guard errno == EEXIST, validPrivateReceipt(marker, in: work) else {
            throw StartupReceiptError.unavailable
        }
        return true
    }

    private static func validPrivateReceipt(_ marker: String, in directory: Int32) -> Bool {
        var status = stat()
        return fstatat(directory, marker, &status, AT_SYMLINK_NOFOLLOW) == 0 &&
            status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) &&
            status.st_uid == getuid() && status.st_mode & 0o077 == 0 && status.st_nlink == 1
    }

    static func make() -> String {
        #"""
#!/bin/sh
set -eu
umask 077
PID="$1"
SRC="$2"
DST="$3"
MOUNT="$4"
DMG="$5"
CLEANUP_DMG="$6"
PUBLISHER_REQUIREMENT="$7"
ORIGIN="$8"
PRIVATE_IMAGE_DIRECTORY="$9"
RECOVERY_HELPER="${10}"
PREVIOUS_REQUIREMENT="${11}"
LANGUAGE="${12}"

WORK=""
HANDOFF=""
KEEP_WORK=0
BACKUP=""
INSTALLED_ID=""
cleanup() {
    status=$?
    if [ -n "$MOUNT" ]; then
        /usr/bin/hdiutil detach "$MOUNT" >/dev/null 2>&1 || true
    fi
    if [ -n "$PRIVATE_IMAGE_DIRECTORY" ]; then
        /bin/rm -rf "$PRIVATE_IMAGE_DIRECTORY"
    fi
    if [ -n "$WORK" ] && [ ! -e "$BACKUP" ] && [ "$KEEP_WORK" = "0" ]; then
        /bin/rm -rf "$WORK"
    fi
    if [ "$status" = "0" ]; then
        if [ "$CLEANUP_DMG" = "1" ]; then
            /bin/rm -f "$DMG"
        fi
    fi
    /bin/rm -f "$0"
}
trap cleanup EXIT

reopen_previous_app() {
    if [ -n "$PRIVATE_IMAGE_DIRECTORY" ]; then
        /usr/bin/open "$1" --args \#(rollbackArgument) >/dev/null 2>&1 || true
    else
        /usr/bin/open "$1" >/dev/null 2>&1 || true
    fi
}

move_without_replacing() {
    if [ -n "$HANDOFF" ]; then
        "$HANDOFF" move "$1" "$2"
    else
        /bin/mv -nh "$1" "$2"
    fi
}

rollback() {
    if [ -n "$INSTALLED_ID" ] &&
        [ "$(/usr/bin/stat -f '%d:%i' "$DST" 2>/dev/null || true)" = "$INSTALLED_ID" ]; then
        move_without_replacing "$DST" "$WORK/Failed.app" || true
    fi
    if [ -n "$BACKUP" ] && [ -d "$BACKUP" ]; then
        move_without_replacing "$BACKUP" "$DST" || true
        if [ -d "$BACKUP" ]; then
            reopen_previous_app "$BACKUP"
            exit 1
        fi
    fi
    reopen_previous_app "$ORIGIN"
    exit 1
}

remaining=300
while /bin/kill -0 "$PID" 2>/dev/null; do
    [ "$remaining" -gt 0 ] || exit 1
    remaining=$((remaining - 1))
    /bin/sleep 0.2
done

WORK=$(/usr/bin/mktemp -d "${DST%/*}/.selective-remote-update.XXXXXX") || rollback
BACKUP="$WORK/Previous.app"
CANDIDATE="$WORK/Replacement.app"
/usr/bin/ditto --extattr --qtn "$SRC" "$CANDIDATE" || rollback
/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$CANDIDATE" || rollback
if [ -n "$PRIVATE_IMAGE_DIRECTORY" ]; then
    /usr/bin/codesign --verify --deep --strict -R "$PREVIOUS_REQUIREMENT" "$ORIGIN" || rollback
    /usr/bin/ditto --extattr --qtn "$RECOVERY_HELPER" "$WORK/UpdateHandoff" || rollback
    /usr/bin/codesign --verify --strict "$WORK/UpdateHandoff" || rollback
    HANDOFF="$WORK/UpdateHandoff"
    # Refuse the handoff if the copy lost its downloaded-app quarantine.
    /usr/bin/xattr -p com.apple.quarantine "$CANDIDATE" >/dev/null || rollback
    if /usr/bin/hdiutil detach "$MOUNT" >/dev/null 2>&1; then MOUNT=""; fi
fi

CANDIDATE_ID=$(/usr/bin/stat -f '%d:%i' "$CANDIDATE") || rollback
if [ -n "$HANDOFF" ]; then
    printf '%s\n' "$CANDIDATE_ID" > "$WORK/Expected" || rollback
fi
[ ! -L "$DST" ] || rollback
if [ "$ORIGIN" = "$DST" ]; then
    [ -d "$DST" ] || rollback
    move_without_replacing "$DST" "$BACKUP" || rollback
else
    [ ! -e "$DST" ] || rollback
fi
move_without_replacing "$CANDIDATE" "$DST" || rollback
[ ! -e "$CANDIDATE" ] || rollback
INSTALLED_ID="$CANDIDATE_ID"
/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$DST" || rollback
if [ -n "$HANDOFF" ]; then
    KEEP_WORK=1
    result=0
    "$HANDOFF" launch "$DST" "$ORIGIN" "$WORK" "$PUBLISHER_REQUIREMENT" \
        "$PREVIOUS_REQUIREMENT" "$LANGUAGE" "$INSTALLED_ID" || result=$?
    if [ "$result" = "0" ] && [ -f "$WORK/Started" ] && [ ! -L "$WORK/Started" ] &&
        [ "$(/usr/bin/stat -f '%d:%i' "$DST" 2>/dev/null)" = "$INSTALLED_ID" ] &&
        /usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$DST"; then
        /bin/rm -rf "$BACKUP"
        KEEP_WORK=0
    elif [ "$result" = "20" ]; then
        KEEP_WORK=0
    elif [ "$result" = "64" ]; then
        # The helper rejected its inputs before requesting any launch.
        KEEP_WORK=0
        rollback
    fi
elif /usr/bin/open "$DST"; then
    /bin/rm -rf "$BACKUP"
else
    rollback
fi
"""#
    }
}
