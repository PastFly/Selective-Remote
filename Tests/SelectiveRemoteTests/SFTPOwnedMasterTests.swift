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
