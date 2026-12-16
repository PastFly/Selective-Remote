import Darwin
import Foundation
import Security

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

    static func runningCommunityCodeMatches(_ expected: String) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard expected.hasPrefix("=cdhash "),
              SecCodeCopySelf(flags, &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(String(expected.dropFirst()) as CFString, flags, &requirement) == errSecSuccess,
              let requirement
        else { return false }
        return SecCodeCheckValidity(code, flags, requirement) == errSecSuccess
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

    // System Settings may open the replacement with its own launch arguments and location.
    static func recordCommunityStartup(_ marker: String, bundleURL: URL = Bundle.main.bundleURL) throws {
        guard marker == "Initializing" || marker == "Started",
              bundleURL.lastPathComponent == "Selective Remote.app"
        else { return }

        let running = bundleURL.standardizedFileURL
        let destination = CommunityInstalledApplication.destination
        if try recordCommunityStartup(marker, at: running) { return }

        // Pick only our fixed installation destination. A matching pending update
        // and the running code's identity are required for a launch from another URL.
        guard running != destination,
              !pendingUpdateDirectories(beside: destination).isEmpty,
              let verified = CommunityInstalledApplication.verify(running: running)
        else { return }
        _ = try recordCommunityStartup(marker, at: destination, verified: verified)
    }

    private static func pendingUpdateDirectories(beside bundle: URL) -> [URL] {
        let parent = bundle.deletingLastPathComponent()
        let directories = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
        return (directories ?? []).filter { $0.lastPathComponent.hasPrefix(".selective-remote-update.") }
    }

    private static func recordCommunityStartup(
        _ marker: String,
        at installedBundle: URL,
        verified: CommunityInstalledApplication? = nil
    ) throws -> Bool {
        var installed = stat()
        guard lstat(installedBundle.path, &installed) == 0,
              let identity = CommunityUpdateDirectoryIdentity(at: installedBundle, matching: installed),
              verified?.stillIdentifies(installedBundle, matching: installed) != false
        else { return false }
        let confirmsInstall = marker == "Started" && installedBundle == CommunityInstalledApplication.destination
        for directory in pendingUpdateDirectories(beside: installedBundle) {
            if try writeReceipt(marker, in: directory, identity: identity, confirm: confirmsInstall ? {
                guard let proof = verified ?? CommunityInstalledApplication.verify(running: installedBundle),
                      proof.stillIdentifies(installedBundle, matching: installed)
                else { throw StartupReceiptError.unavailable }
                try proof.remember(in: .standard)
            } : nil) {
                return true
            }
        }
        return false
    }

    private static func writeReceipt(
        _ marker: String,
        in directory: URL,
        identity: CommunityUpdateDirectoryIdentity,
        confirm: (() throws -> Void)?
    ) throws -> Bool {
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
              identity.matches(String(decoding: bytes.prefix(count), as: UTF8.self).trimmingCharacters(in: .newlines))
        else { return false }

        var restoring = stat()
        guard fstatat(work, "Restoring", &restoring, AT_SYMLINK_NOFOLLOW) == -1, errno == ENOENT
        else { throw StartupReceiptError.unavailable }
        if marker == "Started", !validPrivateReceipt("Initializing", in: work) {
            throw StartupReceiptError.unavailable
        }
        try confirm?()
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
PREVIOUS_ID="${13}"
RECOVERY_REQUIREMENT="${14:-}"

WORK=""
RECOVERY_LINK=""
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
    if [ -n "$WORK" ] && [ "$KEEP_WORK" = "0" ]; then
        if [ -n "$PRIVATE_IMAGE_DIRECTORY" ]; then
            if [ -n "$RECOVERY_LINK" ] &&
                [ "$(/usr/bin/readlink "$RECOVERY_LINK" 2>/dev/null)" = "$WORK/Resume.command" ]; then
                /bin/rm -f "$RECOVERY_LINK"
            fi
            /bin/rm -rf "$WORK"
        elif [ ! -e "$BACKUP" ]; then
            /bin/rm -rf "$WORK"
        fi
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
        if /usr/bin/codesign --verify --strict -R "$RECOVERY_REQUIREMENT" "$RECOVERY_HELPER" &&
            [ "$("$RECOVERY_HELPER" identity "$1" 2>/dev/null)" = "$PREVIOUS_ID" ] &&
            /usr/bin/codesign --verify --deep --strict -R "$PREVIOUS_REQUIREMENT" "$1"; then
            /usr/bin/open "$1" --args \#(rollbackArgument) >/dev/null 2>&1 || true
        fi
    else
        /usr/bin/open "$1" >/dev/null 2>&1 || true
    fi
}

rollback() {
    if [ -n "$PRIVATE_IMAGE_DIRECTORY" ]; then
        # Community uses this path only before the candidate is published.
        reopen_previous_app "$ORIGIN"
        exit 1
    fi
    if [ -n "$INSTALLED_ID" ] &&
        [ "$(/usr/bin/stat -f '%d:%i' "$DST" 2>/dev/null || true)" = "$INSTALLED_ID" ]; then
        /bin/mv -nh "$DST" "$WORK/Failed.app" || true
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
if [ -n "$PRIVATE_IMAGE_DIRECTORY" ] && [ "$ORIGIN" = "$DST" ]; then
    # Atomic exchange leaves the prior bundle at this exact path.
    CANDIDATE="$BACKUP"
fi
/usr/bin/ditto --extattr --qtn "$SRC" "$CANDIDATE" || rollback
/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$CANDIDATE" || rollback
if [ -n "$PRIVATE_IMAGE_DIRECTORY" ]; then
    /usr/bin/codesign --verify --deep --strict -R "$PREVIOUS_REQUIREMENT" "$ORIGIN" || rollback
    /usr/bin/ditto --extattr --qtn "$RECOVERY_HELPER" "$WORK/UpdateHandoff" || rollback
    /usr/bin/codesign --verify --strict -R "$RECOVERY_REQUIREMENT" "$WORK/UpdateHandoff" || rollback
    HANDOFF="$WORK/UpdateHandoff"
    # Refuse the handoff if the copy lost its downloaded-app quarantine.
    /usr/bin/xattr -p com.apple.quarantine "$CANDIDATE" >/dev/null || rollback
    if /usr/bin/hdiutil detach "$MOUNT" >/dev/null 2>&1; then MOUNT=""; fi
fi

if [ -n "$HANDOFF" ]; then
    CANDIDATE_ID=$("$HANDOFF" identity "$CANDIDATE") || rollback
    printf '%s\n' "$CANDIDATE_ID" > "$WORK/Expected" || rollback
    RECOVERY_LINK="${DST%/*}/Selective Remote Update.command"
    WORK_ID=$("$HANDOFF" identity "$WORK") || rollback
    /bin/cat > "$WORK/Recover.sh" <<'RECOVERY_DRIVER' || rollback
#!/bin/sh
set -eu

DST="$1"
ORIGIN="$2"
WORK="$3"
CANDIDATE_REQUIREMENT="$4"
PREVIOUS_REQUIREMENT="$5"
LANGUAGE="$6"
INSTALLED_ID="$7"
PREVIOUS_ID="$8"
WORK_ID="$9"
RECOVERY_REQUIREMENT="${10}"
RECOVERY_LINK="${DST%/*}/Selective Remote Update.command"

verify_work() {
    [ "${WORK%/*}" = "${DST%/*}" ] || return 1
    case "${WORK##*/}" in .selective-remote-update.*) ;; *) return 1 ;; esac
    [ ! -L "$WORK" ] && [ ! -L "$WORK/UpdateHandoff" ] &&
        /usr/bin/codesign --verify --strict -R "$RECOVERY_REQUIREMENT" "$WORK/UpdateHandoff" &&
        [ "$("$WORK/UpdateHandoff" identity "$WORK" 2>/dev/null)" = "$WORK_ID" ]
}

