import Darwin
import Combine
import Foundation

enum SFTPTransferDirection: String, Sendable {
    case upload
    case download
    case serverToServer

    var title: String {
        switch self {
        case .upload: UpdateLocalization.text(ru: "На сервер", en: "To server")
        case .download: UpdateLocalization.text(ru: "На этот Mac", en: "To this Mac")
        case .serverToServer: UpdateLocalization.text(ru: "Между серверами", en: "Server to server")
        }
    }

    var systemImage: String {
        switch self {
        case .upload: "arrow.up.circle"
        case .download: "arrow.down.circle"
        case .serverToServer: "arrow.left.arrow.right.circle"
        }
    }
}

enum SFTPTransferPhase: String, Sendable {
    case queued
    case running
    case paused
    case completed
    case failed
    case cancelled

    var title: String {
        switch self {
        case .queued: UpdateLocalization.text(ru: "В очереди", en: "Queued")
        case .running: UpdateLocalization.text(ru: "Передаётся", en: "Transferring")
        case .paused: UpdateLocalization.text(ru: "Приостановлено", en: "Paused")
        case .completed: UpdateLocalization.text(ru: "Готово", en: "Completed")
        case .failed: UpdateLocalization.text(ru: "Ошибка", en: "Failed")
        case .cancelled: UpdateLocalization.text(ru: "Отменено", en: "Cancelled")
        }
    }

    var isTerminal: Bool {
        self == .completed || self == .failed || self == .cancelled
    }

    var isInFlight: Bool {
        self == .running || self == .paused
    }
}

enum SFTPTransferPollPolicy {
    static func shouldProbe(phase: SFTPTransferPhase) -> Bool {
        phase == .running
    }

    static func delayMilliseconds(
        elapsed: TimeInterval,
        phase: SFTPTransferPhase
    ) -> Int {
        switch phase {
        case .paused:
            return 500
        case .cancelled, .completed, .failed:
            return 200
        case .queued, .running:
            if elapsed < 8 { return 800 }
            if elapsed < 30 { return 1_500 }
            return 2_000
        }
    }
}

extension AppLanguage {
    func sftpByteCount(_ count: Int64) -> String {
        count.formatted(
            .byteCount(style: .file, allowedUnits: count < 1_000 ? .bytes : .all, spellsOutZero: false)
                .locale(locale)
        )
    }
}

enum SFTPConflictPolicy: String, CaseIterable, Identifiable, Sendable {
    case rename
    case replace
    case skip

    var id: String { rawValue }

    func title(language: AppLanguage) -> String {
        switch self {
        case .rename: language.usesEnglish ? "Keep both" : "Сохранить оба"
        case .replace: language.usesEnglish ? "Replace" : "Заменять"
        case .skip: language.usesEnglish ? "Skip" : "Пропускать"
        }
    }
}

struct SFTPTransferItem: Identifiable, Sendable {
    let id: UUID
    let direction: SFTPTransferDirection
    let name: String
    let source: String
    let destination: String
    let totalBytes: Int64?
    let createdAt: Date
    var phase: SFTPTransferPhase
    var transferredBytes: Int64
    var bytesPerSecond: Double
    var errorMessage: String?
    var isEditorSave = false
    var isFolderUpload = false

