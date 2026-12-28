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
    private var count = 0
    private var status: OSStatus? = errSecAuthFailed

    var reads: Int { lock.withLock { count } }
    func setError(_ value: OSStatus?) { lock.withLock { status = value } }

    func token(for endpoint: URL) throws -> String? {
        try lock.withLock {
            count += 1
            if let status { throw KeychainError.unexpectedStatus(status) }
            return String(repeating: "x", count: 43)
        }
    }

    func saveToken(_ token: String, for endpoint: URL) throws { Issue.record("Unexpected write") }
    func removeToken(for endpoint: URL) throws { Issue.record("Unexpected removal") }
}
