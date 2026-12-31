import AppKit
import Foundation
import Testing
@testable import SelectiveRemote

@Test("Smart Reconnect использует ограниченный backoff из трёх попыток")
func smartReconnectUsesBoundedBackoff() {
    #expect(SmartReconnectPolicy.maximumAttempts == 3)
    let base = Date(timeIntervalSince1970: 1_000)
    #expect(SmartReconnectPolicy.nextAttemptDate(for: 1, now: base) == base.addingTimeInterval(1))
    #expect(SmartReconnectPolicy.nextAttemptDate(for: 2, now: base) == base.addingTimeInterval(3))
    #expect(SmartReconnectPolicy.nextAttemptDate(for: 3, now: base) == base.addingTimeInterval(7))
}

@Test("Smart Reconnect повторяет SSH только при подтверждённой transport-ошибке")
func smartReconnectClassifiesSSHTransportFailures() {
    #expect(
        SmartReconnectClassifier.shouldRetrySSH(
            exitCode: 255,
            output: "client_loop: send disconnect: Broken pipe"
        )
    )
    #expect(
        SmartReconnectClassifier.shouldRetrySSH(
            exitCode: 255,
            output: "ssh: connect to host server port 22: Network is unreachable"
        )
    )
    #expect(
        !SmartReconnectClassifier.shouldRetrySSH(
            exitCode: 255,
            output: "Permission denied (publickey,password)."
        )
    )
    #expect(
        !SmartReconnectClassifier.shouldRetrySSH(
            exitCode: 0,
            output: "Connection closed by remote host"
        )
    )
}

@Test("Smart Reconnect не зацикливает RDP authentication failure")
func smartReconnectClassifiesRDPTransportFailures() {
    #expect(
        SmartReconnectClassifier.shouldRetryRDP(
            status: 1,
            log: "ERRCONNECT_CONNECT_TRANSPORT_FAILED"
        )
    )
    #expect(
        !SmartReconnectClassifier.shouldRetryRDP(
            status: 1,
            log: "ERRCONNECT_LOGON_FAILURE Logon failed"
        )
    )
}

@Test("RDP DNS-ошибка получает понятное сообщение и сохраняет технический код")
func rdpDNSFailurePresentation() {
    let failure = RDPFailureClassifier.presentation(
        status: 1,
        log: "ERRCONNECT_DNS_NAME_NOT_FOUND [0x00020005]"
    )

    #expect(failure.kind == .dns)
    #expect(!failure.retryable)
    #expect(failure.technicalCode == "ERRCONNECT_DNS_NAME_NOT_FOUND")
    #expect(failure.message.contains("Проверьте hostname, DNS и подключение к VPN") ||
            failure.message.contains("Check the hostname, DNS, and VPN connection"))
    #expect(failure.message.contains("ERRCONNECT_DNS_NAME_NOT_FOUND"))
}

@Test("RDP transport failure остаётся retryable, а authentication failure — нет")
func rdpFailureClassifierPreservesReconnectPolicy() {
    #expect(
        RDPFailureClassifier.presentation(
            status: 1,
            log: "ERRCONNECT_CONNECT_TRANSPORT_FAILED"
        ).retryable
    )
    #expect(
        !RDPFailureClassifier.presentation(
            status: 1,
            log: "ERRCONNECT_LOGON_FAILURE Logon failed"
        ).retryable
    )
}

@Test("Cancel после ошибки подключения до GDI сохраняет исходную диагностику без повтора")
func rdpConnectFailureBeforeCancel() {
    let log = """
    [com.freerdp.core] ERRCONNECT_CONNECT_FAILED [0x00020006]
    [com.freerdp.core] ERRCONNECT_CONNECT_CANCELLED [0x0002000B]
    """
    let result = RDPFailureClassifier.presentation(status: 141, log: log)
    #expect(result.technicalCode == "ERRCONNECT_CONNECT_FAILED")
    #expect(result.message.contains("ERRCONNECT_CONNECT_FAILED"))
    #expect(result.message.contains("Не удалось подключиться к RDP-серверу") ||
            result.message.contains("Could not connect to the RDP server"))
    #expect(result.kind == .cancelled)
    #expect(!SmartReconnectClassifier.shouldRetryRDP(status: 141, log: log))
    #expect(!SessionTerminationClassifier.isExpected(
        status: 141, terminationReason: .exit, log: log, disconnectRequested: false
    ))
}