    var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(transferredBytes) / Double(totalBytes)))
    }

    func progressText(language: AppLanguage) -> String {
        if let totalBytes {
            let done = language.sftpByteCount(transferredBytes)
            let total = language.sftpByteCount(totalBytes)
            return language.usesEnglish ? "\(done) of \(total)" : "\(done) из \(total)"
        }
        if transferredBytes > 0 {
            let done = language.sftpByteCount(transferredBytes)
            return language.usesEnglish ? "\(done) transferred" : "\(done) передано"
        }
        return phase.title
    }

    static func combinedBytes(_ first: Int64, _ second: Int64) -> Int64? {
        guard first >= 0, second >= 0, first <= Int64.max - second else { return nil }
        return first + second
    }

    func speedText(language: AppLanguage) -> String? {
        guard bytesPerSecond > 0, let rounded = Int64(exactly: bytesPerSecond.rounded()) else { return nil }
        return language.sftpByteCount(rounded) + (language.usesEnglish ? "/s" : "/с")
    }

    var etaText: String? {
        guard let totalBytes, transferredBytes >= 0,
              totalBytes > transferredBytes,
              bytesPerSecond > 0
        else { return nil }
        let remaining = Double(totalBytes - transferredBytes) / bytesPerSecond
        guard remaining > 0, let seconds = Int(exactly: remaining.rounded(.up)) else { return nil }
        if seconds < 60 { return UpdateLocalization.text(ru: "\(seconds) с", en: "\(seconds) sec") }
        if seconds < 3_600 {
            return UpdateLocalization.text(ru: "\(seconds / 60) мин \(seconds % 60) с", en: "\(seconds / 60) min \(seconds % 60) sec")
        }
        return UpdateLocalization.text(ru: "\(seconds / 3_600) ч \((seconds % 3_600) / 60) мин", en: "\(seconds / 3_600) hr \((seconds % 3_600) / 60) min")
    }
}

final class SFTPProcessControl: @unchecked Sendable {
    private let lock = NSCondition()
    private var committing = false
    private weak var process: Process?
    private var wantsPause = false
    private var pauseCount: UInt64 = 0
    private var wantsCancel = false
    private let forceKillDelay: TimeInterval

    init(forceKillDelay: TimeInterval = 2.0) {
        self.forceKillDelay = forceKillDelay
    }

    func attach(_ process: Process) {
        lock.lock()
        self.process = process
        let cancel = wantsCancel
        if wantsPause && !cancel && process.isRunning { Darwin.kill(process.processIdentifier, SIGSTOP) }
        lock.unlock()
        if cancel {
            terminate(process)
        }
    }

    func detach(_ process: Process) {
        lock.lock()
        if self.process === process { self.process = nil }
        lock.unlock()
    }

    func checkCancellation() throws {
        lock.lock()
        defer { lock.unlock() }
        if wantsCancel { throw CancellationError() }
    }

    func waitUntilRunning() throws {
        try lock.withLock {
            while wantsPause && !wantsCancel { lock.wait() }
            if wantsCancel { throw CancellationError() }
        }
    }

    // One boundary for Cancel vs publication. Never hold the lock during file or network I/O.
    func beginCommit(validating validate: () throws -> Void = {}) throws {
        while true {
            let generation = try lock.withLock {
                while wantsPause && !wantsCancel { lock.wait() }
                guard !wantsCancel, !committing else { throw CancellationError() }
                return pauseCount
            }
            try validate()
            // Even a full Pause → Resume during a listing makes its result stale.
            let accepted = try lock.withLock {
                guard !wantsCancel, !committing else { throw CancellationError() }
                guard pauseCount == generation else { return false }
                committing = true
                return true
            }
            if accepted { return }
        }
    }

    @discardableResult
    func pause() -> Bool {
        lock.lock()
        guard !committing, !wantsCancel else { lock.unlock(); return false }
        wantsPause = true
        pauseCount &+= 1
        if let process, process.isRunning { Darwin.kill(process.processIdentifier, SIGSTOP) }
        lock.unlock()
        return true
    }

    func resume() {
        lock.lock()
        wantsPause = false
        lock.broadcast()
        if let process, process.isRunning { Darwin.kill(process.processIdentifier, SIGCONT) }
        lock.unlock()
    }

    @discardableResult
    func cancel() -> Bool {
        lock.lock()
        guard !committing else { lock.unlock(); return false }
        wantsCancel = true
        let running = process
        let wasPaused = wantsPause
        wantsPause = false
        lock.broadcast()
        lock.unlock()
        if wasPaused, let running, running.isRunning {
            Darwin.kill(running.processIdentifier, SIGCONT)
        }
        if let running {
            terminate(running)
        }
        return true
    }

