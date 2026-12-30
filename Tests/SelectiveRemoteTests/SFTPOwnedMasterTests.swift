import Foundation
import Testing
@testable import SelectiveRemote

private func syntheticSettings() throws -> SSHConnectionSettings {
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "test.invalid"
    profile.username = "test"
    return try SSHConnectionSettings(profile: profile, identity: nil)
}

@Test("SFTP owns a foreground master even when SSH config requests backgrounding")
func sftpOwnedMasterCannotDetach() throws {
    let arguments = SFTPService.persistentMasterArguments(settings: try syntheticSettings(), controlPath: SSHService.newSFTPControlPath())
    #expect(arguments.contains("ControlMaster=yes"))
    #expect(arguments.contains("ClearAllForwardings=yes"))
    #expect(arguments.contains("ControlPersist=no"))
    #expect(arguments.contains("ForkAfterAuthentication=no"))
    #expect(arguments.contains("-N"))
    #expect(!arguments.contains("-f"))
}

@Test("Quit closes SFTP before the rest of the app shuts down")
func sftpOwnedMasterQuitHook() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent(
        "Sources/SelectiveRemote/AppModel.swift"), encoding: .utf8)
    let start = try #require(source.range(of: "@objc private func applicationWillTerminate() {"))
    let hook = source[start.upperBound...].components(separatedBy: "\n    }")[0]
    #expect(hook.contains("sftpWorkspace.cancelAllTransfers()"))
    #expect(hook.contains("SFTPService.shutdown"))
}

private func sleeper() -> Process {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sleep")
    task.arguments = ["20"]
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    return task
}

@Test("A stuck control probe is bounded and fails without stopping its master")
func sftpOwnedMasterProbeDeadline() throws {
    let owner = SFTPProcessOwner()
    let a = try syntheticSettings()
    try owner.retain(a)
    defer { _ = owner.shutdown() }
    let session = try owner.session(for: a)
    let master = sleeper()
    let probe = sleeper()
    try owner.launch(master, for: session)
    try owner.launch(probe, for: session)
    let start = ContinuousClock.now
    #expect(!SFTPProcessOwner.checkResult(probe, timeout: .milliseconds(40)))
    #expect(start.duration(to: .now) < .seconds(2))
    #expect(master.isRunning)
    #expect(owner.shutdown())
    #expect(!probe.isRunning)
}

@Test("Only the last pane closes a shared connection and a retired session cannot restart it")
func sftpOwnedMasterLastReference() throws {
    let owner = SFTPProcessOwner()
    let a = try syntheticSettings()
    let b = try syntheticSettings()
    try owner.retain(a)
    try owner.retain(a)
    try owner.retain(b)
    defer { _ = owner.shutdown() }
    let first = try owner.session(for: a)
    let second = try owner.session(for: b)
    #expect(first.controlPath != second.controlPath)
    #expect(first.controlPath.utf8.count < 90)
    let other = sleeper()
    let child = sleeper()
    try owner.launch(child, for: first)
    try owner.launch(other, for: second)
    owner.release(a)
    #expect(child.isRunning)
    #expect(try owner.session(for: a) === first)
    owner.release(a)
    for _ in 0..<150 where child.isRunning { Thread.sleep(forTimeInterval: 0.01) }
    #expect(!child.isRunning)
    #expect(other.isRunning)
    #expect(throws: CancellationError.self) { try owner.session(for: a) }
    try owner.retain(a)
    let reopened = try owner.session(for: a)
    #expect(first.controlPath != reopened.controlPath)
    #expect(throws: CancellationError.self) { try owner.launch(sleeper(), for: first) }
    let new = sleeper()
    try owner.launch(new, for: reopened)
    #expect(new.isRunning && other.isRunning)
    #expect(owner.shutdown())
    #expect(!new.isRunning && !other.isRunning)
}

@Test("Quit stops owned masters, workers and suspended transfers without touching an unrelated process")
func sftpOwnedMasterBoundedQuit() throws {
    let owner = SFTPProcessOwner()
    let foreign = sleeper()
    try foreign.run()
    defer {
        _ = owner.shutdown()
        if foreign.isRunning { foreign.terminate() }
    }
    let a = try syntheticSettings()
    try owner.retain(a)
    let session = try owner.session(for: a)
    let master = sleeper()
    let batch = sleeper()
    try owner.launch(master, for: session)
    try owner.launch(batch, for: session)
    let control = SFTPProcessControl()
    control.attach(batch)
    #expect(control.pause())
    #expect(control.cancel())
    let start = ContinuousClock.now
    #expect(owner.shutdown())
    #expect(start.duration(to: .now) < .seconds(3))
    #expect(!batch.isRunning && !master.isRunning)
    #expect(foreign.isRunning)
    #expect(throws: CancellationError.self) { try owner.retain(a) }
    #expect(throws: CancellationError.self) { try owner.launch(sleeper(), for: session) }
    #expect(owner.shutdown())
    control.detach(batch)
}

