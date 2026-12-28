import Combine
import CryptoKit
import Foundation
import Security
import Testing
@testable import SelectiveRemote

@Suite("Personal Vault remote revision checks", .serialized)
@MainActor
struct PersonalVaultAutoSyncCheckTests {
    @Test("A synchronous snippet observer may capture the current session during an incoming commit", .timeLimit(.minutes(1)))
    func snippetObserverCanCaptureEpochDuringCommit() throws {
        let endpoint = URL(string: "https://observer-\(UUID()).example.invalid")!
        let expected = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint)
        let changed = PassthroughSubject<Void, Never>()
        var observed: UUID?
        let observation = changed.sink { observed = SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint) }
        try SelectiveRemotePublicationLifecycle.withCurrent(endpoint: endpoint, expectedEpoch: expected) {
            changed.send(())
        }
        #expect(observed == expected)
        withExtendedLifetime(observation) {}
    }

    @Test("An outgoing snapshot captured before account switch cannot enter the new account", .timeLimit(.minutes(1)))
    func outgoingSnapshotQueuedBeforeAccountSwitchIsDenied() async throws {
        let puts = PersonalCheckRequests()
        let fixture = try PersonalCheckFixture(remoteRevision: 5, verifyAuthorization: false, uploadResponse: { request, remote, _ in
            puts.record()
            return (try remote.acknowledge(request), try #require(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            )))
        })
        let capturedEpoch = SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint)
        let capturedSnippet = Self.localSnippet
        let oldMaterial = try #require(fixture.keys.value)
        let newMaterial = try SelectiveRemotePersonalVaultKeyMaterial(
            vaultID: UUID(uuidString: "88888888-8888-4888-8888-888888888888")!,
            vaultKey: Data(repeating: 0x55, count: 32), wrappedKey: oldMaterial.wrappedKey,
            revision: 5, documentHash: oldMaterial.documentHash
        )
        SelectiveRemotePublicationLifecycle.invalidate(endpoint: Self.endpoint)
        fixture.tokens.saveToken(String(repeating: "n", count: 43), for: Self.endpoint)
        fixture.keys.save(newMaterial, endpoint: Self.endpoint, deviceID: Self.deviceID)
        try fixture.remote.replaceVault(newMaterial, revision: 5)

        // This models an invocation carrying a previously captured snapshot
        // that enters the actor only after the next account is established.
        let completion = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: capturedEpoch, profiles: [],
            snippets: [capturedSnippet], forwarding: [], sshKeys: []
        )
        await completion.value
        #expect(puts.count == 0)
        #expect(fixture.keys.value?.vaultID == newMaterial.vaultID)
        #expect(fixture.keys.value?.revision == newMaterial.revision)
    }

    @Test("Changing accounts immediately before an upload cannot write into the new account", .timeLimit(.minutes(1)))
    func accountChangeImmediatelyBeforeUploadIsDenied() async throws {
        let putRequests = PersonalCheckRequests()
        let fixture = try PersonalCheckFixture(remoteRevision: 5, verifyAuthorization: false, uploadResponse: { request, remote, _ in
            putRequests.record()
            let response = try #require(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try remote.acknowledge(request), response)
        })
        let readsAfterGet = PersonalCheckRequests()
        let endpoint = Self.endpoint
        let tokens = fixture.tokens
        let requests = fixture.requests
        fixture.keys.onRead = {
            guard requests.count == 1 else { return }
            readsAfterGet.record()
            if readsAfterGet.count == 2 {
                SelectiveRemotePublicationLifecycle.invalidate(endpoint: endpoint)
                tokens.saveToken(String(repeating: "n", count: 43), for: endpoint)
            }
        }
        let task = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [Self.localSnippet], forwarding: [], sshKeys: []
        )
        await task.value
        #expect(readsAfterGet.count >= 2)
        #expect(putRequests.count == 0)
        #expect(fixture.keys.saveCount == 0)
    }

    @Test("A checked unchanged revision confirms Personal alongside a confirmed Team")
    func unchangedRevisionConfirmsPersonal() async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 5)
        let presentation = presentationStore()
        presentation.recordTeamReport(.init(scannedVaults: 1, synchronizedVaults: 1))
        let generation = presentation.generation
        presentation.begin(.personal)

        let result = try await check(fixture)
        switch result {
        case .unavailable, .signedOut, .setupRequired, .initialDownloadRequired:
            Issue.record("Expected a check using the existing session and key")
        case let .current(revision):
            presentation.recordPersonalSuccess(revision: revision, generation: generation)
        case .download:
            Issue.record("An unchanged server revision must not request a download")
        case .unconfirmedUpload:
            Issue.record("No outgoing changes were scheduled")
        }

        #expect(fixture.requests.count == 1)
        #expect(fixture.keys.value?.revision == 5)
        #expect(fixture.keys.saveCount == 0)
        #expect(presentation.personal.lifecycle == .synced)
        #expect(presentation.personal.appliedRevision == 5)
        #expect(presentation.personal.lastConfirmedAt != nil)
        #expect(presentation.aggregate == .synced)
    }

    @Test("An inbound check reads the stored session once before looking for the Vault key")
    func inboundCheckReadsSessionOnceBeforeLookingForKey() async throws {
        let endpoint = URL(string: "https://session-reads-\(UUID()).example.invalid")!
        let tokenStore = PersonalCheckReadOnlySession()
        let keyStore = PersonalCheckKeyStore(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: tokenStore, dataLoader: { _ in
            Issue.record("A missing Vault key must not start a network request")
            throw URLError(.badURL)
        })
        let sync = SelectiveRemotePersonalVaultAutoSync(client: client, keyStore: keyStore)

        guard case .setupRequired = try await sync.checkForChanges(endpoint: endpoint, deviceID: Self.deviceID) else {
            Issue.record("Expected the stored session to reach the Vault key check")
            return
        }
        #expect(tokenStore.reads.count == 1)
    }

    @Test("Scheduled Personal Vault upload reads the stored session once at each preflight")
    func scheduledUploadReadsSessionOnceAtEachPreflight() async {
        let endpoint = URL(string: "https://upload-session-reads-\(UUID()).example.invalid")!
        let tokenStore = PersonalCheckReadOnlySession()
        let keyStore = PersonalCheckKeyStore(nil)
        let keyReads = PersonalCheckRequests()
        keyStore.onRead = { keyReads.record() }
        let client = SelectiveRemoteCloudAPIClient(tokenStore: tokenStore, dataLoader: { _ in
            Issue.record("A missing Vault key must not start a scheduled network request")
            throw URLError(.badURL)
        })
        let sync = SelectiveRemotePersonalVaultAutoSync(client: client, keyStore: keyStore)
        let upload = await sync.schedule(
            endpoint: endpoint,
            deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: endpoint),
            profiles: [],
            snippets: [],
            forwarding: [],
            sshKeys: []
        )

        await upload.value
        #expect(keyReads.count == 2)
        #expect(tokenStore.reads.count == 2)
    }

    @Test("Session refusal during a Vault request suppresses the next background poll",
          arguments: [2, 3, 4])
    func inboundCheckRemembersLateRefusal(deniedRead: Int) async throws {
        let endpoint = URL(string: "https://session-late-\(UUID()).example.invalid")!
        let fixture = try PersonalCheckFixture(remoteRevision: 5)
        let tokenStore = PersonalCheckReadOnlySession(
            failure: .unexpectedStatus(errSecUserCanceled), firstDeniedRead: deniedRead
        )
        let client = SelectiveRemoteCloudAPIClient(tokenStore: tokenStore, dataLoader: { request in
            #expect(deniedRead > 2)
            fixture.requests.record()
            let response = try #require(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            ))
            return (fixture.remote.body, response)
        })
        let sync = SelectiveRemotePersonalVaultAutoSync(client: client, keyStore: fixture.keys)
        for attempt in 0..<2 {
            do {
                let result = try await sync.checkForChanges(endpoint: endpoint, deviceID: Self.deviceID)
                // A failed final availability check has always returned .unavailable.
                guard deniedRead == 4, attempt == 0, case .unavailable = result else {
                    Issue.record("Expected the original Keychain refusal")
                    return
                }
            } catch KeychainError.unexpectedStatus(let status) {
                #expect(status == errSecUserCanceled)
            }
            #expect(tokenStore.reads.count == deniedRead)
            #expect(fixture.requests.count == (deniedRead == 2 ? 0 : 1))
        }
    }

    @Test("An inbound check propagates Keychain refusal without treating it as a signed-out session")
    func inboundCheckPropagatesKeychainRefusal() async throws {
        let endpoint = URL(string: "https://session-refused-\(UUID()).example.invalid")!
        let tokenStore = PersonalCheckReadOnlySession(failure: .unexpectedStatus(errSecAuthFailed))
        let keyStore = PersonalCheckKeyStore(nil)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: tokenStore, dataLoader: { _ in
            Issue.record("Keychain refusal must not start a network request")
            throw URLError(.badURL)
        })
        let sync = SelectiveRemotePersonalVaultAutoSync(client: client, keyStore: keyStore)

        do {
            _ = try await sync.checkForChanges(endpoint: endpoint, deviceID: Self.deviceID)
            Issue.record("Expected the Keychain error to reach the caller")
        } catch KeychainError.unexpectedStatus(let status) {
            #expect(status == errSecAuthFailed)
        }
        #expect(tokenStore.reads.count == 1)
    }

    @Test("A lower remote revision is a conflict, never a synchronized revision")
    func lowerRevisionIsRejected() async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 4)
        do {
            _ = try await check(fixture)
            Issue.record("A server rollback must fail closed")
        } catch let error as SelectiveRemotePersonalVaultError {
            guard case let .uploadConflict(revision) = error else {
                Issue.record("Expected a revision conflict, got \(error)")
                return
            }
            #expect(revision == 4)
        }
        #expect(fixture.requests.count == 1)
        #expect(fixture.keys.value?.revision == 5)
        #expect(fixture.keys.saveCount == 0)
    }

    @Test("Missing keys, an initial download, and no session cannot confirm sync",
          arguments: [PersonalCheckPrerequisite.noKey, .initialDownload, .noSession])
    func unavailablePrerequisites(prerequisite: PersonalCheckPrerequisite) async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 5, prerequisite: prerequisite)
        let result = try await check(fixture)
        switch (prerequisite, result) {
        case (.noSession, .signedOut), (.noKey, .setupRequired), (.initialDownload, .initialDownloadRequired):
            break
        default:
            Issue.record("Expected a specific prerequisite for Personal Vault sync")
        }
        #expect(fixture.requests.count == (prerequisite == .initialDownload ? 1 : 0))
        #expect(fixture.keys.saveCount == 0)
    }

    @Test("A restored session reads the pending initial import without writing to the Vault")
    func pendingImportIsNotNewSetup() async throws {
        let requests = PersonalCheckRequests()
        let fixture = try PersonalCheckFixture(
            remoteRevision: 357, prerequisite: .initialDownload,
            uploadResponse: { request, remote, _ in
                requests.record()
                return (try remote.acknowledge(request), try #require(HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
                )))
            }
        )
        let result = try await check(fixture)
        guard case let .initialDownloadRequired(.some(download)) = result else {
            Issue.record("This Mac has the Vault key and is awaiting the first import")
            return
        }
        #expect(download.revision == 357)
        #expect(fixture.keys.value?.requiresInitialDownload == true)
        #expect(fixture.requests.count == 1)
        #expect(requests.count == 0)
        #expect(fixture.keys.saveCount == 0)

        var didReport = false
        try fixture.sync.reportInitialImport(download, deviceID: Self.deviceID) { didReport = true }
        #expect(didReport)
        fixture.tokens.saveToken(String(repeating: "n", count: 43), for: Self.endpoint)
        #expect(throws: CancellationError.self) {
            try fixture.sync.reportInitialImport(download, deviceID: Self.deviceID) {
                Issue.record("A comparison from the retired session must not reach the UI")
            }
        }
    }

    @Test("A decrypted newer download is not accepted by the read operation")
    func newerRevisionWaitsForApplication() async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 6)
        let presentation = presentationStore()
        let generation = presentation.generation
        presentation.begin(.personal)
        let result = try await check(fixture)
        guard case let .download(download) = result else {
            Issue.record("Newer content must be returned for application, not confirmation")
            return
        }
        #expect(download.revision == 6)
        #expect(download.document.records.isEmpty)
        #expect(fixture.requests.count == 1)
        #expect(fixture.keys.value?.revision == 5)
        #expect(fixture.keys.saveCount == 0)
        #expect(presentation.personal.lifecycle == .syncing)
        #expect(presentation.personal.lastConfirmedAt == nil)

        let accepted = try fixture.sync.acceptDownload(
            download, endpoint: Self.endpoint, deviceID: Self.deviceID,
            apply: {
                #expect(fixture.keys.value?.revision == 5)
                return true
            }
        )
        #expect(accepted)
        presentation.recordPersonalSuccess(revision: download.revision, generation: generation)
        #expect(fixture.keys.value?.revision == 6)
        #expect(fixture.keys.value?.documentHash == download.documentHash)
        #expect(fixture.keys.saveCount == 1)
        #expect(presentation.personal.lifecycle == .synced)
        #expect(presentation.personal.appliedRevision == 6)
    }

    @Test("Material removed while GET is in flight cannot confirm an unchanged revision")
    func changedMaterialCannotConfirm() async throws {
        let endpoint = Self.endpoint
        let deviceID = Self.deviceID
        let fixture = try PersonalCheckFixture(remoteRevision: 5, beforeResponse: { keys in
            keys.remove(endpoint: endpoint, deviceID: deviceID)
        })
        let result = try await check(fixture)
        guard case .unavailable = result else {
            Issue.record("The response no longer describes current local key material")
            return
        }
        #expect(fixture.requests.count == 1)
        #expect(fixture.keys.value == nil)
        #expect(fixture.keys.saveCount == 0)
    }

    @Test("A session reset during GET rejects its late unchanged-revision confirmation")
    func staleSessionCompletionIsDenied() async throws {
        let presentation = presentationStore()
        let generation = presentation.generation
        presentation.begin(.personal)
        let fixture = try PersonalCheckFixture(remoteRevision: 5, beforeResponse: { _ in
            await presentation.invalidateSession()
        })
        let result = try await check(fixture)
        guard case let .current(revision) = result else {
            Issue.record("The valid HTTP response should carry its checked revision")
            return
        }
        presentation.recordPersonalSuccess(revision: revision, generation: generation)
        #expect(presentation.generation != generation)
        #expect(presentation.personal.lifecycle == .unknown)
        #expect(presentation.personal.appliedRevision == nil)
        #expect(presentation.personal.lastConfirmedAt == nil)
    }

    @Test("An unchanged GET cannot confirm local changes while their PUT is pending or failed", .timeLimit(.minutes(1)))
    func unacknowledgedUploadCannotConfirm() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let failed = AsyncStream<SyncIssue>.makeStream()
        let fixture = try PersonalCheckFixture(remoteRevision: 5, uploadResponse: { request, _, _ in
            let envelope = try decodePersonalCheckFrame(request)
            #expect(envelope.baseRevision == 5)
            started.continuation.yield(())
            for await _ in release.stream { break }
            let response = try #require(HTTPURLResponse(
                url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil
            ))
            return (Data("{}".utf8), response)
        })
        let snippet = TerminalCommandTemplate(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
            profileID: Self.deviceID, title: "Unacknowledged synthetic change",
            command: "echo synthetic", category: "Synthetic", targets: [.localTerminal],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [snippet], forwarding: [], sshKeys: [],
            onFailure: { failed.continuation.yield($0) }
        )
        for await _ in started.stream { break }
        let pending = try await check(fixture)
        if case let .unconfirmedUpload(issue) = pending {
            #expect(issue == nil)
        } else {
            Issue.record("An in-flight PUT has not acknowledged the local change")
        }
        release.continuation.yield(())
        for await _ in failed.stream { break }
        let afterFailure = try await check(fixture)
        if case let .unconfirmedUpload(issue) = afterFailure {
            #expect(issue == .unknownFailure)
        } else {
            Issue.record("The same old server revision cannot erase a failed local upload")
        }
        #expect(fixture.keys.value?.revision == 5)
        #expect(fixture.keys.saveCount == 0)
        #expect(fixture.requests.count == 4)
    }

    @Test("Pending outgoing changes remain visible and retryable after an error")
    func pendingPresentationRetainsLocalChanges() {
        let presentation = presentationStore()
        presentation.recordPersonalSuccess(revision: 5)
        presentation.recordPersonalPending()
        #expect(presentation.personal.lifecycle == .pending)
        #expect(presentation.personal.pendingLocalChanges == true)
        presentation.recordPersonalFailure(.unknownFailure)
        #expect(presentation.personal.lifecycle == .error)
        #expect(presentation.personal.pendingLocalChanges == true)
        presentation.recordPersonalPending()
        #expect(presentation.personal.lifecycle == .pending)
        #expect(presentation.personal.issue == nil)
        #expect(presentation.personal.pendingLocalChanges == true)
    }

    @Test("A scheduled unchanged local snapshot releases its pending confirmation", .timeLimit(.minutes(1)))
    func unchangedOutgoingSnapshotConfirms() async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 5)
        await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [], forwarding: [], sshKeys: []
        )
        let pending = try await check(fixture)
        guard case .unconfirmedUpload = pending else {
            Issue.record("A queued snapshot must be checked before confirmation")
            return
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if case let .current(revision) = try await check(fixture) {
                #expect(revision == 5)
                #expect(fixture.keys.saveCount == 0)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("An unchanged outgoing snapshot must not remain pending forever")
    }

    @Test("A missing server write capability keeps local changes pending until a confirmed retry", .timeLimit(.minutes(1)))
    func serverWriteCapabilityRecovers() async throws {
        let enabled = PersonalCheckRequests()
        let puts = PersonalCheckRequests()
        let fixture = try PersonalCheckFixture(remoteRevision: 5, supportsWrites: { enabled.count > 0 },
                                               uploadResponse: { request, remote, _ in
            puts.record()
            return (try remote.acknowledge(request), try #require(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            )))
        })
        func send() async {
            await fixture.sync.schedule(
                endpoint: Self.endpoint, deviceID: Self.deviceID,
                expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint),
                profiles: [], snippets: [Self.localSnippet], forwarding: [], sshKeys: []
            ).value
        }
        await send()
        #expect(puts.count == 0)
        #expect(fixture.keys.value?.revision == 5)
        guard case let .unconfirmedUpload(issue) = try await check(fixture) else {
            Issue.record("Equal revisions must not acknowledge unsent changes")
            return
        }
        #expect(issue?.message(english: true)?.contains("Cloud server") == true)
        #expect(issue?.message(english: false)?.contains("Сервер Cloud") == true)
        enabled.record()
        await send()
        #expect(puts.count == 1)
        guard case let .current(revision) = try await check(fixture) else {
            Issue.record("The acknowledged retry should clear the write warning")
            return
        }
        #expect(revision == 6)
        #expect(fixture.keys.value?.revision == revision)
    }

    @Test("An acknowledged PUT releases only its own pending local snapshot", .timeLimit(.minutes(1)))
    func successfulUploadAllowsConfirmation() async throws {
        let uploaded = AsyncStream<Void>.makeStream()
        let fixture = try PersonalCheckFixture(remoteRevision: 5, uploadResponse: { request, remote, _ in
            let body = try remote.acknowledge(request)
            uploaded.continuation.yield(())
            let response = try #require(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            ))
            return (body, response)
        })
        await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [Self.localSnippet], forwarding: [], sshKeys: []
        )
        for await _ in uploaded.stream { break }
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if case let .current(revision) = try await check(fixture) {
                #expect(revision == 6)
                #expect(fixture.keys.value?.revision == 6)
                #expect(fixture.keys.saveCount == 1)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("A successful current PUT must release confirmation")
    }

    @Test("A late successful PUT cannot release a newer pending upload", .timeLimit(.minutes(1)))
    func supersededUploadCannotClearPending() async throws {
        let started = AsyncStream<Void>.makeStream()
        let releaseFirst = PersonalCheckGate()
        let releaseSecond = PersonalCheckGate()
        let failed = AsyncStream<SyncIssue>.makeStream()
        let uploads = PersonalCheckRequests()
        let fixture = try PersonalCheckFixture(remoteRevision: 5, uploadResponse: { request, remote, _ in
            uploads.record()
            let first = uploads.count == 1
            started.continuation.yield(())
            if first {
                await releaseFirst.wait()
                let body = try remote.acknowledge(request)
                return (body, try #require(HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
                )))
            }
            await releaseSecond.wait()
            return (Data("{}".utf8), try #require(HTTPURLResponse(
                url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil
            )))
        })
        var events = started.stream.makeAsyncIterator()
        let firstCompletion = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [Self.localSnippet], forwarding: [], sshKeys: []
        )
        _ = await events.next()
        await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [Self.localSnippet], forwarding: [], sshKeys: [],
            onFailure: { failed.continuation.yield($0) }
        )
        _ = await events.next()
        await releaseFirst.open()
        await firstCompletion.value
        #expect(fixture.keys.value?.revision == 5)
        let pending = try await check(fixture)
        if case let .unconfirmedUpload(issue) = pending { #expect(issue == nil) }
        else { Issue.record("A superseded PUT must not confirm the newer local snapshot") }
        await releaseSecond.open()
        for await _ in failed.stream { break }
        let failure = try await check(fixture)
        if case let .unconfirmedUpload(issue) = failure { #expect(issue == .unknownFailure) }
        else { Issue.record("The newer failed PUT must remain unconfirmed") }
    }

    @Test("A late PUT cannot overwrite newer key material in the same session", .timeLimit(.minutes(1)))
    func lateUploadPreservesNewerMaterial() async throws {
        let endpoint = Self.endpoint
        let deviceID = Self.deviceID
        let fixture = try PersonalCheckFixture(remoteRevision: 5, uploadResponse: { request, remote, keys in
            let responseBody = try remote.acknowledge(request)
            var newer = try #require(keys.value)
            newer.revision = 9
            newer.documentHash = Data(repeating: 0x99, count: 32)
            keys.save(newer, endpoint: endpoint, deviceID: deviceID)
            return (responseBody, try #require(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            )))
        })
        let completion = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [Self.localSnippet], forwarding: [], sshKeys: []
        )
        await completion.value
        #expect(fixture.keys.value?.revision == 9)
        #expect(fixture.keys.value?.documentHash == Data(repeating: 0x99, count: 32))
        #expect(fixture.keys.saveCount == 1)
    }

    @Test("A download rejected by the current UI generation is not acknowledged")
    func rejectedApplicationDoesNotAcknowledge() async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 6)
        guard case let .download(download) = try await check(fixture) else {
            Issue.record("Expected a newer remote document")
            return
        }
        var generation = UUID()
        let expectedGeneration = generation
        let completion = Task { @MainActor in
            try fixture.sync.acceptDownload(
                download, endpoint: Self.endpoint, deviceID: Self.deviceID,
                apply: { generation == expectedGeneration }
            )
        }
        generation = UUID()
        #expect(try await completion.value == false)
        #expect(fixture.keys.value?.revision == 5)
        #expect(fixture.keys.saveCount == 0)
    }

    @Test("A partial local persistence failure cannot acknowledge a downloaded revision")
    func failedApplicationDoesNotAcknowledge() async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 6)
        guard case let .download(download) = try await check(fixture) else {
            Issue.record("Expected a newer remote document")
            return
        }
        var persistedParts = 0
        do {
            _ = try fixture.sync.acceptDownload(
                download, endpoint: Self.endpoint, deviceID: Self.deviceID,
                apply: {
                    persistedParts += 1
                    throw PersonalCheckApplyFailure.persistence
                }
            )
            Issue.record("A partial application must fail")
        } catch PersonalCheckApplyFailure.persistence { }
        #expect(persistedParts == 1)
        #expect(fixture.keys.value?.revision == 5)
        #expect(fixture.keys.saveCount == 0)
        guard case .download = try await check(fixture) else {
            Issue.record("The unapplied revision must remain available for retry")
            return
        }
    }

    @Test("Unconfirmed uploads stay with their Vault and session", .timeLimit(.minutes(1)),
          arguments: [PersonalCheckScopeChange.newSessionAndVault, .sameVaultNewSession, .sameSessionNewMaterial])
    func unconfirmedUploadScope(change: PersonalCheckScopeChange) async throws {
        let fixture = try PersonalCheckFixture(remoteRevision: 5, uploadResponse: { request, _, _ in
            (Data("{}".utf8), try #require(HTTPURLResponse(
                url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil
            )))
        })
        let failedUpload = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint), profiles: [],
            snippets: [Self.localSnippet], forwarding: [], sshKeys: []
        )
        await failedUpload.value
        let original = try #require(fixture.keys.value)
        let switchesVault = change != .sameVaultNewSession
        if switchesVault {
            let next = try SelectiveRemotePersonalVaultKeyMaterial(
                vaultID: UUID(uuidString: "88888888-8888-4888-8888-888888888888")!,
                vaultKey: Data(repeating: 0x55, count: 32), wrappedKey: original.wrappedKey,
                revision: 5, documentHash: original.documentHash
            )
            fixture.keys.save(next, endpoint: Self.endpoint, deviceID: Self.deviceID)
            try fixture.remote.replaceVault(next, revision: 6)
        }
        if change != .sameSessionNewMaterial {
            SelectiveRemotePublicationLifecycle.invalidate(endpoint: Self.endpoint)
        }
        let result = try await check(fixture)
        if change == .newSessionAndVault {
            guard case let .download(download) = result else {
                Issue.record("A former account's failed upload must not block the new Vault")
                return
            }
            #expect(download.revision == 6)
            #expect(download.document.records.isEmpty)
            #expect(fixture.keys.value?.revision == 5)
            #expect(fixture.keys.saveCount == 1)
            fixture.keys.save(original, endpoint: Self.endpoint, deviceID: Self.deviceID)
            try fixture.remote.replaceVault(original, revision: 5)
            SelectiveRemotePublicationLifecycle.invalidate(endpoint: Self.endpoint)
            guard case .unconfirmedUpload = try await check(fixture) else {
                Issue.record("Changing accounts must not acknowledge the former Vault's unsent work")
                return
            }
        } else {
            guard case .unconfirmedUpload = result else {
                Issue.record("Unsent work for the same Vault or current session must stay unconfirmed")
                return
            }
            #expect(fixture.keys.value?.revision == 5)
        }
    }

    @Test("Mac and Cloud edits converge after a reconnect with a verified device revision",
          arguments: [false, true])
    func bidirectionalConvergence(recovering: Bool) async throws {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        var local = Self.localSnippet
        var cloud = TerminalCommandTemplate(
            id: UUID(), profileID: Self.deviceID, title: "Original Cloud record", command: "echo original",
            category: "Synthetic", targets: [.localTerminal], updatedAt: timestamp
        )
        let base = try Self.export([local, cloud], at: timestamp)
        local.command = "echo Mac edit"
        let previousCloud = cloud
        cloud.command = "echo browser edit"
        let latest = try Self.export([Self.localSnippet, cloud], at: timestamp.addingTimeInterval(100))
        let puts = PersonalCheckRequests()
        let history = PersonalCheckRequests()
        let fixture = try PersonalCheckFixture(
            remoteRevision: 6, prerequisite: recovering ? .initialDownload : .available,
            baseDocument: base, remoteDocument: latest, historyRequests: history,
            uploadResponse: { request, remote, _ in
                puts.record()
                return (try remote.acknowledge(request), try #require(HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
                )))
            }
        )
        let upload = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint),
            profiles: [], snippets: [local, previousCloud], forwarding: [], sshKeys: [],
            legacyAppliedRevision: recovering ? 5 : nil
        )
        await upload.value
        #expect(history.count == 1)
        #expect(puts.count == 1)
        guard case let .download(download) = try await check(fixture) else {
            Issue.record("The combined revision must be downloaded back to the Mac")
            return
        }
        #expect(download.revision == 7)
        let snapshot = try SelectiveRemotePersonalVaultImporter.decode(download.document)
        #expect(Set(snapshot.snippets.map(\.command)) == ["echo Mac edit", "echo browser edit"])
        #expect(download.document.records.first { $0.id == cloud.id } == latest.records.first { $0.id == cloud.id })
    }

    @Test("Personal Vault rechecks a browser edit without replacing it or sending an echo")
    func cloudOnlyChangeDoesNotUpload() async throws {
        let previous = Self.localSnippet
        var browserEdit = previous
        browserEdit.command = "echo changed in browser"
        let now = Date()
        let fixture = try PersonalCheckFixture(
            remoteRevision: 6, baseDocument: Self.export([previous], at: now),
            remoteDocument: Self.export([browserEdit], at: now)
        )
        let update = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint),
            profiles: [], snippets: [previous], forwarding: [], sshKeys: []
        )
        await update.value
        guard case let .download(download) = try await check(fixture) else {
            Issue.record("Expected a browser edit to be received by the Mac")
            return
        }
        #expect(try SelectiveRemotePersonalVaultImporter.decode(download.document).snippets == [browserEdit])
        #expect(try fixture.sync.acceptDownload(
            download, endpoint: Self.endpoint, deviceID: Self.deviceID, apply: { true }
        ))
        let unchanged = await fixture.sync.schedule(
            endpoint: Self.endpoint, deviceID: Self.deviceID,
            expectedSessionEpoch: SelectiveRemotePublicationLifecycle.epoch(endpoint: Self.endpoint),
            profiles: [], snippets: [browserEdit], forwarding: [], sshKeys: []
        )
        await unchanged.value
        guard case .current(revision: 6) = try await check(fixture) else {
            Issue.record("The downloaded document must not create another revision")
            return
        }
    }

    private static func export(_ snippets: [TerminalCommandTemplate], at date: Date) throws
        -> SelectiveRemoteVaultDocument {
        try SelectiveRemotePersonalVaultExporter.makeExport(
            profiles: [], credentials: [], snippets: snippets, forwarding: [],
            deviceID: deviceID, now: date
        ).document
    }

    private static let endpoint = URL(string: "https://personal-check.example.invalid")!
    private static let deviceID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private static var localSnippet: TerminalCommandTemplate {
        .init(id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
              profileID: deviceID, title: "Synthetic local change", command: "echo synthetic",
              category: "Synthetic", targets: [.localTerminal],
              updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func presentationStore() -> SyncPresentationStore {
        let store = SyncPresentationStore()
        store.setAccount(endpoint: Self.endpoint.absoluteString, deviceID: Self.deviceID.uuidString)
        return store
    }

    private func check(_ fixture: PersonalCheckFixture) async throws
        -> SelectiveRemotePersonalVaultAutoSync.CheckResult {
        try await fixture.sync.checkForChanges(
            endpoint: Self.endpoint, deviceID: Self.deviceID
        )
    }
}

enum PersonalCheckPrerequisite: Sendable {
    case available, noKey, initialDownload, noSession
}

private enum PersonalCheckApplyFailure: Error { case persistence }
enum PersonalCheckScopeChange: Sendable {
    case newSessionAndVault, sameVaultNewSession, sameSessionNewMaterial
}

private struct PersonalCheckFixture {
    let sync: SelectiveRemotePersonalVaultAutoSync
    let keys: PersonalCheckKeyStore
    let requests: PersonalCheckRequests
    let remote: PersonalCheckRemote
    let tokens: SelectiveRemoteCloudMemoryTokenStore

    init(remoteRevision: Int, verifyAuthorization: Bool = true,
         prerequisite: PersonalCheckPrerequisite = .available,
         baseDocument: SelectiveRemoteVaultDocument? = nil,
         remoteDocument: SelectiveRemoteVaultDocument? = nil,
         historyRequests: PersonalCheckRequests = PersonalCheckRequests(),
         supportsWrites: @escaping @Sendable () -> Bool = { true },
         beforeResponse: (@Sendable (PersonalCheckKeyStore) async -> Void)? = nil,
         uploadResponse: (@Sendable (URLRequest, PersonalCheckRemote, PersonalCheckKeyStore) async throws -> (Data, URLResponse))? = nil) throws {
        let endpoint = URL(string: "https://personal-check.example.invalid")!
        let vaultID = UUID(uuidString: "77777777-7777-4777-8777-777777777777")!
        let key = Data(repeating: 0x11, count: 32)
        let wrapped = try SelectiveRemotePersonalVaultWrappedKey(
            salt: Data(repeating: 0x22, count: 16), value: Data(repeating: 0x33, count: 40)
        )
        let document = try baseDocument ?? SelectiveRemoteVaultDocument(records: [])
        let requiresInitialDownload = prerequisite == .initialDownload
        let material = try SelectiveRemotePersonalVaultKeyMaterial(
            vaultID: vaultID, vaultKey: key, wrappedKey: wrapped, revision: requiresInitialDownload ? max(remoteRevision, 5) : 5,
            documentHash: Data(SHA256.hash(data: try document.encoded())),
            requiresInitialDownload: prerequisite == .initialDownload
        )
        let keys = PersonalCheckKeyStore(prerequisite == .noKey ? nil : material)
        let requests = PersonalCheckRequests()
        let tokens = SelectiveRemoteCloudMemoryTokenStore()
        if prerequisite != .noSession { tokens.saveToken(String(repeating: "t", count: 43), for: endpoint) }
        func frame(_ document: SelectiveRemoteVaultDocument, revision: Int) throws -> Data {
            let envelope = try SelectiveRemotePersonalVaultCrypto.reseal(
                document, vaultKey: key, wrappedKey: wrapped, baseRevision: revision - 1,
                nonce: Data(repeating: UInt8(truncatingIfNeeded: revision), count: 12)
            )
            return try JSONSerialization.data(withJSONObject: [
                "id": vaultID.canonicalCloudString,
                "revision": revision,
                "envelopeVersion": 1,
                "wrappedKey": ["algorithm": wrapped.algorithm, "iterations": wrapped.iterations,
                               "salt": wrapped.salt, "value": wrapped.value],
                "ciphertext": envelope.ciphertext,
                "nonce": envelope.nonce,
                "authTag": envelope.authTag,
                "contentHash": envelope.contentHash,
                "updatedAt": "2026-10-09T00:00:00.000Z"
            ])
        }
        let history = try frame(document, revision: 5)
        let body = try frame(remoteDocument ?? document, revision: remoteRevision)
        let remote = PersonalCheckRemote(body: body)
        let client = SelectiveRemoteCloudAPIClient(tokenStore: tokens, dataLoader: { request in
            if request.url?.path == "/v1/meta" {
                let headers = supportsWrites() ? ["X-Selective-V1-Write-Fence": "1"] : [:]
                return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!)
            }
            if request.url?.path == "/v1/vault/revisions/5" {
                historyRequests.record()
                #expect(request.url?.query == (requiresInitialDownload ? "thisDevice=1" : nil))
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(String(repeating: "t", count: 43))")
                return (history, try #require(HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
                )))
            }
            requests.record()
            #expect(request.url?.path == "/v1/vault")
            if verifyAuthorization {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(String(repeating: "t", count: 43))")
            }
            if request.httpMethod == "PUT", let uploadResponse {
                return try await uploadResponse(request, remote, keys)
            }
            #expect(request.httpMethod == "GET")
            await beforeResponse?(keys)
            let response = try #require(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ))
            return (remote.body, response)
        }, checkLocalPersonalVaultWrite: {})
        self.keys = keys
        self.requests = requests
        self.remote = remote
        self.tokens = tokens
        self.sync = SelectiveRemotePersonalVaultAutoSync(client: client, keyStore: keys)
    }
}

