import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Cloud connection errors and recovery")
struct CloudConnectionIssueTests {
    @Test("Transport codes distinguish confirmed failure modes")
    func transportClassification() {
        let cases: [(URLError.Code, CloudConnectionIssue)] = [
            (.notConnectedToInternet, .offline),
            (.cannotConnectToHost, .unreachable),
            (.cannotFindHost, .unreachable),
            (.dnsLookupFailed, .unreachable),
            (.networkConnectionLost, .interrupted),
            (.timedOut, .timedOut),
            (.serverCertificateUntrusted, .certificateRejected),
            (.serverCertificateHasUnknownRoot, .certificateRejected),
            (.serverCertificateHasBadDate, .certificateRejected),
            (.serverCertificateNotYetValid, .certificateRejected),
            (.secureConnectionFailed, .secureConnectionFailed),
            (.unknown, .unknown),
        ]
        for (code, issue) in cases {
            #expect(CloudConnectionIssue(URLError(code)) == issue)
        }
        let unrelatedError = NSError(domain: "test.error", code: URLError.timedOut.rawValue)
        #expect(CloudConnectionIssue(unrelatedError) == .unknown)
    }

    @Test("Displayed diagnostics use the selected language and omit raw error contents")
    func safeLocalizedMessages() {
        let raw = "Could not connect to the server. fixture.internal/session-test-value"
        let error = NSError(domain: NSURLErrorDomain, code: URLError.cannotConnectToHost.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: raw])
        let issue = CloudConnectionIssue(error)
        #expect(issue.message(english: false).contains("Проверьте адрес"))
        #expect(issue.message(english: true).contains("Check the address"))
        #expect(!issue.message(english: false).contains(raw))
        #expect(!issue.message(english: true).contains("session-test-value"))
        #expect(CloudConnectionIssue.timedOut.message(english: false).contains("Истекло время"))
        #expect(CloudConnectionIssue.timedOut.message(english: true).contains("timed out"))
        #expect(CloudConnectionIssue.certificateRejected.message(english: false).contains("Сертификат"))
        #expect(CloudConnectionIssue.certificateRejected.message(english: true).contains("certificate"))
        #expect(!CloudConnectionIssue.secureConnectionFailed.message(english: true).contains("certificate"))
        #expect(CloudConnectionIssue.unknown.message(english: false).contains("Повторите попытку"))
        #expect(CloudConnectionIssue.unknown.message(english: true).contains("Try again"))
    }

    @Test("Account errors keep their meaning and unrecognized service codes stay private")
    func cloudErrors() {
        let ended = CloudConnectionIssue(SelectiveRemoteCloudError.authenticationRequired)
        #expect(ended.message(english: false).contains("Войдите снова"))
        #expect(ended.message(english: true).contains("Sign in again"))
        let credentials = CloudConnectionIssue(SelectiveRemoteCloudError.serviceError(401, "invalid_credentials"))
        #expect(credentials.message(english: false).contains("почта или пароль"))
        #expect(credentials.message(english: true).contains("email or password"))
        let service = CloudConnectionIssue(SelectiveRemoteCloudError.serviceError(503, "session-test-value"))
        for english in [false, true] {
            #expect(service.message(english: english).contains("HTTP 503"))
            #expect(!service.message(english: english).contains("session-test-value"))
        }
    }

    @Test("A network failure leaves the same stored session usable on the following request")
    func networkFailurePreservesSession() async throws {
        let endpoint = try SelectiveRemoteCloudEndpoint.normalized("https://cloud-connection-qa.example.invalid")
        let token = String(repeating: "t", count: 43)
        let store = SelectiveRemoteCloudMemoryTokenStore()
        store.saveToken(token, for: endpoint)
        let disconnected = SelectiveRemoteCloudAPIClient(
            tokenStore: store,
            dataLoader: { _ in throw URLError(.notConnectedToInternet) }
        )
        let session = try await disconnected.sessionBinding(endpoint: endpoint)
        do {
            _ = try await disconnected.currentAccount(endpoint: endpoint, session: session)
            Issue.record("The injected network failure did not reach the caller")
        } catch {
            #expect(CloudConnectionIssue(error) == .offline)
        }
        #expect(store.token(for: endpoint) == token)

        let userID = UUID()
        let deviceID = UUID()
        let payload = try JSONEncoder().encode([
            "id": userID.canonicalCloudString, "deviceID": deviceID.canonicalCloudString,
            "email": "connection-qa@example.invalid", "username": "connection-qa", "displayName": "Connection QA",
        ])
        let response = try #require(HTTPURLResponse(url: endpoint.appending(path: "v1/me"),
                                                    statusCode: 200, httpVersion: nil, headerFields: nil))
        let connected = SelectiveRemoteCloudAPIClient(
            tokenStore: store,
            dataLoader: { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
                return (payload, response)
            }
        )
        let identity = try await connected.currentAccount(endpoint: endpoint, session: session)
        #expect(identity.user.id == userID && identity.deviceID == deviceID)
        #expect(identity.session.epoch == session.epoch)
        #expect(store.token(for: endpoint) == token)
    }
}