@Test("A transfer finishing publication can retain its connection until cleanup")
func sftpOwnedMasterPublicationLease() throws {
    let owner = SFTPProcessOwner()
    let a = try syntheticSettings()
    try owner.retain(a)
    defer { _ = owner.shutdown() }
    let session = try owner.session(for: a)
    let process = sleeper()
    try owner.launch(process, for: session)
    try owner.withPublication(for: a) {
        owner.release(a)
        #expect(process.isRunning)
        let current = try owner.session(for: a)
        #expect(current === session)
    }
    #expect(throws: CancellationError.self) { try owner.withPublication(for: a) {} }
    #expect(owner.shutdown())
    #expect(!process.isRunning)
}

@Test("Reopening a pane during publication cannot reuse its retiring socket")
func sftpOwnedMasterReopenDuringPublication() throws {
    let owner = SFTPProcessOwner()
    let a = try syntheticSettings()
    try owner.retain(a)
    defer { _ = owner.shutdown() }
    let old = try owner.session(for: a)
    try owner.withPublication(for: a) {
        owner.release(a)
        try owner.retain(a)
        #expect(try owner.session(for: a) === old)
        // Outside the binding, a new pane must already have a distinct socket.
        let result = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { result.signal() }
            let opened = try? owner.session(for: a)
            #expect(opened != nil && opened !== old)
        }
        #expect(result.wait(timeout: .now() + 2) == .success)
    }
    #expect(try owner.session(for: a) !== old)
}

@Test("A publication timeout must not be reported as clean shutdown")
func sftpOwnedMasterIncompletePublication() throws {
    let owner = SFTPProcessOwner()
    let a = try syntheticSettings()
    try owner.retain(a)
    try owner.withPublication(for: a) {
        #expect(!owner.shutdown())
    }
    #expect(owner.shutdown())
}

@Test("Optional directory sizing times out without stopping the master or a sibling")
func sftpOwnedDirectorySizeDeadline() throws {
    let owner = SFTPProcessOwner()
    let settings = try syntheticSettings()
    try owner.retain(settings)
    defer { _ = owner.shutdown() }
    let session = try owner.session(for: settings)
    let master = sleeper(), sibling = sleeper(), child = sleeper()
    session.master = master
    try owner.launch(master, for: session)
    try owner.launch(sibling, for: session)
    let output = Pipe()
    child.arguments = ["1.5"]
    child.standardOutput = output
    child.standardError = output
    try owner.launch(child, for: session)
    let start = ContinuousClock.now
    do {
        _ = try SFTPService.shellResult(child, output: output, directorySizeTimeout: .milliseconds(75))
        Issue.record("A stalled directory probe must not return a result")
    } catch let error as POSIXError {
        #expect(error.code == .ETIMEDOUT)
    }
    for _ in 0..<50 where child.isRunning { Thread.sleep(forTimeInterval: 0.01) }
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(!child.isRunning)
    #expect(master.isRunning && sibling.isRunning)
    #expect(owner.shutdown())
}

@Test("An inherited pipe cannot turn partial zero into a size after the child exits")
func sftpOwnedDirectorySizeHeldWriter() throws {
    let owner = SFTPProcessOwner()
    let settings = try syntheticSettings()
    try owner.retain(settings)
    defer { _ = owner.shutdown() }
    let child = sleeper()
    let output = Pipe()
    child.arguments = ["0"]
    child.standardOutput = output
    child.standardError = output
    // An unrelated writer keeps the pipe open even after the probe has exited.
    let holder = sleeper()
    holder.arguments = ["1.5"]
    holder.standardOutput = output.fileHandleForWriting
    try output.fileHandleForWriting.write(contentsOf: Data("0\n".utf8))
    let session = try owner.session(for: settings)
    try owner.launch(holder, for: session)
    try owner.launch(child, for: session)
    let start = ContinuousClock.now
    do {
        _ = try SFTPService.shellResult(child, output: output, directorySizeTimeout: .milliseconds(75))
        Issue.record("An incomplete stream must not be parsed")
    } catch let error as POSIXError {
        #expect(error.code == .ETIMEDOUT)
    }
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(holder.isRunning)
    #expect(owner.shutdown())
}

