import Foundation

enum CloudConnectionIssue: Equatable {
    case offline
    case unreachable
    case interrupted
    case timedOut
    case certificateRejected
    case secureConnectionFailed
    case cloud(SelectiveRemoteCloudError)
    case localProfile(NativeCloudWorkspace.RegistryError)
    case keychain
    case signInInterrupted
    case sessionCheckFailed
    case unknown

    init(_ error: Error) {
        if let error = error as? SelectiveRemoteCloudError {
            self = .cloud(error)
            return
        }
        if let error = error as? NativeCloudWorkspace.RegistryError {
            self = .localProfile(error)
            return
        }
        if error is KeychainError {
            self = .keychain
            return
        }
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else {
            self = .unknown
            return
        }
        self = switch URLError.Code(rawValue: failure.code) {
        case .notConnectedToInternet: .offline
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: .unreachable
        case .networkConnectionLost: .interrupted
        case .timedOut: .timedOut
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid: .certificateRejected
        case .secureConnectionFailed, .clientCertificateRejected, .clientCertificateRequired,
             .appTransportSecurityRequiresSecureConnection: .secureConnectionFailed
        default: .unknown
        }
    }

    func message(english: Bool) -> String {
        func text(_ ru: String, _ en: String) -> String { english ? en : ru }
        return switch self {
        case .offline:
            text("Нет подключения к сети. Восстановите его и повторите попытку.",
                 "No network connection. Reconnect and try again.")
        case .unreachable:
            text("Не удалось связаться с сервером Cloud. Проверьте адрес и подключение к сети, затем повторите попытку.",
                 "Cloud server could not be reached. Check the address and your network connection, then try again.")
        case .interrupted:
            text("Сетевое соединение прервалось. Проверьте подключение к сети и повторите попытку.",
                 "The network connection was interrupted. Check your connection and try again.")
        case .timedOut:
            text("Истекло время ожидания ответа от Cloud. Повторите попытку или уточните доступность сервера у администратора.",
                 "The Cloud request timed out. Try again or ask your administrator if the server is available.")
        case .certificateRejected:
            text("Сертификат сервера Cloud не прошёл проверку. Проверьте адрес HTTPS и обратитесь к администратору сервера.",
                 "The Cloud server certificate could not be verified. Check the HTTPS address and contact your administrator.")
        case .secureConnectionFailed:
            text("Не удалось установить защищённое соединение с Cloud. Проверьте адрес HTTPS и обратитесь к администратору сервера.",
                 "A secure connection to Cloud could not be established. Check the HTTPS address and contact your administrator.")
        case .cloud(.invalidResponse):
            text("Cloud вернул неожиданный ответ. Проверьте адрес сервера и повторите попытку.",
                 "Cloud returned an unexpected response. Check the server address and try again.")
        case .cloud(let error):
            error.message(english: english, includeServiceCode: false)
        case .localProfile(let error):
            error.message(english: english)
        case .keychain:
            text("Cloud не получил доступ к данным в Keychain. Проверьте доступ к связке ключей и повторите попытку.",
                 "Cloud could not access its Keychain data. Check Keychain access and try again.")
        case .signInInterrupted:
            text("Вход не завершён: сеанс изменился. Повторите попытку.",
                 "Sign-in did not complete because the session changed. Please try again.")
        case .sessionCheckFailed:
            text("Не удалось проверить текущий сеанс Cloud. Повторите попытку.",
                 "The current Cloud session could not be checked. Please try again.")
        case .unknown:
            text("Не удалось выполнить запрос к Cloud. Повторите попытку. Если ошибка повторится, обратитесь к администратору сервера.",
                 "The Cloud request could not be completed. Try again. If it still fails, contact your administrator.")
        }
    }
}
