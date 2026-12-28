import Foundation
import Security
import Testing
@testable import SelectiveRemote

@Suite("Background Cloud session availability")
@MainActor
struct CloudSessionAvailabilityTests {
    private let availability = CloudSessionAvailability()
    private let deviceID = UUID().uuidString
    private let endpoint = URL(string: "https://availability-\(UUID()).example.invalid")!

    @Test("Local-only startup and invitation polling never read the credential store")
    func localStartup() async {
        let deviceID = ""
        let store = CountingStore()
        let indicator = SelectiveRemoteCloudAPIClient(tokenStore: store)
        let invitations = SelectiveRemoteCloudAPIClient(tokenStore: store)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: indicator) == false)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: invitations) == false)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: invitations) == false)
        #expect(store.reads == 0)
    }

    @Test("A denied read stops duplicate startup checks and polling until a user retry",
          arguments: [errSecAuthFailed, errSecUserCanceled])
    func denied(status: OSStatus) async {
        let store = CountingStore()
        store.setError(status)
        let indicator = SelectiveRemoteCloudAPIClient(tokenStore: store)
        let invitations = SelectiveRemoteCloudAPIClient(tokenStore: store)
        async let first = availability.check(endpoint: endpoint, deviceID: deviceID, client: indicator)
        async let second = availability.check(endpoint: endpoint, deviceID: deviceID, client: invitations)
        let results = await [first, second]
        #expect(results == [false, false])
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: invitations) == false)
        #expect(store.reads == 1)
        store.setError(nil)
        #expect(await availability.check(
            endpoint: endpoint, deviceID: deviceID, client: indicator, userInitiated: true
        ))
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: invitations))
        #expect(store.reads == 3)
    }

    @Test("Personal and Team polling honor a denied background session read",
          arguments: [errSecAuthFailed, errSecUserCanceled])
    func pollingAfterDenial(status: OSStatus) async throws {
        let store = CountingStore()
        store.setError(status)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { _ in
            Issue.record("An unavailable session must not start a request")
            throw URLError(.badURL)
        })
        let personal = SelectiveRemotePersonalVaultAutoSync(client: client, keyStore: store)
        let team = SelectiveRemoteTeamVaultAutoSync(
            remote: client, identityManager: .init(store: store), snapshotConsumer: { _ in }
        )
        let id = try #require(UUID(uuidString: deviceID))
        let epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        for _ in 0..<2 {
            let report = try await team.synchronizeOnce(endpoint: endpoint, deviceID: id)
            #expect(report.synchronizedVaults == 0)
            do {
                _ = try await personal.checkForChanges(endpoint: endpoint, deviceID: id)
                Issue.record("Personal sync must surface the original Keychain refusal")
            } catch KeychainError.unexpectedStatus(let error) {
                #expect(error == status)
            }
            await personal.schedule(
                endpoint: endpoint, deviceID: id, expectedSessionEpoch: epoch,
                profiles: [], snippets: [], forwarding: [], sshKeys: []
            ).value
        }
        #expect(store.reads == 1)
        store.setError(nil)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client, userInitiated: true))
        #expect(store.reads == 2)

        SelectiveRemotePublicationLifecycle.invalidate(endpoint: endpoint)
        store.setError(status)
        let next = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        async let teamAttempt = team.synchronizeOnce(endpoint: endpoint, deviceID: id)
        async let indicator = availability.check(endpoint: endpoint, deviceID: deviceID, client: client)
        await personal.schedule(
            endpoint: endpoint, deviceID: id, expectedSessionEpoch: next,
            profiles: [], snippets: [], forwarding: [], sshKeys: []
        ).value
        let report = try await teamAttempt
        let available = await indicator
        #expect(report.synchronizedVaults == 0)
        #expect(!available)
        #expect(store.reads == 3)
    }

    @Test("A background poll after a refusal cannot consume an explicit retry")
    func racingRetry() async {
        let store = CountingStore()
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        store.setError(nil)
        let background = Task { @MainActor in
            await availability.check(endpoint: endpoint, deviceID: deviceID, client: client)
        }
        let retry = Task { @MainActor in
            await availability.check(endpoint: endpoint, deviceID: deviceID, client: client, userInitiated: true)
        }
        #expect(await background.value == false)
        #expect(await retry.value)
        #expect(store.reads == 2)
    }

    @Test("A pending indicator read never blocks account restoration or another session",
          .timeLimit(.minutes(1)), arguments: [false, true])
    func independentRead(changeSession: Bool) async {
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let finish = DispatchSemaphore(value: 0)
        let slow = CountingStore {
            signal.yield()
            signal.finish()
            if finish.wait(timeout: .now() + 3) == .timedOut {
                Issue.record("An independent read or account restoration waited for the simulated prompt")
            }
        }
        let client = SelectiveRemoteCloudAPIClient(tokenStore: slow)
        let pending = Task { @MainActor in
            await availability.check(endpoint: endpoint, deviceID: deviceID, client: client)
        }
        for await _ in started { break }
        let other: URL
        if changeSession {
            SelectiveRemotePublicationLifecycle.invalidate(endpoint: endpoint)
            other = endpoint
        } else {
            availability.didRestoreAccount(at: endpoint)
            other = URL(string: "https://other-\(UUID()).example.invalid")!
        }
        let ready = CountingStore()
        ready.setError(nil)
        let second = SelectiveRemoteCloudAPIClient(tokenStore: ready)
        #expect(await availability.check(endpoint: other, deviceID: deviceID, client: second))
        if !changeSession {
            #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: second))
        }
        finish.signal()
        #expect(await pending.value == false)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: second))
    }

    @Test("An explicit restore still finds a session with missing device preferences")
    func restore() async {
        let store = CountingStore()
        store.setError(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store)
        #expect(await availability.check(endpoint: endpoint, deviceID: "", client: client, userInitiated: true))
        #expect(store.reads == 1)
        store.setError(errSecAuthFailed)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        #expect(store.reads == 2)
        store.setError(nil)
        availability.didRestoreAccount(at: endpoint)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client))
        #expect(store.reads == 3)
    }

    @Test("Transient failures can retry and another session is independent of a prior denial",
          arguments: [errSecNotAvailable, errSecInteractionNotAllowed])
    func transientOrChangedSession(status: OSStatus) async {
        let store = CountingStore()
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store)
        store.setError(status)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        store.setError(errSecAuthFailed)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        #expect(store.reads == 2)
        store.setError(nil)
        let other = URL(string: "https://other.example.invalid")!
        #expect(await availability.check(endpoint: other, deviceID: deviceID, client: client))
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        #expect(store.reads == 3)
        SelectiveRemotePublicationLifecycle.invalidate(endpoint: endpoint)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client))
        #expect(store.reads == 4)
    }
}

