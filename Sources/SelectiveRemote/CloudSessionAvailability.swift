import Foundation
import Security

/// Shares only concurrent UI checks. A workspace lives for the lifetime of this process.
/// A positive result is never cached and cannot authorize a later operation.
@MainActor
final class CloudSessionAvailability {
    static let shared = CloudSessionAvailability()
    private var pending: [UUID: Task<Bool, Never>] = [:]
    private var denied: [URL: UUID] = [:]

    func check(
        endpoint: URL, deviceID: String, client: SelectiveRemoteCloudAPIClient,
        userInitiated: Bool = false
    ) async -> Bool {
        let epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        if !userInitiated {
            // Native login sets this before signing in. Local-only startup must not
            // activate or decrypt a credential vault just to decide what to show.
            guard UUID(uuidString: deviceID)?.isSelectiveRemoteCloudUUID == true,
                  denied[endpoint] != epoch else { return false }
        }
        if let inFlight = pending[epoch] { return await inFlight.value }

        let request = Task { () -> Bool in
            defer { pending[epoch] = nil }
            do {
                _ = try await client.sessionBinding(endpoint: endpoint, expectedEpoch: epoch)
                guard SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch else { return false }
                denied[endpoint] = nil
                return true
            } catch let KeychainError.unexpectedStatus(status)
                where status == errSecAuthFailed || status == errSecUserCanceled {
                if SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) == epoch {
                    denied[endpoint] = epoch
                }
            } catch {
                // A locked screen can temporarily prevent interaction without a user denial.
            }
            return false
        }
        pending[epoch] = request
        return await request.value
    }

    func didRestoreAccount(at endpoint: URL) {
        denied[endpoint] = nil
    }
}
