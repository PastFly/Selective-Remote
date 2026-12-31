import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Windows graphics disconnect and subsequent RDP events")
struct RDPGraphicsFailureTests {
    private let desktop = "[INFO][com.freerdp.gdi] - [gdi_init_ex]: Local framebuffer format PIXEL_FORMAT_BGRA32"
    private let wire = "[INFO][com.freerdp.core] - [rdp_print_errinfo]: ERRINFO_GRAPHICS_SUBSYSTEM_FAILED (0x0000112F):"
    private let client = "[ERROR][com.freerdp.core] - [rdp_set_error_info]: ERRINFO_GRAPHICS_SUBSYSTEM_FAILED [0x0001112F]"
    private let retry = "[INFO][com.freerdp.client.common] - [client_auto_reconnect_do]: Attempting reconnect (0 of 20)"
    private let logon = "[INFO][com.freerdp.client.common] - [client_common_save_session_info]: Logon Extended Info"
    private let cancel = "[ERROR][com.freerdp.core] - [abortConnect]: ERRCONNECT_CONNECT_CANCELLED [0x0002000B]"
    private let close = "[SelectiveRemote] RDP desktop window close requested"

    @Test func reportsPrimaryErrorWithoutBlamingNetwork() {
        for trace in [[desktop, wire], [client, "Broken pipe", desktop, wire], [client, "Broken pipe"], [desktop, wire, cancel]] {
            let text = trace.joined(separator: "\n")
            let failure = RDPFailureClassifier.presentation(status: 47, log: text)
            #expect(failure.technicalCode == "ERRINFO_GRAPHICS_SUBSYSTEM_FAILED")
            #expect(failure.message.contains("0x112F"))
            #expect(!failure.offersLocalNetworkSettings)
            #expect(!SmartReconnectClassifier.shouldRetryRDP(status: 47, log: text))
        }
    }

    @Test func localizedAdviceKeepsTheDiagnosticCode() {
        LocalizationTestLanguageLock.acquire()
        defer { LocalizationTestLanguageLock.release() }
        let key = "SelectiveRemote.applicationLanguage.v1"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        for (language, hint) in [("russian", "графической подсистемы"), ("english", "graphics subsystem")] {
            UserDefaults.standard.set(language, forKey: key)
            let alert = AppErrorPresentation.session(log: wire + "\nBroken pipe", status: 47)
            #expect(alert.message.contains(hint))
            #expect(alert.message.contains("0x112F"))
            #expect(!alert.offersLocalNetworkSettings)
        }
    }

    @Test func recoveryDoesNotTurnCloseIntoAnError() {
        let log = [client, "Broken pipe", desktop, wire, retry, logon, close, cancel].joined(separator: "\n")
        #expect(SessionTerminationClassifier.isExpected(status: 145, terminationReason: .exit, log: log, disconnectRequested: false))
        #expect(RDPFailureClassifier.presentation(status: 145, log: log).kind == .cancelled)
        let lost = [desktop, wire, retry, logon, "ERRCONNECT_CONNECT_TRANSPORT_FAILED"].joined(separator: "\n")
        #expect(RDPFailureClassifier.presentation(status: 131, log: lost).kind == .transport)
        let again = [desktop, wire, retry, logon, client].joined(separator: "\n")
        #expect(RDPFailureClassifier.presentation(status: 47, log: again).technicalCode == "ERRINFO_GRAPHICS_SUBSYSTEM_FAILED")
    }

    @Test func retryHasItsOwnFailureReason() {
        for (symptom, expected) in [("Connection timed out", RDPFailureKind.timeout),
                                    ("Connection refused", .refused), ("No route to host", .unreachable),
                                    ("Connection reset by peer", .transport)] {
            let trace = [desktop, wire, "Broken pipe", retry, symptom].joined(separator: "\n")
            let result = RDPFailureClassifier.presentation(status: 131, log: trace)
            #expect(result.kind == expected)
            #expect(result.retryable)
        }
        let alternate = client.replacingOccurrences(of: "rdp_set_error_info", with: "freerdp_set_last_error_ex")
        for events in [[alternate], [wire, alternate], [alternate, wire]] {
            let failure = RDPFailureClassifier.presentation(status: 47, log: events.joined(separator: "\n"))
            #expect(failure.technicalCode == "ERRINFO_GRAPHICS_SUBSYSTEM_FAILED")
        }
    }

