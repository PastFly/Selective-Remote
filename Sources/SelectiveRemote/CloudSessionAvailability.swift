import Foundation
import Security

/// Shares only concurrent UI checks. A workspace lives for the lifetime of this process.
/// A positive result is never cached and cannot authorize a later operation.
@MainActor
final class CloudSessionAvailability {
    static let shared = CloudSessionAvailability()
    private var pending: [UUID: Task<Bool, Never>] = [:]

    func check(
        endpoint: URL, deviceID: String, client: SelectiveRemoteCloudAPIClient,
        userInitiated: Bool = false
    ) async -> Bool {
        let epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        if !userInitiated {
            // Native login sets this before signing in. Local-only startup must not
            // activate or decrypt a credential vault just to decide what to show.
            guard UUID(uuidString: deviceID)?.isSelectiveRemoteCloudUUID == true else { return false }
        }
        if let inFlight = pending[epoch] { return await inFlight.value }

        let request = Task { () -> Bool in
            defer { pending[epoch] = nil }
            let available = await client.hasPollingSession(
                endpoint: endpoint, epoch: epoch, userInitiated: userInitiated
            )
            return available && SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch
        }
        pending[epoch] = request
        return await request.value
    }

    func didRestoreAccount(at endpoint: URL) {
        CloudPollingSessionReads.shared.didRestoreAccount(at: endpoint)
    }
}

/// The indicator, invitations and both Vault pollers have independent clients.
/// Serialize only their synchronous session preflights so a second caller cannot
/// enter the credential store before the first refusal is recorded.
private final class CloudPollingSessionReads: @unchecked Sendable {
    static let shared = CloudPollingSessionReads()
    private let lock = NSLock()
    private var denied: [URL: (epoch: UUID, status: OSStatus)] = [:]

    func read(
        endpoint: URL, epoch: UUID, userInitiated: Bool = false,
        _ operation: () throws -> SelectiveRemoteCloudSessionBinding
    ) throws -> SelectiveRemoteCloudSessionBinding {
        try lock.withLock {
            try Task.checkCancellation()
            guard SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch else {
                throw CancellationError()
            }
            if !userInitiated, let refusal = denied[endpoint], refusal.epoch == epoch {
                throw KeychainError.unexpectedStatus(refusal.status)
            }
            do {
                let session = try operation()
                denied[endpoint] = nil
                return session
            } catch let KeychainError.unexpectedStatus(status)
                where status == errSecAuthFailed || status == errSecUserCanceled {
                denied[endpoint] = (epoch, status)
                throw KeychainError.unexpectedStatus(status)
            }
        }
    }

    func didRestoreAccount(at endpoint: URL) {
        lock.withLock { denied[endpoint] = nil }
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

    nonisolated func personalPollingSession(
        endpoint: URL, deviceID: UUID, expectedEpoch: UUID
    ) throws -> SelectiveRemoteCloudSessionBinding {
        try CloudPollingSessionReads.shared.read(endpoint: endpoint, epoch: expectedEpoch) {
            try personalVaultSessionBinding(endpoint: endpoint, deviceID: deviceID, expectedEpoch: expectedEpoch)
        }
    }
}