private final class CountingStore: SelectiveRemoteCloudTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private let onRead: @Sendable () -> Void
    private var count = 0
    private var status: OSStatus? = errSecAuthFailed

    init(onRead: @escaping @Sendable () -> Void = {}) { self.onRead = onRead }
    var reads: Int { lock.withLock { count } }
    func setError(_ value: OSStatus?) { lock.withLock { status = value } }

    func token(for endpoint: URL) throws -> String? {
        onRead()
        return try lock.withLock {
            count += 1
            if let status { throw KeychainError.unexpectedStatus(status) }
            return String(repeating: "x", count: 43)
        }
    }

    func saveToken(_ token: String, for endpoint: URL) throws { Issue.record("Unexpected write") }
    func removeToken(for endpoint: URL) throws { Issue.record("Unexpected removal") }
}

extension CountingStore: SelectiveRemoteTeamDeviceKeyStore, SelectiveRemotePersonalVaultKeyStore {
    func privateKeyRepresentation(for endpoint: URL, deviceID: UUID) throws -> Data? { throw unexpected() }
    func savePrivateKeyIfAbsent(_ representation: Data, for endpoint: URL, deviceID: UUID) throws -> Data {
        throw unexpected()
    }
    func removePrivateKey(for endpoint: URL, deviceID: UUID) throws { throw unexpected() }
    func material(endpoint: URL, deviceID: UUID) throws -> SelectiveRemotePersonalVaultKeyMaterial? {
        throw unexpected()
    }
    func save(_ material: SelectiveRemotePersonalVaultKeyMaterial, endpoint: URL, deviceID: UUID) throws {
        throw unexpected()
    }
    func remove(endpoint: URL, deviceID: UUID) throws { throw unexpected() }

    private func unexpected() -> Error {
        Issue.record("Unexpected Vault key access after session denial")
        return KeychainError.invalidData
    }
}
