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

enum SFTPConflictPolicy: String, CaseIterable, Identifiable, Sendable {
    case rename
    case replace
    case skip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rename: UpdateLocalization.text(ru: "Сохранить оба", en: "Keep both")
        case .replace: UpdateLocalization.text(ru: "Заменять", en: "Replace")
        case .skip: UpdateLocalization.text(ru: "Пропускать", en: "Skip")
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

    var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(transferredBytes) / Double(totalBytes)))
    }

    var progressText: String {
        if let totalBytes {
            let done = ByteCountFormatter.string(fromByteCount: transferredBytes, countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return UpdateLocalization.text(ru: "\(done) из \(total)", en: "\(done) of \(total)")
        }
        if transferredBytes > 0 {
            let done = ByteCountFormatter.string(fromByteCount: transferredBytes, countStyle: .file)
            return UpdateLocalization.text(ru: "\(done) передано", en: "\(done) transferred")
        }
        return phase.title
    }

    var speedText: String? {
        guard bytesPerSecond > 0 else { return nil }
        return ByteCountFormatter.string(
            fromByteCount: Int64(bytesPerSecond.rounded()),
            countStyle: .file
        ) + UpdateLocalization.text(ru: "/с", en: "/s")
    }

    var etaText: String? {
        guard let totalBytes,
              totalBytes > transferredBytes,
              bytesPerSecond > 0
        else { return nil }
        let remaining = Double(totalBytes - transferredBytes) / bytesPerSecond
        guard remaining.isFinite, remaining > 0 else { return nil }
        let seconds = Int(remaining.rounded(.up))
        if seconds < 60 { return UpdateLocalization.text(ru: "\(seconds) с", en: "\(seconds) sec") }
        if seconds < 3_600 {
            return UpdateLocalization.text(ru: "\(seconds / 60) мин \(seconds % 60) с", en: "\(seconds / 60) min \(seconds % 60) sec")
        }
        return UpdateLocalization.text(ru: "\(seconds / 3_600) ч \((seconds % 3_600) / 60) мин", en: "\(seconds / 3_600) hr \((seconds % 3_600) / 60) min")
    }
}

final class SFTPProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private weak var process: Process?
    private var wantsPause = false
    private var wantsCancel = false
    private let forceKillDelay: TimeInterval

    init(forceKillDelay: TimeInterval = 2.0) {
        self.forceKillDelay = forceKillDelay
    }

    func attach(_ process: Process) {
        lock.lock()
        self.process = process
        let pause = wantsPause
        let cancel = wantsCancel
        lock.unlock()
        if cancel {
            terminate(process)
        } else if pause {
            Darwin.kill(process.processIdentifier, SIGSTOP)
        }
    }

    func detach(_ process: Process) {
        lock.lock()
        if self.process === process { self.process = nil }
        lock.unlock()
    }

    func pause() {
        lock.lock()
        wantsPause = true
        let pid = process?.processIdentifier
        lock.unlock()
        if let pid { Darwin.kill(pid, SIGSTOP) }
    }

    func resume() {
        lock.lock()
        wantsPause = false
        let pid = process?.processIdentifier
        lock.unlock()
        if let pid { Darwin.kill(pid, SIGCONT) }
    }

    func cancel() {
        lock.lock()
        wantsCancel = true
        let running = process
        let wasPaused = wantsPause
        wantsPause = false
        lock.unlock()
        if wasPaused, let running {
            Darwin.kill(running.processIdentifier, SIGCONT)
        }
        if let running {
            terminate(running)
        }
    }

    private func terminate(_ running: Process) {
        let pid = running.processIdentifier
        running.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + forceKillDelay
        ) { [weak self] in
            self?.forceKillIfNeeded(pid: pid)
        }
    }

    private func forceKillIfNeeded(pid: Int32) {
        lock.lock()
        let shouldKill = wantsCancel
            && process?.processIdentifier == pid
            && process?.isRunning == true
        lock.unlock()
        if shouldKill {
            Darwin.kill(pid, SIGKILL)
        }
    }
}

private final class SFTPTransferOperationState: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func markFinished() {
        lock.lock()
        finished = true
        lock.unlock()
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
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
    let item: SFTPTransferItem
    var remoteTarget: (profileID: UUID, directory: String, name: String)? = nil
    let operation: @Sendable (_ resume: Bool, _ control: SFTPProcessControl) throws -> Void
    let progressProbe: @Sendable () -> Int64?
    let completion: @MainActor @Sendable () -> Void
}

@MainActor
final class SFTPTransferQueue: ObservableObject {
    @Published private(set) var items: [SFTPTransferItem] = []
    @Published var conflictPolicy: SFTPConflictPolicy = .rename
    let completedDownloads = PassthroughSubject<URL, Never>()

    private var requests: [UUID: SFTPTransferRequest] = [:]
    private var controls: [UUID: SFTPProcessControl] = [:]
    private var worker: Task<Void, Never>?
    private var startedRequests: Set<UUID> = []

    var activeCount: Int {
        items.filter { !$0.phase.isTerminal }.count
    }