verify_previous() {
    [ "$("$WORK/UpdateHandoff" identity "$ORIGIN" 2>/dev/null)" = "$PREVIOUS_ID" ] &&
        /usr/bin/codesign --verify --deep --strict -R "$PREVIOUS_REQUIREMENT" "$ORIGIN"
}

verify_work || exit 1
STAGED="$WORK/Replacement.app"
if [ "$DST" = "$ORIGIN" ]; then STAGED="$WORK/Previous.app"; fi
result=0
if "$WORK/UpdateHandoff" discard-unpublished "$DST" "$ORIGIN" "$STAGED" "$PREVIOUS_ID" "$INSTALLED_ID" \
    "$PREVIOUS_REQUIREMENT" "$CANDIDATE_REQUIREMENT"; then
    verify_previous || exit 1
    /usr/bin/open "$ORIGIN" --args \#(rollbackArgument) >/dev/null 2>&1 || true
    result=20
elif [ -f "$WORK/Restoring" ] && [ ! -L "$WORK/Restoring" ] &&
    [ "$(/usr/bin/stat -f '%Lp:%u:%l' "$WORK/Restoring" 2>/dev/null)" = "600:$(/usr/bin/id -u):1" ] &&
    { [ "$DST" = "$ORIGIN" ] || { [ ! -e "$DST" ] && [ ! -L "$DST" ]; }; } &&
    verify_previous; then
    /usr/bin/open "$ORIGIN" --args \#(rollbackArgument) >/dev/null 2>&1 || true
    result=20