@Test("A pre-desktop socket failure offers a local network check, including after Cancel")
func rdpConnectFailureLocalNetworkGuidance() {
    let code = "ERRCONNECT_CONNECT_FAILED"
    let failure = "[freerdp_tcp_default_connect]: Couldn't get socket ip address\n" + code
    for log in [failure, failure + "\nERRCONNECT_CONNECT_CANCELLED"] {
        let result = RDPFailureClassifier.presentation(status: 141, log: log)
        #expect(result.technicalCode == code)
        #expect(!result.retryable)
        #expect(result.message.contains("Local Network") || result.message.contains("Локальная сеть"))
        #expect(!result.message.contains("3389"))
    }
    for log in ["[INFO][com.freerdp.gdi] Local framebuffer format\n" + failure, "ERRCONNECT_CONNECT_CANCELLED", "ERRCONNECT_LOGON_FAILURE"] {
        let result = RDPFailureClassifier.presentation(status: 141, log: log)
        #expect(!result.message.contains("Local Network") && !result.message.contains("Локальная сеть"))
    }
    let refused = RDPFailureClassifier.presentation(status: 141, log: "connection refused")
    #expect(refused.kind == .refused && refused.retryable)
    #expect(!refused.message.contains("3389"))
}

@Test("Before the RDP desktop, explain how to retry after granting local access")
func rdpConnectFailureLocalNetworkRecovery() {
    LocalizationTestLanguageLock.acquire()
    defer { LocalizationTestLanguageLock.release() }
    let key = "SelectiveRemote.applicationLanguage.v1"
    let previous = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(previous, forKey: key) }

    let failure = "ERRCONNECT_CONNECT_FAILED"
    for (language, network, retry) in [
        ("english", "Local Network", "After granting access, connect again"),
        ("russian", "Локальная сеть", "После разрешения доступа повторите подключение")
    ] {
        UserDefaults.standard.set(language, forKey: key)
        let result = RDPFailureClassifier.presentation(status: 141, log: failure + "\nERRCONNECT_CONNECT_CANCELLED")
        #expect(result.message.contains(network))
        #expect(result.message.contains(retry))
        #expect(result.offersLocalNetworkSettings)
        #expect(result.technicalCode == failure)
        #expect(!result.retryable)
        #expect(!result.message.contains("~/Applications"))
        let auth = RDPFailureClassifier.presentation(status: 1, log: "ERRCONNECT_LOGON_FAILURE")
        #expect(!auth.message.contains(network))
        #expect(!auth.message.contains(retry))
    }
}

@Test("Offer macOS settings only for the original connection error before the desktop")
func rdpConnectFailureSettingsBoundaries() {
    let failed = "ERRCONNECT_CONNECT_FAILED [0x00020006]"
    let cancelled = "ERRCONNECT_CONNECT_CANCELLED"
    let desktop = "[INFO][com.freerdp.gdi] Local framebuffer format"
    for log in [failed, failed + "\n" + cancelled] {
        let alert = AppErrorPresentation.session(log: log, status: 141)
        #expect(alert.offersLocalNetworkSettings)
        #expect(alert.message.contains("ERRCONNECT_CONNECT_FAILED"))
        #expect(!AppErrorPresentation.text(alert.message).offersLocalNetworkSettings)
    }
    for log in [
        "", cancelled, cancelled + "\n" + failed, desktop + "\n" + failed,
        SessionLogClassifier.windowReadyMarker + "\n" + failed,
        "ERRCONNECT_GATEWAY_FAILED\n" + failed,
        "connection refused\n" + failed, "ERRCONNECT_LOGON_FAILURE\n" + failed,
        "ERRCONNECT_TLS_CONNECT_FAILED\n" + failed, "ERRCONNECT_CONNECT_TRANSPORT_FAILED",
        "ERRCONNECT_CONNECT_FAILED\nConnection aborted by user"
    ] {
        #expect(!AppErrorPresentation.session(log: log, status: 141).offersLocalNetworkSettings)
    }
    #expect(!AppErrorPresentation.session(log: failed, status: SIGTERM).offersLocalNetworkSettings)
    let crash = "[SelectiveRemote Privacy] requesting microphone\n__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__"
    #expect(!AppErrorPresentation.session(log: failed + "\n" + crash, status: 6).offersLocalNetworkSettings)
    #expect(!AppErrorPresentation.display(.topologyChangedShort).offersLocalNetworkSettings)
}

@Test("The RDP settings action waits for its own sheet and runs once")
@MainActor
func rdpConnectFailureSettingsAfterDismissal() async throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 240, height: 120)
    let owner = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
    let alert = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
    owner.beginSheet(alert, completionHandler: nil)
    defer { if owner.attachedSheet === alert { owner.endSheet(alert) } }
    try #require(owner.attachedSheet === alert)
    var calls = 0
    RDPSystemSettings.afterDismissal(of: alert) {
        #expect(owner.attachedSheet == nil)
        calls += 1
    }
    await Task.yield()
    NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: alert)
    await Task.yield()
    #expect(calls == 0)
    owner.endSheet(alert)
    for _ in 0..<100 where calls == 0 {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(calls == 1)
}

@Test("RDP timeout and transport errors refer to the profile port in both languages", arguments: [
    ("connection timed out", RDPFailureKind.timeout),
    ("ERRCONNECT_CONNECT_TRANSPORT_FAILED", RDPFailureKind.transport)
])
func rdpProfilePortGuidance(log: String, expected: RDPFailureKind) {
    LocalizationTestLanguageLock.acquire()
    defer { LocalizationTestLanguageLock.release() }
    let key = "SelectiveRemote.applicationLanguage.v1"
    let previous = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(previous, forKey: key) }

    for (language, hint) in [("russian", "порт, указанный в профиле"), ("english", "port in your profile")] {
        UserDefaults.standard.set(language, forKey: key)
        let result = RDPFailureClassifier.presentation(status: 1, log: log)
        #expect(result.kind == expected && result.retryable)
        #expect(result.message.contains(hint))
        #expect(!result.message.contains("3389"))
    }
}

