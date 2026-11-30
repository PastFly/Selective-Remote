import Foundation
import Testing
@testable import SelectiveRemote

struct CommunityUpdateInstallationTests {
    @Test("The Community installer commits after a running candidate acknowledges readiness")
    func commitsRunningCandidate() throws {
        let result = try runFixture(shouldLaunch: true)
        #expect(result.status == 0)
        #expect(result.installedVersion == "new")
        #expect(!result.restartedPrevious)
        #expect(!result.retainedStage)
    }

    @Test("The Community installer restores the previous app when the launched candidate exits")
    func restoresAfterFailedLaunch() throws {
        let result = try runFixture(shouldLaunch: false)
        #expect(result.status != 0)
        #expect(result.installedVersion == "old")
        #expect(result.restartedPrevious)
        #expect(!result.retainedStage)
    }

    private func runFixture(shouldLaunch: Bool) throws -> (
        status: Int32, installedVersion: String, restartedPrevious: Bool, retainedStage: Bool
    ) {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let working = root.appendingPathComponent("transaction")
        let candidate = working.appendingPathComponent("candidate.app")
        let installed = root.appendingPathComponent("Installed App.app")
        let restored = root.appendingPathComponent("restored")
        try files.createDirectory(at: candidate, withIntermediateDirectories: true)
        try files.createDirectory(at: installed, withIntermediateDirectories: false)
        try "old".write(to: installed.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        try "new".write(to: candidate.appendingPathComponent("version"), atomically: true, encoding: .utf8)

        let launcher = root.appendingPathComponent("open")
        let processLookup = root.appendingPathComponent("ps")
        try writeExecutable(
            """
            #!/bin/sh
            if [ "$2" != -W ]; then
                /usr/bin/touch "$TEST_RESTORED"
                exit 0
            fi
            working="$6"
            printf '%s' "$$" > "$working/started"
            [ "$TEST_SHOULD_LAUNCH" = yes ] || exit 1
            printf '%s' "$$" > "$working/ready"
            while [ -d "$working" ] && [ ! -f "$working/prepare" ]; do /bin/sleep 0.05; done
            [ -f "$working/prepare" ] || exit 1
            printf '%s' "$$" > "$working/accepted"
            while [ -d "$working" ] && [ ! -f "$working/finalized" ]; do /bin/sleep 0.05; done
            [ -f "$working/finalized" ] || exit 1
            printf '%s' "$$" > "$working/settled"
            while [ -d "$working" ]; do /bin/sleep 0.05; done
            """,
            at: launcher
        )
        try writeExecutable(
            """
            #!/bin/sh
            /bin/kill -0 "$2" 2>/dev/null || exit 1
            printf '%s' "$TEST_EXECUTABLE"
            """,
            at: processLookup
        )
        let script = root.appendingPathComponent("install.sh")
        try CommunityUpdateInstallationScript.make()
            .replacingOccurrences(of: "/usr/bin/codesign", with: "/usr/bin/true")
            .replacingOccurrences(of: "/usr/bin/open", with: launcher.path)
            .replacingOccurrences(of: "/bin/ps", with: processLookup.path)
            .write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            script.path, "2147483647", working.path, installed.path, "fixture",
            UUID().uuidString, root.appendingPathComponent("fixture.dmg").path, "0", "fixture", "previous",
        ]
        process.environment = [
            "TEST_EXECUTABLE": installed.appendingPathComponent("Contents/MacOS/SelectiveRemote").path,
            "TEST_RESTORED": restored.path,
            "TEST_SHOULD_LAUNCH": shouldLaunch ? "yes" : "no",
        ]
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        return (
            process.terminationStatus,
            try String(contentsOf: installed.appendingPathComponent("version"), encoding: .utf8),
            files.fileExists(atPath: restored.path),
            files.fileExists(atPath: working.path)
        )
    }

    private func writeExecutable(_ contents: String, at url: URL) throws {
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