else
    "$WORK/UpdateHandoff" launch "$DST" "$ORIGIN" "$WORK" "$CANDIDATE_REQUIREMENT" \
        "$PREVIOUS_REQUIREMENT" "$LANGUAGE" "$INSTALLED_ID" || result=$?
fi
if [ "$result" = "0" ]; then
    [ -f "$WORK/Started" ] && [ ! -L "$WORK/Started" ] &&
        [ "$("$WORK/UpdateHandoff" identity "$DST" 2>/dev/null)" = "$INSTALLED_ID" ] &&
        /usr/bin/codesign --verify --deep --strict -R "$CANDIDATE_REQUIREMENT" "$DST" || exit 1
elif [ "$result" = "20" ]; then
    verify_previous || exit 1
else
    exit "$result"
fi

verify_work || exit 1
if [ "$(/usr/bin/readlink "$RECOVERY_LINK" 2>/dev/null)" = "$WORK/Resume.command" ]; then
    /bin/rm -f "$RECOVERY_LINK"
fi
/bin/rm -rf "$WORK"
RECOVERY_DRIVER
    # Finder can resume the same checked handoff after Quit or restart. Quote each
    # argument for Bash, and publish the shortcut before exchanging app directories.
    /bin/bash -c '
        printf "%s\n" "#!/bin/bash"
        printf "exec /bin/sh"
        for value do printf " %q" "$value"; done
        printf "\n"
    ' recovery "$WORK/Recover.sh" "$DST" "$ORIGIN" "$WORK" "$PUBLISHER_REQUIREMENT" \
        "$PREVIOUS_REQUIREMENT" "$LANGUAGE" "$CANDIDATE_ID" "$PREVIOUS_ID" "$WORK_ID" "$RECOVERY_REQUIREMENT" \
        > "$WORK/Resume.command" || rollback
    /bin/chmod 700 "$WORK/Resume.command" || rollback
    "$HANDOFF" link "$WORK/Resume.command" "$RECOVERY_LINK" || rollback

    # The candidate might become visible after the native call. Only the recovery
    # helper may restore the previous copy, under the lease and before storage starts.
    KEEP_WORK=1
    result=0
    "$HANDOFF" publish "$DST" "$ORIGIN" "$CANDIDATE" "$PREVIOUS_ID" "$CANDIDATE_ID" \
        "$PREVIOUS_REQUIREMENT" "$PUBLISHER_REQUIREMENT" || result=$?
    case "$result" in
        0) "$WORK/Resume.command" || true ;;
        64|70) KEEP_WORK=0; rollback ;;
        *) /usr/bin/open -R "$RECOVERY_LINK" >/dev/null 2>&1 || true ;;
    esac
    exit 0
fi

CANDIDATE_ID=$(/usr/bin/stat -f '%d:%i' "$CANDIDATE") || rollback
[ ! -L "$DST" ] || rollback
if [ "$ORIGIN" = "$DST" ]; then
    [ -d "$DST" ] || rollback
    /bin/mv -nh "$DST" "$BACKUP" || rollback
else
    [ ! -e "$DST" ] || rollback
fi
/bin/mv -nh "$CANDIDATE" "$DST" || rollback
[ ! -e "$CANDIDATE" ] || rollback
INSTALLED_ID="$CANDIDATE_ID"
/usr/bin/codesign --verify --deep --strict -R "$PUBLISHER_REQUIREMENT" "$DST" || rollback
if /usr/bin/open "$DST"; then
    /bin/rm -rf "$BACKUP"
else
    rollback
fi
"""#
    }
}
