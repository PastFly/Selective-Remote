import Foundation

/// A session owns its own OpenSSH socket. A terminal or a replacement pane
/// must never inherit an old pane's socket, even for the same host and port.
final class SFTPProcessOwner: @unchecked Sendable {
    final class Session: @unchecked Sendable {
        let settings: SSHConnectionSettings
        let controlPath: String
        let bootstrap = SFTPControlPathGate()
        fileprivate var panes = 1
        fileprivate var publications = 0
        // Only the bootstrap gate accesses this property.
        var master: Process?

        fileprivate init(_ settings: SSHConnectionSettings) {
            self.settings = settings
            self.controlPath = SSHService.newSFTPControlPath()
        }
    }

    private let lock = NSLock()
    private var sessions: [Session] = []
    private var children: [ObjectIdentifier: (Session, Process)] = [:]
    private var stopping = false
    private let publications = DispatchGroup()
    private let exits = DispatchGroup()

    @TaskLocal private static var bound: Session?
    @TaskLocal private static var publishing = false

    func retain(_ settings: SSHConnectionSettings) throws {
        try lock.withLock {
            guard !stopping else { throw CancellationError() }
            if let live = active(settings) {
                live.panes += 1
            } else {
                sessions.append(Session(settings))
            }
        }
    }

    // Called under lock. A session kept alive just to clean up a staged
    // upload cannot be handed to a new pane, even with identical settings.
    private func active(_ settings: SSHConnectionSettings) -> Session? {
        sessions.first { $0.panes > 0 && $0.settings == settings }
    }

    func session(for settings: SSHConnectionSettings) throws -> Session {
        try lock.withLock {
            if let bound = Self.bound {
                guard bound.settings == settings, sessions.contains(where: { $0 === bound }),
                      Self.publishing || (!stopping && bound.panes > 0) else { throw CancellationError() }
                return bound
            }
            guard !stopping, let live = active(settings) else { throw CancellationError() }
            return live
        }
    }

    // Pin multi-command operations across listing, verification and mutation.
    func withSession<T>(for settings: SSHConnectionSettings, _ body: () throws -> T) throws -> T {
        try Self.$bound.withValue(session(for: settings), operation: body)
    }

    func withPublication<T>(for settings: SSHConnectionSettings, _ body: () throws -> T) throws -> T {
        let session = try self.session(for: settings)
        try lock.withLock {
            guard !stopping, active(settings) === session else { throw CancellationError() }
            session.publications += 1
            publications.enter()
        }
        defer {
            retire(settings, publication: session)
            publications.leave()
        }
        return try Self.$bound.withValue(session) {
            try Self.$publishing.withValue(true, operation: body)
        }
    }

    func release(_ settings: SSHConnectionSettings) {
        retire(settings, publication: nil)
    }

    private func retire(_ settings: SSHConnectionSettings, publication: Session?) {
        let closing: [Process] = lock.withLock {
            guard let session = publication ?? active(settings) else { return [] }
            if publication != nil { session.publications -= 1 } else { session.panes -= 1 }
            guard session.panes == 0, session.publications == 0 else { return [] }
            sessions.removeAll { $0 === session }
            return children.values.compactMap { $0.0 === session ? $0.1 : nil }
        }
        for process in closing where process.isRunning { process.terminate() }
    }

    // Serialize admission and registration with retirement. No network or
    // authentication wait is performed while the registry lock is held.
    func launch(_ process: Process, for session: Session, bootstrap: Bool = false) throws {
        try lock.withLock {
            guard sessions.contains(where: { $0 === session }),
                  (!stopping && session.panes > 0) || (!bootstrap && Self.publishing && Self.bound === session) else { throw CancellationError() }
            process.terminationHandler = { [weak self] child in self?.finished(child) }
            try process.run()
            exits.enter()
            children[ObjectIdentifier(process)] = (session, process)
        }
    }

    static func checkResult(_ process: Process, timeout: Duration) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while process.isRunning && ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            process.terminate()
            return false
        }
        return process.terminationReason == .exit && process.terminationStatus == 0
    }

    private func finished(_ process: Process) {
        lock.withLock {
            if children.removeValue(forKey: ObjectIdentifier(process)) != nil { exits.leave() }
        }
    }

    /// Give already staged uploads a short interval to finish or remove their
    /// temporary names. All children share one deadline, even across many tabs.
    func shutdown() -> Bool {
        lock.withLock { stopping = true }
        let cleaned = publications.wait(timeout: .now() + .milliseconds(650)) == .success
        let closing: [Process] = lock.withLock {
            sessions.removeAll()
            return children.values.map { $0.1 }
        }
        for child in closing where child.isRunning { child.terminate() }
        return exits.wait(timeout: .now() + .milliseconds(1200)) == .success && cleaned
    }
}