    private func terminate(_ running: Process) {
        guard running.isRunning else { return }
        running.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + forceKillDelay
        ) { [weak self, weak running] in
            if let running { self?.forceKillIfNeeded(running) }
        }
    }

    private func forceKillIfNeeded(_ running: Process) {
        lock.lock()
        defer { lock.unlock() }
        if wantsCancel, process === running, running.isRunning {
            let pid = running.processIdentifier
            Darwin.kill(pid, SIGKILL)
        }
    }
}

// Use the destination volume's rules, even when a queued file does not exist yet.
struct SFTPLocalReservations {
    private let caseSensitive: Bool
    private let paths: Set<String>

    init(directory: URL, paths: [String]) {
        let volume = try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let sensitive = volume?.volumeSupportsCaseSensitiveNames == true
        caseSensitive = sensitive
        self.paths = Set(paths.map {
            Self.key(URL(fileURLWithPath: $0, isDirectory: false), caseSensitive: sensitive)
        })
    }

    func contains(_ url: URL) -> Bool {
        paths.contains(Self.key(url, caseSensitive: caseSensitive))
    }

    private static func key(_ url: URL, caseSensitive: Bool) -> String {
        let path = url.standardizedFileURL.path
        return caseSensitive ? path : path.folding(options: .caseInsensitive, locale: nil)
    }
}

struct SFTPTransferRequest: @unchecked Sendable {
    typealias RemoteTarget = (profileID: UUID, directory: String, name: String)

    let item: SFTPTransferItem
    var remoteTarget: RemoteTarget? = nil
    var sourceSessionID: UUID? = nil
    var editorFailure: (@MainActor @Sendable (String) -> Void)? = nil
    // A retry identifies an attempt. It never authorizes appending to a partial file.
    let operation: @Sendable (_ retry: Bool, _ control: SFTPProcessControl) throws -> Void
    let progressProbe: @Sendable () -> Int64?
    let completion: @MainActor @Sendable () -> Void
}

@MainActor
final class SFTPTransferQueue: ObservableObject {
    @Published private(set) var items: [SFTPTransferItem] = []
    @Published var conflictPolicy: SFTPConflictPolicy = .rename
    let completedDownloads = PassthroughSubject<URL, Never>()
    let completedRemoteWrites = PassthroughSubject<(id: UUID, target: SFTPTransferRequest.RemoteTarget), Never>()

    private var requests: [UUID: SFTPTransferRequest] = [:]
    private var controls: [UUID: SFTPProcessControl] = [:]
    private var worker: Task<Void, Never>?
    // Only one read-only size lookup per queue, even if the previous one is slow.
    private var probeInFlight = false
    private var retries: Set<UUID> = []
    // A panel owns a queue, but the same destination can be visible in another tab.
    private static let queues = NSHashTable<SFTPTransferQueue>.weakObjects()
    private var superseded: Set<UUID> = []
    private var executing: SFTPTransferRequest?
    private var activeRename: (control: SFTPProcessControl, paths: [SFTPTransferRequest.RemoteTarget])?
    var remoteProfileID: UUID?
    private(set) var sessionID = UUID()

    init() {
        Self.queues.add(self)
    }

    var activeCount: Int {
        items.filter { !$0.phase.isTerminal }.count
    }

    var completedCount: Int {
        items.filter { $0.phase == .completed }.count
    }

    private var pendingRequests: [SFTPTransferRequest] {
        Self.queues.allObjects.flatMap { queue in
            var pending = queue.items.compactMap { $0.phase.isTerminal ? nil : queue.requests[$0.id] }
            // Even our own worker can still be stopping after Cancel or Clear finished.
            if let executing = queue.executing,
               !pending.contains(where: { $0.item.id == executing.item.id }) {
                pending.append(executing)
            }
            return pending
        }
    }

    func pendingDownloads(in directory: URL) -> SFTPLocalReservations {
        SFTPLocalReservations(directory: directory, paths: pendingRequests.compactMap {
            $0.item.direction == .download ? $0.item.destination : nil
        })
    }

