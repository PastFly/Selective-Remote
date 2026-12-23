import Foundation
import Testing
@testable import SelectiveRemote

struct RemoteSessionEndTests {
    private let desktop = "[INFO][com.freerdp.gdi] - [gdi_init_ex]: Local framebuffer format PIXEL_FORMAT_BGRA32"
    private let disconnect = "[INFO][com.freerdp.core] - [rdp_print_errinfo]: ERRINFO_RPC_INITIATED_DISCONNECT_BY_USER (0x0000000B):"
    private let signOut = "[INFO][com.freerdp.core] - [rdp_print_errinfo]: ERRINFO_LOGOFF_BY_USER (0x0000000C):"

    private func expected(_ status: Int32, _ lines: String...) -> Bool {
        SessionTerminationClassifier.isExpected(
            status: status,
            terminationReason: .exit,
            log: lines.joined(separator: "\n"),
            disconnectRequested: false
        )
    }

    @Test("Windows Disconnect и Sign out после подключения завершают сеанс штатно")
    func acceptsWindowsSessionEnd() {
        #expect(expected(11, "TLS connection failed", desktop, disconnect))
        #expect(expected(2, desktop, signOut, "[INFO][com.freerdp.client] cleanup"))
    }

    @Test("FreeRDP может указать причину Windows вместе с классом ошибки")
    func acceptsClassQualifiedReason() {
        let core = "[INFO][com.freerdp.core] - [freerdp_set_last_error_ex]:"
        #expect(expected(11, desktop, "\(core) ERRINFO_RPC_INITIATED_DISCONNECT_BY_USER [0x0001000B]"))
        #expect(expected(2, desktop, "\(core) ERRINFO_LOGOFF_BY_USER [0x0001000C]"))
        #expect(!expected(2, desktop, "\(core) ERRINFO_LOGOFF_BY_USER [0x0002000C]"))
        #expect(!expected(11, desktop, "\(core) ERRINFO_RPC_INITIATED_DISCONNECT [0x00010001]"))
    }

    @Test("Сигналы SIGSEGV и SIGINT не подменяются численно совпадающими кодами выхода")
    func rejectsSignals() {
        for (status, marker) in [(SIGSEGV, disconnect), (SIGINT, signOut)] {
            #expect(!SessionTerminationClassifier.isExpected(
                status: status,
                terminationReason: .uncaughtSignal,
                log: "\(desktop)\n\(marker)",
                disconnectRequested: false
            ))
        }
    }

    @Test("Код выхода и событие Windows должны соответствовать текущему рабочему столу")
    func requiresCorroboration() {
        #expect(!expected(11, desktop))
        #expect(!expected(2, signOut))
        #expect(!expected(2, desktop, "[INFO][com.freerdp.core] - [rdp_print_errinfo]: ERRINFO_RPC_INITIATED_LOGOFF (0x00000002):"))
        #expect(!expected(2, desktop, signOut.replacingOccurrences(of: "0000000C", with: "00000002")))
        #expect(!expected(11, disconnect, desktop))
        #expect(!expected(2, desktop, signOut, desktop))
        #expect(!expected(2, desktop, disconnect))
        #expect(!expected(11, desktop, signOut))
        #expect(!expected(11, desktop, disconnect.replacingOccurrences(of: "0000000B", with: "00000001")))
        #expect(!expected(2, desktop, signOut.replacingOccurrences(of: "LOGOFF", with: "LOGOFF_OTHER")))
        #expect(!expected(2, desktop, signOut.replacingOccurrences(of: "com.freerdp.core", with: "example")))
        #expect(!expected(2, desktop, signOut, "ERRCONNECT_LOGON_FAILURE"))
        #expect(!expected(11, desktop, "ERRCONNECT_CONNECT_TRANSPORT_FAILED"))
        #expect(!expected(2, desktop, signOut, "[INFO][com.freerdp.core] - [rdp_print_errinfo]: ERRINFO_IDLE_TIMEOUT (0x00000003):"))
    }
}
