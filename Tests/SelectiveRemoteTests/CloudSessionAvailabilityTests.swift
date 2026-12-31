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

    @Test("Team publication refusal after preflight blocks only automatic session reads",
          arguments: [errSecAuthFailed, errSecUserCanceled, errSecNotAvailable])
    func teamPublicationRefusal(status: OSStatus) async throws {
        let store = CountingStore(initialSuccesses: 1)
        store.setError(status)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { _ in
            Issue.record("Denied publication must not send a request")
            throw URLError(.badURL)
        })
        let team = SelectiveRemoteTeamVaultAutoSync(
            remote: client, identityManager: .init(store: store),
            snapshotStore: { Issue.record("Unexpected snapshot access"); throw CancellationError() },
            snapshotConsumer: { _ in }
        )
        let id = try #require(UUID(uuidString: deviceID))
        do {
            _ = try await team.synchronizeOnce(endpoint: endpoint, deviceID: id)
            Issue.record("Expected a second-read refusal")
        } catch KeychainError.unexpectedStatus(let actual) {
            #expect(actual == status)
        }
        try #require(store.reads == 2)
        store.setError(nil)
        let automatic = await availability.check(endpoint: endpoint, deviceID: deviceID, client: client)
        if status == errSecNotAvailable {
            #expect(automatic && store.reads == 3)
            return
        }
        try #require(!automatic && store.reads == 2)
        let report = try await team.synchronizeOnce(endpoint: endpoint, deviceID: id)
        #expect(report.synchronizedVaults == 0)
        #expect(store.reads == 2)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client, userInitiated: true))
        #expect(store.reads == 3)
    }

    @Test("Restoring an account cancels the stale Team read but keeps the next poll scheduled")
    func teamPollAfterRestore() async throws {
        let store = CountingStore()
        store.setError(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { _ in
            Issue.record("A detached polling scope must not start a request")
            throw URLError(.badURL)
        })
        let id = try #require(UUID(uuidString: deviceID))
        let task = Task { [availability, endpoint] in
            await SelectiveRemoteTeamVaultAutoSync.poll(interval: .milliseconds(5)) {
                let epoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
                let available = await client.hasPollingSession(endpoint: endpoint, epoch: epoch)
                guard available, store.reads == 1 else {
                    #expect(available && store.reads == 2)
                    // Cancel the actual worker, as stop() would.
                    withUnsafeCurrentTask { $0?.cancel() }
                    return
                }
                await availability.didRestoreAccount(at: endpoint)
                do {
                    _ = try await client.pollTeamPublicationSession(endpoint: endpoint, deviceID: id, epoch: epoch)
                    Issue.record("Expected detached session to be canceled")
                } catch is CancellationError {
                    #expect(store.reads == 1)
                    throw CancellationError()
                }
            }
        }
        await task.value
        #expect(store.reads == 2)
    }

    @Test("A Personal poll captured before a refusal cannot read again after it")
    func personalPollAfterRefusal() async throws {
        let store = CountingStore()
        store.setError(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { _ in
            Issue.record("Unexpected request after background refusal")
            throw URLError(.badURL)
        })
        let session = try await client.sessionBinding(endpoint: endpoint)
        store.setError(errSecUserCanceled)
        try #require(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        try #require(store.reads == 2)
        _ = try? await client.pollPersonalVault(session: session)
        #expect(store.reads == 2)
    }

    @Test("Notification polling respects a late denial after the session indicator turned on",
          arguments: [errSecAuthFailed, errSecUserCanceled], [false, true])
    func notificationDenial(status: OSStatus, restored: Bool) async throws {
        let store = CountingStore()
        store.setError(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { _ in
            Issue.record("Denied notification refresh must not reach the network")
            throw URLError(.badURL)
        })
        try #require(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client))
        if restored { availability.didRestoreAccount(at: endpoint) }
        store.setError(status)
        for _ in 0..<2 {
            // Each cycle starts by verifying the current notification account.
            let poll = CloudNotificationPoll(client: client, endpoint: endpoint)
            _ = try? await poll.currentUser()
            _ = try? await poll.pendingTeamInvitations()
            _ = try? await poll.pendingDeviceIDs()
            _ = try? await poll.deviceTrustRequests()
        }
        #expect(store.reads == 2)
        store.setError(nil)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client) == false)
        #expect(store.reads == 2)
        #expect(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client, userInitiated: true))
        #expect(store.reads == 3)
    }

    @Test("Notification polling retries transient errors and stops when the account changes")
    func notificationSessionChange() async throws {
        let store = CountingStore()
        store.setError(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { request in
            #expect(request.url?.path == "/v1/devices")
            return (Data(#"{"devices":[]}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        try #require(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client))
        let poll = CloudNotificationPoll(client: client, endpoint: endpoint)
        store.setError(errSecNotAvailable)
        _ = try? await poll.pendingDeviceIDs()
        store.setError(nil)
        #expect(try await poll.pendingDeviceIDs().isEmpty)
        let prior = store.reads
        SelectiveRemotePublicationLifecycle.invalidate(endpoint: endpoint)
        await #expect(throws: CancellationError.self) { try await poll.pendingDeviceIDs() }
        #expect(store.reads == prior)
    }

    @Test("A canceled device list prevents a second prompt, then an explicit retry reads both lists")
    func notificationDeviceListDenial() async throws {
        let store = CountingStore()
        store.setError(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { request in
            let path = request.url?.path
            #expect(path == "/v1/devices" || path == "/v1/device-trust/requests")
            let json = path == "/v1/devices" ? #"{"devices":[]}"# : #"{"requests":[]}"#
            return (Data(json.utf8), HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            )!)
        })
        try #require(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client))
        let poll = CloudNotificationPoll(client: client, endpoint: endpoint)
        store.setError(errSecUserCanceled)
        _ = try? await poll.pendingDeviceIDs()
        await #expect(throws: CancellationError.self) { try await poll.deviceTrustRequests() }
        #expect(store.reads == 2)
        store.setError(nil)
        try #require(await availability.check(
            endpoint: endpoint, deviceID: deviceID, client: client, userInitiated: true
        ))
        let retry = CloudNotificationPoll(client: client, endpoint: endpoint)
        #expect(try await retry.pendingDeviceIDs().isEmpty)
        #expect(try await retry.deviceTrustRequests().isEmpty)
    }

    @Test("A notification response from before a session reset is discarded", arguments: [false, true])
    func staleNotificationResponse(restore: Bool) async throws {
        let store = CountingStore()
        store.setError(nil)
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let (resume, finish) = AsyncStream.makeStream(of: Void.self)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { request in
            signal.yield()
            for await _ in resume { break }
            return (Data(#"{"devices":[]}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        try #require(await availability.check(endpoint: endpoint, deviceID: deviceID, client: client))
        let poll = CloudNotificationPoll(client: client, endpoint: endpoint)
        let pending = Task { try await poll.pendingDeviceIDs() }
        for await _ in started { break }
        if restore { availability.didRestoreAccount(at: endpoint) }
        else { SelectiveRemotePublicationLifecycle.invalidate(endpoint: endpoint) }
        finish.yield()
        await #expect(throws: CancellationError.self) { try await pending.value }
    }

    @Test("Opening notifications during the timer's credential prompt cannot enqueue another read",
          .timeLimit(.minutes(1)))
    func overlappingNotificationRefresh() async throws {
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let store = CountingStore {
            signal.yield()
            if release.wait(timeout: .now() + 2) == .timedOut {
                Issue.record("The second refresh waited for the pending prompt")
            }
        }
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { _ in
            throw URLError(.badURL)
        })
        let first = CloudNotificationPoll(client: client, endpoint: endpoint)
        let second = CloudNotificationPoll(client: client, endpoint: endpoint)
        let pending = Task { _ = try? await first.currentUser() }
        for await _ in started { break }
        _ = try? await second.currentUser()
        release.signal()
        await pending.value
        #expect(store.reads == 1)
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

    private let initialSuccesses: Int
    init(initialSuccesses: Int = 0, onRead: @escaping @Sendable () -> Void = {}) {
        self.initialSuccesses = initialSuccesses
        self.onRead = onRead
    }
    var reads: Int { lock.withLock { count } }
    func setError(_ value: OSStatus?) { lock.withLock { status = value } }

    func token(for endpoint: URL) throws -> String? {
        onRead()
        return try lock.withLock {
            count += 1
            if let status, count > initialSuccesses { throw KeychainError.unexpectedStatus(status) }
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