    func pendingRemoteNames(for profileID: UUID, in directory: String) -> Set<String> {
        let key = SFTPService.remoteDirectoryKey(directory)
        let paths = pendingRequests.compactMap(\.remoteTarget) + Self.queues.allObjects.flatMap { $0.activeRename?.paths ?? [] }
        return Set(paths.compactMap { target in
            guard target.profileID == profileID, target.directory == key else { return nil }
            return target.name
        })
    }

    // A rename owns both names until its subprocess exits, even on disconnect.
    func reserveRename(for profileID: UUID, in directory: String, from name: String, to newName: String) -> SFTPProcessControl? {
        guard profileID == remoteProfileID, activeRename == nil,
              pendingRemoteNames(for: profileID, in: directory).isDisjoint(with: [name, newName])
        else { return nil }
        let key = SFTPService.remoteDirectoryKey(directory)
        let paths: [SFTPTransferRequest.RemoteTarget] = [(profileID, key, name), (profileID, key, newName)]
        let control = SFTPProcessControl()
        activeRename = (control, paths)
        for queue in Self.queues.allObjects {
            for (id, older) in queue.requests {
                if let target = older.remoteTarget, paths.contains(where: { $0 == target }) {
                    queue.superseded.insert(id)
                }
            }
        }
        return control
    }

    func finishRename(_ control: SFTPProcessControl, succeeded: Bool) {
        guard let activeRename, activeRename.control === control else { return }
        self.activeRename = nil
        if succeeded {
            for target in activeRename.paths { publishWrite(UUID(), target: target) }
        }
    }

    private func publishWrite(_ id: UUID, target: SFTPTransferRequest.RemoteTarget) {
        for queue in Self.queues.allObjects where queue === self || queue.remoteProfileID == target.profileID {
            queue.completedRemoteWrites.send((id, target))
        }
    }

    // Remember reuse on the old request. The newer queue can be cleared or closed
    // before the user retries, even after it has written a different partial file.
    private func claimDestination(for request: SFTPTransferRequest) -> Bool {
        let matches: (SFTPTransferRequest) -> Bool
        if request.item.direction == .download {
            let url = URL(fileURLWithPath: request.item.destination, isDirectory: false)
            let target = SFTPLocalReservations(directory: url.deletingLastPathComponent(), paths: [url.path])
            matches = { other in
                other.item.direction == .download &&
                    target.contains(URL(fileURLWithPath: other.item.destination, isDirectory: false))
            }
        } else if let target = request.remoteTarget {
            matches = { other in other.remoteTarget.map { $0 == target } ?? false }
        } else {
            return true
        }
        // Replace can overwrite an existing file, but cannot preempt another
        // worker. Check before invalidating any earlier retry, even after Clear.
        let queues = Self.queues.allObjects
        for queue in queues {
            if let target = request.remoteTarget,
               queue.activeRename?.paths.contains(where: { $0 == target }) == true { return false }
            if let executing = queue.executing, matches(executing) { return false }
            for item in queue.items where !item.phase.isTerminal {
                if let pending = queue.requests[item.id], matches(pending) { return false }
            }
        }
        for queue in queues {
            for (id, older) in queue.requests where matches(older) {
                queue.superseded.insert(id)
            }
        }
        return true
    }

    func enqueue(_ request: SFTPTransferRequest) {
        // Only the reservation travels under a shared key. The worker and UI retain the original path.
        var request = request
        if let directory = request.remoteTarget?.directory {
            request.remoteTarget?.directory = SFTPService.remoteDirectoryKey(directory)
        }
        guard claimDestination(for: request) else {
            var blocked = request.item
            blocked.phase = .failed
            blocked.errorMessage = UpdateLocalization.text(
                ru: "По этому пути уже идёт передача. Дождитесь её завершения и выберите файл заново.",
                en: "A transfer already uses this path. Wait for it to finish, then select the file again."
            )
            superseded.insert(blocked.id)
            items.append(blocked)
            if let message = blocked.errorMessage { request.editorFailure?(message) }
            return
        }
        requests[request.item.id] = request
        items.append(request.item)
        startWorkerIfNeeded()
    }

