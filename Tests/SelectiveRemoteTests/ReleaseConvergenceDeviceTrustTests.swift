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

    @Test("Custodian approves only the key confirmed by fingerprint and a matching live proof")
    @MainActor
    func custodianApprovalIsBoundToComparedKey() async throws {
        let endpoint = try #require(URL(string: "https://custodian.invalid"))
        let accountID = UUID()
        let custodianID = UUID()
        let deviceID = UUID()
        let requestID = UUID()
        let challengeID = UUID()
        let now = Int(Date().timeIntervalSince1970)
        let root = P256.Signing.PrivateKey()
        let custodianIdentity = P256.KeyAgreement.PrivateKey()
        let deviceIdentity = P256.KeyAgreement.PrivateKey()
        let deviceKey = try SelectiveRemoteTeamDevicePublicKey(deviceIdentity.publicKey)
        let unrelatedKey = try SelectiveRemoteTeamDevicePublicKey(P256.KeyAgreement.PrivateKey().publicKey)
        let certificate = try SelectiveRemoteDeviceTrustV1.issueCertificate(
            root: root, accountID: accountID, deviceID: custodianID,
            publicKey: SelectiveRemoteTeamDevicePublicKey(custodianIdentity.publicKey),
            keyVersion: 1, issuedAt: now, serial: UUID()
        )
        let directory = try SelectiveRemoteDeviceTrustV1.signDirectory(
            root: root, accountID: accountID, version: 1, certificates: [certificate]
        )
        let pin = SelectiveRemoteDeviceTrustPin(
            accountID: accountID, rootFingerprint: SelectiveRemoteDeviceTrustV1.fingerprint(root.publicKey),
            highWater: 1, checkpointDigest: try SelectiveRemoteDeviceTrustV1.directoryDigest(directory)
        )
        let snapshot = try JSONSerialization.data(withJSONObject: [
            "state": "ROOT_PUBLISHED", "rootPublicKey": root.publicKey.x963Representation.selectiveRemoteBase64URL,
            "rootFingerprint": pin.rootFingerprint, "custodianDeviceID": custodianID.canonicalCloudString,
            "checkpoint": try JSONSerialization.jsonObject(with: JSONEncoder().encode(directory)),
            "certificates": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(certificate))]
        ])
        func answeredRequest(key: SelectiveRemoteTeamDevicePublicKey) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["requests": [[
                "requestID": requestID.canonicalCloudString, "deviceID": deviceID.canonicalCloudString,
                "keyVersion": 1, "publicKey": try JSONSerialization.jsonObject(with: JSONEncoder().encode(key)),
                "status": "answered", "createdAt": "", "expiresAt": "", "name": "Test Mac", "platform": "macos",
                "challengeID": challengeID.canonicalCloudString, "challengeState": "answered"
            ]]])
        }
        let matchingRequest = try answeredRequest(key: deviceKey)
        let mismatchedRequest = try answeredRequest(key: unrelatedKey)
        let requestPath = "/v1/device-trust/requests/\(requestID.canonicalCloudString)"
        let startPath = requestPath + "/challenges"
        let challengePath = startPath + "/" + challengeID.canonicalCloudString
        let approvalPath = requestPath + "/approve"
        let secrets = StagingNativeStores(endpoint: endpoint, accountID: accountID,
            deviceID: custodianID, storage: PublicationProtectedMemory(), fixtureTrustRoot: root)
        _ = try secrets.savePinIfAbsent(pin, endpoint: endpoint)
        _ = try secrets.savePrivateKeyIfAbsent(custodianIdentity.rawRepresentation, for: endpoint, deviceID: custodianID)
        let tokens = SelectiveRemoteCloudMemoryTokenStore()
        tokens.saveToken(String(repeating: "s", count: 32), for: endpoint)
        let probe = CustodianApprovalProbe()
        let deviceIdentityBytes = deviceIdentity.rawRepresentation
        let client = SelectiveRemoteCloudAPIClient(tokenStore: tokens, dataLoader: { request in
            struct ChallengeBody: Codable {
                let challenge: SelectiveRemoteDevicePossessionChallenge
                var state: String? = nil
                var proof: String? = nil
            }

            let url = try #require(request.url)
            let method = request.httpMethod ?? "GET"
            let data: Data
            switch (method, url.path) {
            case ("GET", "/v1/device-trust"):
                data = snapshot
            case ("POST", startPath):
                let body = try JSONDecoder().decode(ChallengeBody.self, from: #require(request.httpBody))
                await probe.offer(body.challenge)
                data = try JSONSerialization.data(withJSONObject: [
                    "challengeID": challengeID.canonicalCloudString, "status": "challenged"
                ])
            case ("GET", challengePath):
                let challenge = try #require(await probe.challenge)
                let privateKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: deviceIdentityBytes)
                let proof = try SelectiveRemoteDeviceTrustV1.answerPossessionChallenge(
                    challenge, devicePrivateKey: privateKey, devicePublicKey: deviceKey
                )
                data = try JSONEncoder().encode(ChallengeBody(challenge: challenge, state: "answered", proof: proof))
            case ("GET", "/v1/device-trust/requests"):
                data = await probe.matches ? matchingRequest : mismatchedRequest
            case ("POST", approvalPath):
                let approval = try JSONDecoder().decode(CustodianApprovalProbe.Approval.self, from: #require(request.httpBody))
                await probe.record(approval)
                data = Data(#"{"status":"approved"}"#.utf8)
            default:
                Issue.record("Unexpected request from custodian")
                throw SelectiveRemoteCloudError.invalidResponse
            }
            return (data, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let coordinator = SelectiveRemoteCloudDeviceTrustCoordinator(
            endpoint: endpoint, client: client, accountID: accountID, deviceID: custodianID, local: secrets,
            identities: SelectiveRemoteTeamDeviceIdentityManager(store: secrets)
        )
        let request = SelectiveRemoteCloudDeviceTrustRequest(
            requestID: requestID, deviceID: deviceID, keyVersion: 1, publicKey: deviceKey,
            status: "pending", createdAt: "", expiresAt: "", name: "Test Mac", platform: "macos",
            challengeID: nil, challengeState: nil
        )
        await #expect(throws: SelectiveRemoteDeviceTrustError.untrustedRoot) {
            _ = try await coordinator.startApproval(request, confirmedFingerprint: "")
        }
        #expect(await probe.challenge == nil)
        #expect(await probe.approvals.isEmpty)

        let fingerprint = SelectiveRemoteCloudDeviceTrustCoordinator.keyFingerprint(deviceKey)
        let pending = try await coordinator.startApproval(request, confirmedFingerprint: fingerprint)
        await #expect(throws: SelectiveRemoteDeviceTrustError.invalidRecord) {
            try await coordinator.finishApproval(pending)
        }
        #expect(await probe.approvals.isEmpty)

        await probe.returnComparedKey()
        try await coordinator.finishApproval(pending)

        let approvals = await probe.approvals
        let approval = try #require(approvals.first)
        #expect(approvals.count == 1)
        #expect(approval.challengeID == challengeID)
        #expect(approval.certificate.payload.deviceID == deviceID)
        #expect(approval.certificate.payload.publicKey == deviceKey)
        #expect(try SelectiveRemoteDeviceTrustV1.verifyDirectory(
            rootPublicKey: root.publicKey, directory: approval.checkpoint, pin: pin
        ) == 2)
    }

    @Test("Automatic approval retries temporary status reads and stops on trust or session errors")
    func automaticApprovalStatusRetryPolicy() {
        let retry = SelectiveRemoteCloudDeviceTrustView.shouldRetryApprovalStatusRead
        #expect(retry(URLError(.networkConnectionLost)))
        #expect(retry(URLError(.timedOut)))
        for status in [408, 429, 500, 502, 503, 504] {
            #expect(retry(SelectiveRemoteCloudError.serviceError(status, nil)))
        }

        #expect(!retry(CancellationError()))
        #expect(!retry(URLError(.cancelled)))
        #expect(!retry(URLError(.serverCertificateUntrusted)))
        #expect(!retry(SelectiveRemoteCloudError.authenticationRequired))
        #expect(!retry(SelectiveRemoteCloudError.invalidResponse))
        #expect(!retry(SelectiveRemoteCloudError.serviceError(409, nil)))
        #expect(!retry(SelectiveRemoteDeviceTrustError.invalidSignature))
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

private actor CustodianApprovalProbe {
    struct Approval: Decodable, Sendable {
        let challengeID: UUID
        let certificate: SelectiveRemoteSignedDeviceCertificate
        let checkpoint: SelectiveRemoteSignedDeviceDirectory
    }

    private(set) var challenge: SelectiveRemoteDevicePossessionChallenge?
    private(set) var matches = false
    private(set) var approvals: [Approval] = []

    func offer(_ challenge: SelectiveRemoteDevicePossessionChallenge) {
        self.challenge = challenge
    }

    func returnComparedKey() {
        matches = true
    }

    func record(_ approval: Approval) {
        approvals.append(approval)
    }
}
