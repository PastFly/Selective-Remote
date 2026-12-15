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
    private static let launchReceiptArgument = "--selective-remote-update-started"
    private static let launchReceiptFile = "Started"

    static func acknowledgeCommunityLaunch(
        bundleURL: URL = Bundle.main.bundleURL,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        guard let argument = arguments.firstIndex(of: launchReceiptArgument),
              argument + 1 < arguments.count, arguments[argument + 1].hasPrefix("/")
        else { return }

        let directory = URL(filePath: arguments[argument + 1], directoryHint: .isDirectory).standardizedFileURL
        let parent = bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
        guard bundleURL.lastPathComponent == "Selective Remote.app",
              !bundleURL.path.contains("/AppTranslocation/"),
              directory.deletingLastPathComponent().resolvingSymlinksInPath() == parent,
              directory.lastPathComponent.hasPrefix(".selective-remote-update.")
        else { return }

        let work = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard work >= 0 else { return }
        defer { close(work) }
        var status = stat()
        guard fstat(work, &status) == 0, status.st_uid == getuid(), status.st_mode & 0o077 == 0
        else { return }
        let receipt = openat(work, launchReceiptFile, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        if receipt >= 0 { close(receipt) }
    }

    static func make() -> String {
        #"""
#!/bin/sh
set -eu
PID="$1"
SRC="$2"
DST="$3"
MOUNT="$4"
DMG="$5"
CLEANUP_DMG="$6"
PUBLISHER_REQUIREMENT="$7"
ORIGIN="$8"
PRIVATE_IMAGE_DIRECTORY="$9"

WORK=""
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
    if [ -n "$WORK" ] && [ ! -e "$BACKUP" ]; then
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

rollback() {
    if [ -n "$INSTALLED_ID" ] &&
        [ "$(/usr/bin/stat -f '%d:%i' "$DST" 2>/dev/null || true)" = "$INSTALLED_ID" ]; then
        /bin/mv -h "$DST" "$WORK/Failed.app" || true
    fi
    if [ -n "$BACKUP" ] && [ -d "$BACKUP" ]; then
        /bin/mv -nh "$BACKUP" "$DST" || true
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
    # Refuse the handoff if the copy lost its downloaded-app quarantine.
    /usr/bin/xattr -p com.apple.quarantine "$CANDIDATE" >/dev/null || rollback
    if /usr/bin/hdiutil detach "$MOUNT" >/dev/null 2>&1; then MOUNT=""; fi
fi

[ ! -L "$DST" ] || rollback
if [ "$ORIGIN" = "$DST" ]; then
    [ -d "$DST" ] || rollback
    /bin/mv -h "$DST" "$BACKUP" || rollback
else
    [ ! -e "$DST" ] || rollback
fi
CANDIDATE_ID=$(/usr/bin/stat -f '%d:%i' "$CANDIDATE") || rollback
/bin/mv -nh "$CANDIDATE" "$DST" || rollback
[ ! -e "$CANDIDATE" ] || rollback
INSTALLED_ID="$CANDIDATE_ID"
/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$DST" || rollback
if [ -n "$PRIVATE_IMAGE_DIRECTORY" ]; then
    RECEIPT="$WORK/\#(launchReceiptFile)"
    /usr/bin/open "$DST" --args \#(launchReceiptArgument) "$WORK" || rollback
    remaining=100
    while [ ! -f "$RECEIPT" ] && [ "$remaining" -gt 0 ]; do
        remaining=$((remaining - 1))
        /bin/sleep 0.2
    done
    # Launch Services may accept a request without starting the application.
    # Keep the old app until the replacement has opened its workspace and window.
    if [ -f "$RECEIPT" ] && [ ! -L "$RECEIPT" ] &&
        [ "$(/usr/bin/stat -f '%d:%i' "$DST" 2>/dev/null)" = "$INSTALLED_ID" ] &&
        /usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$DST"; then
        /bin/rm -rf "$BACKUP"
    fi
elif /usr/bin/open "$DST"; then
    /bin/rm -rf "$BACKUP"
else
    rollback
fi
"""#
    }
}