    func pause(_ id: UUID) {
        guard let index = index(of: id), items[index].phase == .running else { return }
        guard controls[id]?.pause() != false else { return }
        items[index].phase = .paused
    }

    func resume(_ id: UUID) {
        guard let index = index(of: id), items[index].phase == .paused else { return }
        controls[id]?.resume()
        items[index].phase = .running
    }

    func cancel(_ id: UUID) {
        guard let index = index(of: id), !items[index].phase.isTerminal else { return }
        guard controls[id]?.cancel() != false else { return }
        let partial = items[index].isFolderUpload && items[index].phase.isInFlight
        items[index].phase = .cancelled
        items[index].errorMessage = partial ? UpdateLocalization.text(
            ru: "Часть файлов могла сохраниться. Проверьте папку на сервере перед повтором.",
            en: "Some files may have been saved. Check the remote folder before retrying."
        ) : nil
        if let failed = requests[id]?.editorFailure {
            requests.removeValue(forKey: id)
            failed(UpdateLocalization.text(
                ru: "Сохранение отменено. Черновик остался в редакторе.",
                en: "Save cancelled. Your draft is still in the editor."
            ))
        }
    }

    private func destinationReused(at index: Int) -> Bool {
        let item = items[index]
        if superseded.contains(item.id) { return true }
        // Retrying our own still-stopping operation is serialized by runNext.
        // A different claim would already have superseded it.
        if executing?.item.id == item.id { return false }
        if item.direction == .download {
            let target = URL(fileURLWithPath: item.destination, isDirectory: false)
            return pendingDownloads(in: target.deletingLastPathComponent()).contains(target)
        }
        guard let target = requests[item.id]?.remoteTarget else { return false }
        return pendingRemoteNames(for: target.profileID, in: target.directory).contains(target.name)
    }

    func retry(_ id: UUID) {
        guard let index = index(of: id),
              !items[index].isEditorSave,
              items[index].phase == .failed || items[index].phase == .cancelled
        else { return }
        guard !destinationReused(at: index) else {
            items[index].errorMessage = UpdateLocalization.text(
                ru: "Путь занят другой передачей. Выберите новое имя.",
                en: "Another transfer used this path. Choose a new name."
            )
            return
        }
        guard requests[id] != nil else {
            items[index].errorMessage = UpdateLocalization.text(
                ru: "Подключение изменилось. Выберите файл заново.",
                en: "The connection changed. Select the file again."
            )
            return
        }
        retries.insert(id)
        items[index].phase = .queued
        items[index].errorMessage = nil
        items[index].transferredBytes = 0
        items[index].bytesPerSecond = 0
        startWorkerIfNeeded()
    }

    func pauseAll() {
        for item in items where item.phase == .running { pause(item.id) }
    }

    func resumeAll() {
        for item in items where item.phase == .paused { resume(item.id) }
        startWorkerIfNeeded()
    }

    func cancelAll() {
        activeRename?.control.cancel()
        for item in items where !item.phase.isTerminal { cancel(item.id) }
    }

    // Drop closures capturing old connection settings, including bridges queued in another pane.
    // An executing operation retains its path reservation through commit or cancellation.
    func endSession() {
        activeRename?.control.cancel()
        let retired = sessionID
        sessionID = UUID()
        for queue in Self.queues.allObjects {
            let ids = queue.requests.values.compactMap { request in
                queue === self || request.sourceSessionID == retired ? request.item.id : nil
            }
            for id in ids {
                queue.cancel(id)
                queue.requests.removeValue(forKey: id)
            }
        }
    }

    func clearFinished() {
        let finished = Set(items.filter { $0.phase.isTerminal }.map(\.id))
        items.removeAll { finished.contains($0.id) }
        for id in finished {
            retries.remove(id)
            superseded.remove(id)
            requests.removeValue(forKey: id)
            controls.removeValue(forKey: id)
        }
    }