    @Test func oneDiagnosisPreservesRetryAndPresentationBoundaries() {
        LocalizationTestLanguageLock.acquire()
        defer { LocalizationTestLanguageLock.release() }
        for trace in [wire, cancel, "ERRCONNECT_LOGON_FAILURE", "Connection timed out",
                      "ERRCONNECT_CONNECT_TRANSPORT_FAILED", "Unknown error"] {
            for status: Int32 in [0, 1, 47, SIGTERM, SIGKILL] {
                let failure = RDPFailureClassifier.presentation(status: status, log: trace)
                #expect(SmartReconnectClassifier.shouldRetryRDP(status: status, failure: failure)
                    == (status != 0 && failure.retryable))
                let presentation = AppErrorPresentation.session(log: trace, status: status, failure: failure)
                #expect(presentation.message == AppErrorPresentation.session(log: trace, status: status).message)
                if status == SIGTERM || status == SIGKILL {
                    if case .rdp = presentation { Issue.record("Signal must keep its dedicated alert") }
                } else {
                    #expect(presentation.message == failure.message)
                }
            }
        }
    }

    @Test func completedReconnectDoesNotRetryAnOlderTimeoutAfterCancellation() {
        let restored = [desktop, wire, retry, "Connection timed out", retry, logon]
        let cancelled = (restored + [cancel]).joined(separator: "\n")
        #expect(RDPFailureClassifier.presentation(status: 145, log: cancelled).kind == .cancelled)
        #expect(!SmartReconnectClassifier.shouldRetryRDP(status: 145, log: cancelled))

        let lost = (restored + ["ERRCONNECT_CONNECT_TRANSPORT_FAILED"]).joined(separator: "\n")
        let failure = RDPFailureClassifier.presentation(status: 131, log: lost)
        #expect(failure.kind == .transport)
        #expect(failure.technicalCode == "ERRCONNECT_CONNECT_TRANSPORT_FAILED")
        #expect(failure.retryable)
    }

    @Test func aRetryDoesNotOverrideAuthenticationOrTrustFailures() {
        for (reason, kind) in [("ERRCONNECT_LOGON_FAILURE", RDPFailureKind.authentication),
                               ("ERRCONNECT_TLS_CONNECT_FAILED", .certificate)] {
            let trace = [reason, retry, "Connection timed out"].joined(separator: "\n")
            let failure = RDPFailureClassifier.presentation(status: 131, log: trace)
            #expect(failure.kind == kind)
            #expect(!failure.retryable)
        }
        let unrelated = logon.replacingOccurrences(of: "com.freerdp.client.common", with: "other")
        let log = ["Connection timed out", unrelated, cancel].joined(separator: "\n")
        #expect(RDPFailureClassifier.presentation(status: 131, log: log).kind == .timeout)
    }

    @Test func graphicsFailureAfterWindowsSignOutIsNotAHealthyExit() {
        let signOut = "[INFO][com.freerdp.core] - [rdp_print_errinfo]: ERRINFO_LOGOFF_BY_USER (0x0000000C):"
        for last in [wire, client, client.replacingOccurrences(of: "rdp_set_error_info", with: "freerdp_set_last_error_ex")] {
            let log = [desktop, signOut, last].joined(separator: "\n")
            #expect(!SessionTerminationClassifier.isExpected(status: 2, terminationReason: .exit, log: log, disconnectRequested: false))
            #expect(RDPFailureClassifier.presentation(status: 2, log: log).kind == .graphics)
        }
    }

    @Test func newerServerLogoffWins() {
        let signOut = "[INFO][com.freerdp.core] - [rdp_print_errinfo]: ERRINFO_LOGOFF_BY_USER (0x0000000C):"
        let log = [desktop, wire, "Broken pipe", retry, signOut].joined(separator: "\n")
        #expect(SessionTerminationClassifier.isExpected(status: 2, terminationReason: .exit, log: log, disconnectRequested: false))
        #expect(RDPFailureClassifier.presentation(status: 2, log: log).technicalCode != "ERRINFO_GRAPHICS_SUBSYSTEM_FAILED")
    }

    @Test func unrelatedTextCannotDiagnoseGraphics() {
        for line in ["0x112F", "Broken pipe", "ERRINFO_GRAPHICS_SUBSYSTEM_FAILED", wire.replacingOccurrences(of: "112F", with: "1130"), client.replacingOccurrences(of: "com.freerdp.core", with: "other")] {
            let result = RDPFailureClassifier.presentation(status: 47, log: desktop + "\n" + line)
            #expect(!result.message.contains("0x112F"))
        }
        for (line, expected) in [("ERRCONNECT_LOGON_FAILURE", RDPFailureKind.authentication), ("ERRCONNECT_TLS_CONNECT_FAILED", .certificate)] {
            #expect(RDPFailureClassifier.presentation(status: 1, log: wire + "\n" + line).kind == expected)
        }
    }

    @Test func interleavedDesktopCloseRequiresAnExactMarker() {
        func ended(_ marker: String, status: Int32 = 145, gdi: String = "") -> Bool {
            SessionTerminationClassifier.isExpected(status: status, terminationReason: .exit,
                log: [gdi, marker, cancel].joined(separator: "\n"), disconnectRequested: false)
        }
        let mixed = "[11:22:33:444] [1" + close
        #expect(ended(mixed, gdi: desktop))
        #expect(!ended(mixed))
        #expect(!ended(mixed, status: 141, gdi: desktop))
        #expect(!ended("untrusted " + close, gdi: desktop))
        #expect(!ended(mixed + " extra", gdi: desktop))
    }
}
