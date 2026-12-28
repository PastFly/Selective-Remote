import Foundation
import Security

/// Shares only concurrent UI checks. A workspace lives for the lifetime of this process.
/// A positive result is never cached and cannot authorize a later operation.
@MainActor
final class CloudSessionAvailability {
    static let shared = CloudSessionAvailability()
    private var pending: [URL: (epoch: UUID, task: Task<Bool, Never>)] = [:]

    func check(
        endpoint: URL, deviceID: String, client: SelectiveRemoteCloudAPIClient,
        userInitiated: Bool = false
    ) async -> Bool {
        let epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        if !userInitiated {
            // Native login sets this before signing in. Local-only startup must not
            // activate or decrypt a credential vault just to decide what to show.
            guard UUID(uuidString: deviceID)?.isSelectiveRemoteCloudUUID == true,
                  !CloudPollingSessionReads.shared.refused(endpoint: endpoint, epoch: epoch) else { return false }
        }
        if let inFlight = pending[endpoint], inFlight.epoch == epoch { return await inFlight.task.value }
        pending[endpoint]?.task.cancel()

        let request = Task { () -> Bool in
            // An account restore can replace this task without changing the epoch.
            defer { if !Task.isCancelled { pending[endpoint] = nil } }
            let available = await client.hasPollingSession(
                endpoint: endpoint, epoch: epoch, userInitiated: userInitiated
            )
            return !Task.isCancelled && available && SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch
        }
        pending[endpoint] = (epoch, request)
        return await request.value
    }

    func didRestoreAccount(at endpoint: URL) {
        pending.removeValue(forKey: endpoint)?.task.cancel()
        CloudPollingSessionReads.shared.didRestoreAccount(at: endpoint)
    }
}

/// These clients share only a refusal. Never hold the state lock across a
/// credential prompt, and serialize preflights only for the same session.
private final class CloudPollingSessionReads: @unchecked Sendable {
    static let shared = CloudPollingSessionReads()
    private final class Scope {
        let epoch: UUID
        let admission = NSLock()
        var refusal: OSStatus?
        init(_ epoch: UUID) { self.epoch = epoch }
    }

    private let state = NSLock()
    private var scopes: [URL: Scope] = [:]

    func refused(endpoint: URL, epoch: UUID) -> Bool {
        state.withLock {
            guard let current = scopes[endpoint], current.epoch == epoch else { return false }
            return current.refusal != nil
        }
    }

    func read(
        endpoint: URL, epoch: UUID, userInitiated: Bool = false,
        _ operation: () throws -> SelectiveRemoteCloudSessionBinding
    ) throws -> SelectiveRemoteCloudSessionBinding {
        let scope = try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: epoch) {
            state.withLock {
                if let current = scopes[endpoint], current.epoch == epoch { return current }
                let next = Scope(epoch)
                scopes[endpoint] = next
                return next
            }
        }
        return try scope.admission.withLock {
            try Task.checkCancellation()
            guard SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch else {
                throw CancellationError()
            }
            try state.withLock {
                guard scopes[endpoint] === scope else { throw CancellationError() }
                if !userInitiated, let status = scope.refusal {
                    throw KeychainError.unexpectedStatus(status)
                }
            }
            do {
                let session = try operation()
                if userInitiated { state.withLock { scope.refusal = nil } }
                return session
            } catch let KeychainError.unexpectedStatus(status)
                where status == errSecAuthFailed || status == errSecUserCanceled {
                state.withLock { scope.refusal = status }
                throw KeychainError.unexpectedStatus(status)
            }
        }
    }

    // The API rechecks its session both before and after a request. Associate a
    // later refusal with the original scope, even if restoration finishes first.
    func observeRefusal<T: Sendable>(
        for session: SelectiveRemoteCloudSessionBinding, _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        let scope = state.withLock { scopes[session.endpoint] }
        do {
            return try await operation()
        } catch let KeychainError.unexpectedStatus(status)
            where status == errSecAuthFailed || status == errSecUserCanceled {
            if let scope, scope.epoch == session.epoch {
                state.withLock { scope.refusal = status }
            }
            throw KeychainError.unexpectedStatus(status)
        }
    }

    func didRestoreAccount(at endpoint: URL) {
        // Detach any in-flight read. Its eventual refusal belongs to its old scope.
        state.withLock { scopes[endpoint] = nil }
    }
}

extension SelectiveRemoteCloudAPIClient {
    func hasPollingSession(endpoint: URL, epoch: UUID, userInitiated: Bool = false) -> Bool {
        (try? CloudPollingSessionReads.shared.read(
            endpoint: endpoint, epoch: epoch, userInitiated: userInitiated
        ) {
            try sessionBinding(endpoint: endpoint, expectedEpoch: epoch)
        }) != nil
    }

    func pollPersonalVault(session: SelectiveRemoteCloudSessionBinding) async throws -> SelectiveRemoteCloudPersonalVault {
        try await CloudPollingSessionReads.shared.observeRefusal(for: session) {
            try await self.personalVault(endpoint: session.endpoint, session: session)
        }
    }

    nonisolated func personalPollingSession(
        endpoint: URL, deviceID: UUID, expectedEpoch: UUID
    ) throws -> SelectiveRemoteCloudSessionBinding {
        try CloudPollingSessionReads.shared.read(endpoint: endpoint, epoch: expectedEpoch) {
            try personalVaultSessionBinding(endpoint: endpoint, deviceID: deviceID, expectedEpoch: expectedEpoch)
        }
    }
}