private struct PersonalCheckWireFrame: Decodable {
    let protocolName: String
    let envelope: SelectiveRemotePersonalVaultEnvelope
    enum CodingKeys: String, CodingKey { case protocolName = "protocol", envelope }
}

private func decodePersonalCheckFrame(_ request: URLRequest) throws -> SelectiveRemotePersonalVaultEnvelope {
    #expect(request.value(forHTTPHeaderField: "X-Selective-V1-Write-Fence") == "1")
    let frame = try JSONDecoder().decode(PersonalCheckWireFrame.self, from: #require(request.httpBody))
    #expect(frame.protocolName == "framed-v1")
    return frame.envelope
}

private final class PersonalCheckRemote: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data
    init(body: Data) { stored = body }
    var body: Data { lock.withLock { stored } }
    func replaceVault(_ material: SelectiveRemotePersonalVaultKeyMaterial, revision: Int) throws {
        let envelope = try SelectiveRemotePersonalVaultCrypto.reseal(
            SelectiveRemoteVaultDocument(records: []), vaultKey: material.vaultKey,
            wrappedKey: material.wrappedKey, baseRevision: revision - 1,
            nonce: Data(repeating: 0x66, count: 12)
        )
        var next = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(envelope)
        ) as? [String: Any])
        next.removeValue(forKey: "baseRevision")
        next["id"] = material.vaultID.canonicalCloudString
        next["revision"] = revision
        next["updatedAt"] = "2026-10-09T00:00:02.000Z"
        let body = try JSONSerialization.data(withJSONObject: next)
        lock.withLock { stored = body }
    }
    func acknowledge(_ request: URLRequest) throws -> Data {
        try lock.withLock {
            let envelope = try decodePersonalCheckFrame(request)
            let old = try #require(JSONSerialization.jsonObject(with: stored) as? [String: Any])
            #expect(old["revision"] as? Int == envelope.baseRevision)
            var next = try #require(JSONSerialization.jsonObject(
                with: JSONEncoder().encode(envelope)
            ) as? [String: Any])
            next.removeValue(forKey: "baseRevision")
            next["id"] = old["id"]
            next["revision"] = envelope.baseRevision + 1
            next["updatedAt"] = "2026-10-09T00:00:01.000Z"
            stored = try JSONSerialization.data(withJSONObject: next)
            return try JSONSerialization.data(withJSONObject: [
                "conflict": false, "revision": envelope.baseRevision + 1
            ])
        }
    }
}

