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
        let id = UUID()
        let epoch: UUID
        let admission = NSLock()
        var notificationClients = Set<ObjectIdentifier>()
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

    private func currentScope(endpoint: URL, epoch: UUID) throws -> Scope {
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: epoch) {
            state.withLock {
                if let current = scopes[endpoint], current.epoch == epoch { return current }
                let next = Scope(epoch)
                scopes[endpoint] = next
                return next
            }
        }
    }

    func notificationScopeID(endpoint: URL, epoch: UUID) -> UUID? {
        try? currentScope(endpoint: endpoint, epoch: epoch).id
    }

    func read(
        endpoint: URL, epoch: UUID, userInitiated: Bool = false,
        _ operation: () throws -> SelectiveRemoteCloudSessionBinding
    ) throws -> SelectiveRemoteCloudSessionBinding {
        let scope = try currentScope(endpoint: endpoint, epoch: epoch)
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
        endpoint: URL, epoch: UUID, notification: (scopeID: UUID, clientID: ObjectIdentifier)? = nil,
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        let scope = state.withLock { scopes[endpoint] }
        // Opening the center can overlap its timer. Do not enqueue a second
        // credential read on the same client while the first is unresolved.
        if let notification {
            guard let scope, scope.id == notification.scopeID,
                  state.withLock({ scope.notificationClients.insert(notification.clientID).inserted })
            else { throw CancellationError() }
        }
        defer {
            if let notification, let scope {
                _ = state.withLock { scope.notificationClients.remove(notification.clientID) }
            }
        }
        func checkScope() throws {
            try Task.checkCancellation()
            guard SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch,
                  let scope, scope.epoch == epoch
            else { throw CancellationError() }
            try state.withLock {
                guard scopes[endpoint] === scope else { throw CancellationError() }
                if let status = scope.refusal {
                    if notification != nil { throw CancellationError() }
                    throw KeychainError.unexpectedStatus(status)
                }
            }
        }
        // A different poll may have received a denial since our preflight.
        // Only a fresh error from the operation may latch a new refusal.
        try checkScope()
        let result: T
        do {
            result = try await operation()
        } catch let KeychainError.unexpectedStatus(status)
            where status == errSecAuthFailed || status == errSecUserCanceled {
            if let scope, scope.epoch == epoch {
                state.withLock { scope.refusal = status }
            }
            throw KeychainError.unexpectedStatus(status)
        }
        try checkScope()
        return result
    }

    func didRestoreAccount(at endpoint: URL) {
        // Detach any in-flight read. Its eventual refusal belongs to its old scope.
        state.withLock { scopes[endpoint] = nil }
    }
}

/// The notification timers can outlive the initial successful session check.
/// Scope only background reads. Each API call still validates its own credentials.
struct CloudNotificationPoll: Sendable {
    private let client: SelectiveRemoteCloudAPIClient
    private let endpoint: URL
    private let scopeID: UUID?
    let epoch: UUID

    init(client: SelectiveRemoteCloudAPIClient, endpoint: URL) {
        self.client = client
        self.endpoint = endpoint
        epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        scopeID = CloudPollingSessionReads.shared.notificationScopeID(endpoint: endpoint, epoch: epoch)
    }

    private func load<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        guard let scopeID else { throw CancellationError() }
        return try await CloudPollingSessionReads.shared.observeRefusal(
            endpoint: endpoint, epoch: epoch, notification: (scopeID, ObjectIdentifier(client)), operation
        )
    }

    func currentUser() async throws -> SelectiveRemoteCloudUser {
        try await load { try await client.currentUser(endpoint: endpoint) }
    }

    func pendingTeamInvitations() async throws -> [SelectiveRemoteCloudTeamInvitation] {
        try await load { try await client.pendingTeamInvitations(endpoint: endpoint) }
    }

    func pendingDeviceIDs() async throws -> [UUID] {
        try await load { try await client.pendingDeviceIDs(endpoint: endpoint) }
    }

    func deviceTrustRequests() async throws -> [SelectiveRemoteCloudDeviceTrustRequest] {
        try await load { try await client.deviceTrustRequests(endpoint: endpoint) }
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

    func pollTeamPublicationSession(
        endpoint: URL, deviceID: UUID, epoch: UUID
    ) async throws -> SelectiveRemotePublicationSession? {
        try await CloudPollingSessionReads.shared.observeRefusal(endpoint: endpoint, epoch: epoch) {
            try await self.publicationSession(endpoint: endpoint, deviceID: deviceID)
        }
    }

    func pollPersonalVault(session: SelectiveRemoteCloudSessionBinding) async throws -> SelectiveRemoteCloudPersonalVault {
        try await CloudPollingSessionReads.shared.observeRefusal(endpoint: session.endpoint, epoch: session.epoch) {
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