@Test("Обычная отмена RDP и отмена после запуска рабочего стола остаются отменой")
func rdpConnectFailureCancelBoundaries() {
    // Equality includes localized text. Keep both snapshots in one language.
    LocalizationTestLanguageLock.acquire()
    defer { LocalizationTestLanguageLock.release() }
    let cancel = "ERRCONNECT_CONNECT_CANCELLED [0x0002000B]"
    let failed = "ERRCONNECT_CONNECT_FAILED [0x00020006]"
    let desktop = "[INFO][com.freerdp.gdi] Local framebuffer format"
    let ordinaryCancel = RDPFailureClassifier.presentation(status: 141, log: cancel)
    #expect(ordinaryCancel.technicalCode == "ERRCONNECT_CONNECT_CANCELLED")
    for log in ["Connection aborted by user", "\(cancel)\n\(failed)", "\(failed)\n\(desktop)\n\(cancel)"] {
        #expect(RDPFailureClassifier.presentation(status: 141, log: log) == ordinaryCancel)
    }
}

@Test("Только смена monitor topology запускает controlled Smart Reconnect")
func rdpControlledInterruptionPolicy() {
    #expect(RDPSessionInterruption.monitorTopologyChanged.shouldAttemptSmartReconnect)
    #expect(!RDPSessionInterruption.userRequested.shouldAttemptSmartReconnect)
    #expect(!RDPSessionInterruption.sleep.shouldAttemptSmartReconnect)
}

@Test("Smart Reconnect progress показывает номер попытки и countdown")
func smartReconnectProgressFormatsRuntimeState() {
    let now = Date(timeIntervalSince1970: 2_000)
    let progress = SmartReconnectProgress(
        attempt: 2,
        maximumAttempts: 3,
        nextAttemptAt: now.addingTimeInterval(4),
        reason: "Network drop"
    )
    #expect(progress.attemptLabel == "Попытка 2/3" || progress.attemptLabel == "Attempt 2/3")
    #expect(progress.countdownText(now: now) == "Следующая попытка через 4 с" ||
            progress.countdownText(now: now) == "Next attempt in 4 sec")
}

@Test("Phase 4 подключён к Terminal, Forwarding и RDP без отдельного session manager")
func smartReconnectIntegrationContract() throws {
    let projectRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let appModel = try String(
        contentsOf: projectRoot.appendingPathComponent("Sources/SelectiveRemote/AppModel.swift"),
        encoding: .utf8
    )
    let terminal = try String(
        contentsOf: projectRoot.appendingPathComponent("Sources/SelectiveRemote/EmbeddedTerminalView.swift"),
        encoding: .utf8
    )
    let pty = try String(
        contentsOf: projectRoot.appendingPathComponent("Sources/SelectiveRemote/PTYSession.swift"),
        encoding: .utf8
    )
    let forwarding = try String(
        contentsOf: projectRoot.appendingPathComponent("Sources/SelectiveRemote/ForwardingManager.swift"),
        encoding: .utf8
    )
    let contentView = try String(
        contentsOf: projectRoot.appendingPathComponent("Sources/SelectiveRemote/ContentView.swift"),
        encoding: .utf8
    )

    #expect(appModel.contains("scheduleTerminalSmartReconnect"))
    #expect(appModel.contains("scheduleSSHTunnelSmartReconnect"))
    #expect(appModel.contains("scheduleRDPSmartReconnect"))
    #expect(appModel.contains("workspaceWillSleep"))
    #expect(appModel.contains("workspaceDidWake"))
    #expect(appModel.contains("sshProfileRequiresUserPresenceForReconnect"))
    #expect(appModel.contains("sshTunnelReconnectSummaries"))
    #expect(appModel.contains("interruption: .monitorTopologyChanged"))
    #expect(appModel.contains("interruption.shouldAttemptSmartReconnect"))
    if let removed = appModel.range(of: "managedSessions.removeValue(forKey: profileID)"),
       let reconnect = appModel.range(of: "if interruption.shouldAttemptSmartReconnect") {
        #expect(removed.lowerBound < reconnect.lowerBound)
    } else {
        Issue.record("Controlled RDP reconnect must start only after the old process is removed")
    }
    #expect(pty.contains("lastTerminationWasRequested"))
    #expect(terminal.contains("Smart Reconnect"))
    #expect(forwarding.contains("Smart Reconnect"))
    #expect(!contentView.contains("Button(\"Забыть недоступные\")"))
    #expect(!contentView.contains("Недоступные мониторы временно пропущены"))
    #expect(!appModel.contains("SmartReconnectSessionManager"))
}