    var completedCount: Int {
        items.filter { $0.phase == .completed }.count
    }

    func pendingDownloads(in directory: URL) -> SFTPLocalReservations {
        SFTPLocalReservations(directory: directory, paths: items.compactMap {
            $0.direction == .download && !$0.phase.isTerminal ? $0.destination : nil
        })
    }

    func pendingRemoteNames(for profileID: UUID, in directory: String) -> Set<String> {
        Set(items.compactMap { item in
            guard !item.phase.isTerminal, let target = requests[item.id]?.remoteTarget,
                  target.profileID == profileID, target.directory == directory else { return nil }
            return target.name
        })
    }

    func enqueue(_ request: SFTPTransferRequest) {
        requests[request.item.id] = request
        items.append(request.item)
        startWorkerIfNeeded()
    }

    func pause(_ id: UUID) {
        guard let index = index(of: id), items[index].phase == .running else { return }
        controls[id]?.pause()
        items[index].phase = .paused
    }

    func resume(_ id: UUID) {
        guard let index = index(of: id), items[index].phase == .paused else { return }
        controls[id]?.resume()
        items[index].phase = .running
    }

    func cancel(_ id: UUID) {
        guard let index = index(of: id), !items[index].phase.isTerminal else { return }
        controls[id]?.cancel()
        items[index].phase = .cancelled
        items[index].errorMessage = nil
    }

    private func destinationReused(at index: Int) -> Bool {
        // A newer attempt may already have written different bytes, even if it
        // has since failed or been cancelled. Never resume into that file.
        let others = items.indices.filter { $0 > index || ($0 < index && !items[$0].phase.isTerminal) }
        let item = items[index]
        if item.direction == .download {
            let target = URL(fileURLWithPath: item.destination, isDirectory: false)
            let paths = others.compactMap { items[$0].direction == .download ? items[$0].destination : nil }
            return SFTPLocalReservations(directory: target.deletingLastPathComponent(), paths: paths)
                .contains(target)
        }
        guard let target = requests[item.id]?.remoteTarget else { return false }
        return others.contains { other in
            guard let candidate = requests[items[other].id]?.remoteTarget else { return false }
            return candidate == target
        }
    }

    func retry(_ id: UUID) {
        guard let index = index(of: id),
              items[index].phase == .failed || items[index].phase == .cancelled
        else { return }
        guard !destinationReused(at: index) else {
            items[index].errorMessage = UpdateLocalization.text(
                ru: "Путь занят другой передачей. Выберите новое имя.",
                en: "Another transfer used this path. Choose a new name."
            )
            return
        }
        items[index].phase = .queued
        items[index].errorMessage = nil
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
        for item in items where !item.phase.isTerminal { cancel(item.id) }
    }

    func clearFinished() {
        let finished = Set(items.filter { $0.phase.isTerminal }.map(\.id))
        items.removeAll { finished.contains($0.id) }
        for id in finished {
            startedRequests.remove(id)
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
            // A cancelled queue entry that never ran owns no partial file.
            let isResume = !startedRequests.insert(next).inserted || items[itemIndex].transferredBytes > 0
            let control = SFTPProcessControl()
            controls[next] = control
            items[itemIndex].phase = .running
            items[itemIndex].errorMessage = nil
            let started = Date()

            let operationState = SFTPTransferOperationState()
            let operation = Task.detached(priority: .userInitiated) {
                defer { operationState.markFinished() }
                try request.operation(isResume, control)
            }
            while !operationState.isFinished {
                let elapsed = Date().timeIntervalSince(started)
                let phase = index(of: next).map { items[$0].phase } ?? .cancelled

                if SFTPTransferPollPolicy.shouldProbe(phase: phase) {
                    // Progress probes may perform filesystem or SFTP I/O. Never run
                    // them on MainActor: a slow stat/list request used to freeze row
                    // selection and make the progress UI appear stuck.
                    let measured = await Task.detached(priority: .utility) {
                        request.progressProbe()
                    }.value
                    updateProgress(next, request: request, started: started, measured: measured)
                }

                let delay = SFTPTransferPollPolicy.delayMilliseconds(
                    elapsed: elapsed,
                    phase: phase
                )
                try? await Task.sleep(for: .milliseconds(delay))
            }

            let result = await operation.result
            controls.removeValue(forKey: next)
            // Cancel → Retry can requeue the same ID while the old process is exiting.
            // Only the serial worker can move that retry from queued to running.
            guard let current = index(of: next), items[current].phase.isInFlight else { continue }
            switch result {
            case .success:
                updateProgress(next, request: request, started: started, measured: nil, completed: true)
                items[current].phase = .completed
                items[current].errorMessage = nil
                request.completion()
                if request.item.direction == .download {
                    completedDownloads.send(URL(fileURLWithPath: request.item.destination, isDirectory: false))
                }
            case .failure(let error):
                items[current].phase = .failed
                items[current].errorMessage = error.localizedDescription
            }
        }
    }

    private func updateProgress(
        _ id: UUID,
        request: SFTPTransferRequest,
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