// Model a transport response that can arrive even after its task was cancelled.
private actor PersonalCheckGate {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

private final class PersonalCheckKeyStore: SelectiveRemotePersonalVaultKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SelectiveRemotePersonalVaultKeyMaterial?
    private var saves = 0
    init(_ material: SelectiveRemotePersonalVaultKeyMaterial?) { stored = material }
    var value: SelectiveRemotePersonalVaultKeyMaterial? { lock.withLock { stored } }
    var saveCount: Int { lock.withLock { saves } }
    var onRead: (@Sendable () -> Void)?
    func material(endpoint: URL, deviceID: UUID) -> SelectiveRemotePersonalVaultKeyMaterial? {
        onRead?()
        return value
    }
    func save(_ material: SelectiveRemotePersonalVaultKeyMaterial, endpoint: URL, deviceID: UUID) {
        lock.withLock { stored = material; saves += 1 }
    }
    func remove(endpoint: URL, deviceID: UUID) { lock.withLock { stored = nil } }
}

private final class PersonalCheckRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0
    var count: Int { lock.withLock { requests } }
    func record() { lock.withLock { requests += 1 } }
}

private struct PersonalCheckReadOnlySession: SelectiveRemoteCloudTokenStore {
    let reads = PersonalCheckRequests()
    var failure: KeychainError? = nil
    var firstDeniedRead = 1

    func token(for endpoint: URL) throws -> String? {
        reads.record()
        if let failure, reads.count >= firstDeniedRead { throw failure }
        return String(repeating: "t", count: 43)
    }

    func saveToken(_ token: String, for endpoint: URL) {
        Issue.record("An inbound check must not save a session")
    }

    func removeToken(for endpoint: URL) {
        Issue.record("An inbound check must not remove a session")
    }
}