@Test("An ordinary failed directory probe keeps its command diagnostic")
func sftpOwnedDirectorySizeFailure() throws {
    let owner = SFTPProcessOwner()
    let settings = try syntheticSettings()
    try owner.retain(settings)
    defer { _ = owner.shutdown() }
    let child = sleeper()
    let output = Pipe()
    child.arguments = ["invalid-duration"]
    child.standardOutput = output
    child.standardError = output
    try owner.launch(child, for: owner.session(for: settings))
    do {
        _ = try SFTPService.shellResult(child, output: output, directorySizeTimeout: .seconds(2))
        Issue.record("A command failure is not an empty directory")
    } catch SFTPServiceError.commandFailed(let text) {
        #expect(text.contains("sleep"))
    }
}

@Test("Directory progress and listing preserve du status, path identity and the two-second deadline")
func sftpDirectorySizeStatus() throws {
    let settings = try syntheticSettings()
    let owner = SFTPProcessOwner()
    try owner.retain(settings)
    defer { _ = owner.shutdown() }
    let session = try owner.session(for: settings)
    let probe: SFTPService.DirectorySizeProbe = { _, command, timeout in
        #expect(timeout == .seconds(2))
        let child = Process()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.environment = ["HOME": "/synthetic-home", "PATH": "/no-tools", "LC_ALL": "C"]
        // Fixed synthetic arguments only. No system du, SSH, credentials or real paths.
        child.arguments = ["-c", """
            du() {
                case "$3" in
                    partial) printf '37 partial\\n'; return 1 ;;
                    denied) printf '0 denied\\n'; return 2 ;;
                    empty) printf '0 empty\\n' ;;
                    ok) echo 17 ;;
                    /absolute) echo 18 ;;
                    nested/dir) echo 19 ;;
                    /synthetic-home) echo 20 ;;
                    "/synthetic-home/sub dir") echo 21 ;;
                    "a'b") echo 22 ;;
                    *) return 3 ;;
                esac
            }
            awk() { /usr/bin/awk "$@"; }
            """ + "\n" + command]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = output
        child.standardError = output
        try owner.launch(child, for: session)
        return try SFTPService.shellResult(child, output: output, directorySizeTimeout: timeout)
    }
    func progress(_ path: String) -> Int64? {
        SFTPService.transferItemSize(settings: settings, remotePath: path, isDirectory: true, directoryProbe: probe)
    }
    let sizes = SFTPService.directorySizes(
        settings: settings, directory: ".", names: ["empty", "partial", "denied", "ok"], directoryProbe: probe
    )
    let expected: [String: Int64] = ["empty": 0, "ok": 17_408]
    #expect(sizes == expected)
    #expect(progress("partial") == nil)
    #expect(progress("denied") == nil)
    #expect(progress("empty") == 0)
    for (offset, path) in ["ok", "/absolute", "nested/dir", "~", "~/sub dir", "a'b"].enumerated() {
        #expect(progress(path) == Int64(17 + offset) * 1024)
    }
}

@Test("Ambiguous or overflowing KiB rows are not directory sizes")
func sftpDirectorySizeBounds() throws {
    let settings = try syntheticSettings()
    let largest = Int64.max / 1024
    for reply in ["17", "0\n17\n", "-1\n", "\(largest + 1)\n", "\(Int64.max)\n", "\n"] {
        let probe: SFTPService.DirectorySizeProbe = { _, _, _ in reply }
        #expect(SFTPService.directorySizes(
            settings: settings, directory: ".", names: ["a"], directoryProbe: probe
        ).isEmpty)
        #expect(SFTPService.transferItemSize(
            settings: settings, remotePath: "a", isDirectory: true, directoryProbe: probe
        ) == nil)
    }
    #expect(SFTPService.transferItemSize(
        settings: settings, remotePath: "a", isDirectory: true, directoryProbe: { _, _, _ in "\(largest)\n" }
    ) == largest * 1024)
    for invalid in ["a\nb", "a\0b"] {
        #expect(SFTPService.transferItemSize(
            settings: settings, remotePath: invalid, isDirectory: true, directoryProbe: { _, _, _ in
                Issue.record("Invalid path reached the shell")
                return "0\n"
            }
        ) == nil)
    }
}