    private func startWorkerIfNeeded() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            await self.runNext()
        }
    }

    private func runNext() async {
        defer { worker = nil }
        while let next = items.first(where: { $0.phase == .queued })?.id {
            guard let request = requests[next], let itemIndex = index(of: next) else { continue }
            let isRetry = retries.contains(next)
            let control = SFTPProcessControl()
            controls[next] = control
            executing = request
            items[itemIndex].phase = .running
            items[itemIndex].errorMessage = nil
            let started = Date()

            let polling = pollProgress(for: next, control: control, started: started, probe: request.progressProbe)
            let result = await Task.detached(priority: .userInitiated) {
                try control.checkCancellation()
                try request.operation(isRetry, control)
            }.result
            polling.cancel()
            executing = nil
            controls.removeValue(forKey: next)
            // Cancel → Retry can requeue the same ID while the old process is exiting.
            // Only the serial worker can move that retry from queued to running.
            guard let current = index(of: next), items[current].phase.isInFlight else { continue }
            switch result {
            case .success:
                updateProgress(next, started: started, measured: nil, completed: true)
                items[current].phase = .completed
                items[current].errorMessage = nil
                // A commit can finish after its originating pane has closed.
                // Peers still need to invalidate their old directory listings.
                if let target = request.remoteTarget {
                    publishWrite(next, target: target)
                }
                guard requests[next] != nil else { continue }
                if request.item.isEditorSave { requests.removeValue(forKey: next) }
                request.completion()
                if request.item.direction == .download {
                    completedDownloads.send(URL(fileURLWithPath: request.item.destination, isDirectory: false))
                }
            case .failure(let error):
                items[current].phase = .failed
                let message = SFTPFolderFailure.visible(error.localizedDescription)
                items[current].errorMessage = message
                if let failed = requests[next]?.editorFailure {
                    requests.removeValue(forKey: next)
                    failed(message)
                }
            }
        }
    }

    private func pollProgress(
        for id: UUID,
        control: SFTPProcessControl,
        started: Date,
        probe: @escaping @Sendable () -> Int64?
    ) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled, let index = self?.index(of: id) {
                guard let phase = self?.items[index].phase, phase.isInFlight else { return }
                // A short transfer needs no extra SSH request.
                let delay = SFTPTransferPollPolicy.delayMilliseconds(
                    elapsed: Date().timeIntervalSince(started), phase: phase
                )
                do { try await Task.sleep(for: .milliseconds(delay)) }
                catch { return }

                guard !Task.isCancelled, self?.controls[id] === control else { return }
                guard let current = self?.index(of: id),
                      let phase = self?.items[current].phase,
                      SFTPTransferPollPolicy.shouldProbe(phase: phase),
                      self?.probeInFlight == false else { continue }

                self?.probeInFlight = true
                let measured = await Task.detached(priority: .utility, operation: probe).value
                self?.probeInFlight = false
                // An immediate retry reuses the row's UUID, but never the process control.
                guard !Task.isCancelled, self?.controls[id] === control else { return }
                self?.updateProgress(id, started: started, measured: measured)
            }
        }
    }

    private func updateProgress(
        _ id: UUID,
        started: Date,
        measured: Int64?,
        completed: Bool = false
    ) {
        guard let index = index(of: id), items[index].phase.isInFlight else { return }
        let measured = measured ?? items[index].transferredBytes
        if completed, let total = items[index].totalBytes {
            items[index].transferredBytes = total
        } else {
            items[index].transferredBytes = max(items[index].transferredBytes, measured)
        }
        let elapsed = Date().timeIntervalSince(started)
        if elapsed > 0.2 {
            items[index].bytesPerSecond = Double(items[index].transferredBytes) / elapsed
        }
    }

    private func index(of id: UUID) -> Int? {
        items.firstIndex(where: { $0.id == id })
    }
}
