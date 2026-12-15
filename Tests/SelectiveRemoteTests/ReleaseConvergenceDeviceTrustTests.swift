import CryptoKit
import Foundation
import Testing
@testable import SelectiveRemote

struct ReleaseConvergenceDeviceTrustTests {
    @Test func oldBackendReportsUnsupportedTrustCapability() async throws {
        let endpoint = URL(string: "https://release.invalid")!
        let store = SelectiveRemoteCloudMemoryTokenStore()
        store.saveToken(String(repeating: "s", count: 32), for: endpoint)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: store, dataLoader: { request in
            (Data("{\"error\":\"not_found\"}".utf8), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        })
        do {
            _ = try await client.deviceTrustSnapshot(endpoint: endpoint)
            Issue.record("Old backend must not appear to support device approval")
        } catch {
            #expect(error as? SelectiveRemoteCloudError == .serviceError(404, "device_trust_unsupported"))
        }
        do {
            _ = try await client.deviceTrustRequests(endpoint: endpoint)
            Issue.record("Missing trust request collection must not appear empty")
        } catch {
            #expect(error as? SelectiveRemoteCloudError == .serviceError(404, "device_trust_unsupported"))
        }
        #expect(store.token(for: endpoint) == String(repeating: "s", count: 32))
    }
    @Test("Background device proof uses an existing paired key and never approves the request")
    @MainActor
    func pairedMacAnswersOnlyItsOwnChallenge() async throws {
        let endpoint = try #require(URL(string: "https://devicetrust.invalid"))
        let accountID = UUID()
        let deviceID = UUID()
        let custodianID = UUID()
        let requestID = UUID()
        let challengeID = UUID()
        let time = Int(Date().timeIntervalSince1970)
        let root = P256.Signing.PrivateKey()
        let identity = P256.KeyAgreement.PrivateKey()
        let publicKey = try SelectiveRemoteTeamDevicePublicKey(identity.publicKey)
        let custodianKey = try SelectiveRemoteTeamDevicePublicKey(P256.KeyAgreement.PrivateKey().publicKey)
        let certificate = try SelectiveRemoteDeviceTrustV1.issueCertificate(
            root: root, accountID: accountID, deviceID: custodianID, publicKey: custodianKey,
            keyVersion: 1, issuedAt: time, serial: UUID()
        )
        let directory = try SelectiveRemoteDeviceTrustV1.signDirectory(
            root: root, accountID: accountID, version: 1, certificates: [certificate]
        )
        let pin = SelectiveRemoteDeviceTrustPin(
            accountID: accountID, rootFingerprint: SelectiveRemoteDeviceTrustV1.fingerprint(root.publicKey),
            highWater: 1, checkpointDigest: try SelectiveRemoteDeviceTrustV1.directoryDigest(directory)
        )
        let offer = try SelectiveRemoteDeviceTrustV1.createPossessionChallenge(
            accountID: accountID, requestID: requestID, deviceID: deviceID, publicKey: publicKey, issuedAt: time
        )
        let proof = try SelectiveRemoteDeviceTrustV1.answerPossessionChallenge(
            offer.challenge, devicePrivateKey: identity, devicePublicKey: publicKey
        )
        let snapshot = try JSONSerialization.data(withJSONObject: [
            "state": "ROOT_PUBLISHED",
            "rootPublicKey": root.publicKey.x963Representation.selectiveRemoteBase64URL,
            "rootFingerprint": pin.rootFingerprint, "custodianDeviceID": custodianID.canonicalCloudString,
            "checkpoint": try JSONSerialization.jsonObject(with: JSONEncoder().encode(directory)),
            "certificates": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(certificate))]
        ])
        struct OfferedChallenge: Encodable {
            let challenge: SelectiveRemoteDevicePossessionChallenge
            let state = "offered"
        }
        let challengeData = try JSONEncoder().encode(OfferedChallenge(challenge: offer.challenge))
        let challengePath = "/v1/device-trust/requests/\(requestID.canonicalCloudString)/challenges/\(challengeID.canonicalCloudString)"
        let stores = StagingNativeStores(endpoint: endpoint, accountID: accountID,
                                         deviceID: deviceID, storage: PublicationProtectedMemory())
        let tokens = SelectiveRemoteCloudMemoryTokenStore()
        tokens.saveToken(String(repeating: "s", count: 32), for: endpoint)

        let calls = DeviceTrustTransportCalls()
        let client = SelectiveRemoteCloudAPIClient(tokenStore: tokens, dataLoader: { request in
            let url = try #require(request.url)
            let method = request.httpMethod ?? "GET"
            await calls.record(method + " " + url.path)
            let data: Data
            switch (method, url.path) {
            case ("GET", "/v1/device-trust"): data = snapshot
            case ("GET", challengePath): data = challengeData
            case ("POST", challengePath):
                let body = try #require(request.httpBody)
                #expect(try JSONDecoder().decode([String: String].self, from: body) == ["proof": proof])
                data = Data(#"{"status":"answered"}"#.utf8)
            default:
                Issue.record("Unexpected request from background device proof")
                throw SelectiveRemoteCloudError.invalidResponse
            }
            return (data, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let coordinator = SelectiveRemoteCloudDeviceTrustCoordinator(
            endpoint: endpoint, client: client, accountID: accountID, deviceID: deviceID, local: stores,
            identities: SelectiveRemoteTeamDeviceIdentityManager(store: stores)
        )
        let request = SelectiveRemoteCloudDeviceTrustRequest(
            requestID: requestID, deviceID: deviceID, keyVersion: 1, publicKey: publicKey,
            status: "challenged", createdAt: "", expiresAt: "", name: "Test Mac", platform: "macos",
            challengeID: challengeID, challengeState: "offered"
        )
        try await coordinator.answerPairedDeviceChallenge(request)
        #expect(await calls.values.isEmpty)

        _ = try stores.savePinIfAbsent(pin, endpoint: endpoint)
        await #expect(throws: NativeCloudWorkspace.RegistryError.missingDeviceKey) {
            try await coordinator.answerPairedDeviceChallenge(request)
        }
        #expect(await calls.values.isEmpty)

        _ = try stores.savePrivateKeyIfAbsent(identity.rawRepresentation, for: endpoint, deviceID: deviceID)
        try await coordinator.answerPairedDeviceChallenge(request)
        #expect(await calls.values == [
            "GET /v1/device-trust", "GET " + challengePath, "POST " + challengePath
        ])
    }

    @Test func unknownErrorsAndStatusesDoNotExposeServerContent() {
        for english in [false, true] {
            let secret = "internal_identifier_secret"
            let copy = CloudDeviceTrustPresentation.failure(
                SelectiveRemoteCloudError.serviceError(500, secret), english: english)
            #expect(!copy.contains(secret))
            #expect(!copy.contains("500"))
            #expect(!CloudDeviceTrustPresentation.requestStatus(secret, english: english).contains(secret))
            #expect(CloudDeviceTrustPresentation.failure(
                SelectiveRemoteDeviceTrustError.invalidSignature, english: english)
                .contains(english ? "Stop" : "Не продолжайте"))
        }
    }
}

private actor DeviceTrustTransportCalls {
    private(set) var values: [String] = []
    func record(_ call: String) { values.append(call) }
}
