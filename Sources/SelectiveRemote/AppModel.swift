import AppKit
import AVFoundation
import Combine
import Darwin
import Foundation
import UniformTypeIdentifiers
import UserNotifications

private enum SelectiveRemoteAppError: LocalizedError {
    case rdpPasswordRequired
    case savedPasswordMissing
    case savedGatewayPasswordMissing
    case selectedDisplaysUnavailable(Int)
    case overlappingDisplays
    case profileAlreadyRunning
    case activeProfileDeletion
    case profileKeychainDeletionFailed

    var errorDescription: String? {
        switch self {
        case .rdpPasswordRequired:
            UpdateLocalization.text(ru: "Введите пароль RDP. Чтобы использовать пустое поле в дальнейшем, сначала нажмите «Сохранить».", en: "Enter the RDP password. To use an empty password later, press Save first.")
        case .savedPasswordMissing:
            UpdateLocalization.text(ru: "Отметка о сохранённом RDP-пароле есть, но Keychain не вернул пароль. Введите его заново и нажмите «Сохранить».", en: "An RDP password is marked as saved, but Keychain did not return it. Enter it again and press Save.")
        case .savedGatewayPasswordMissing:
            UpdateLocalization.text(ru: "Отметка о сохранённом пароле RD Gateway есть, но Keychain не вернул пароль. Введите его заново и нажмите «Сохранить».", en: "An RD Gateway password is marked as saved, but Keychain did not return it. Enter it again and press Save.")
        case let .selectedDisplaysUnavailable(count):
            UpdateLocalization.text(ru: "Недоступно выбранных дисплеев: \(count). Подключите их или измените профиль перед запуском.", en: "\(count) selected display(s) unavailable. Connect them or update the profile before starting.")
        case .overlappingDisplays:
            UpdateLocalization.text(ru: "В ручной виртуальной схеме мониторы перекрываются. Разведите их перед подключением.", en: "Monitors overlap in the manual virtual layout. Separate them before connecting.")
        case .profileAlreadyRunning:
            UpdateLocalization.text(ru: "Этот профиль уже подключён. Можно одновременно запускать другие профили.", en: "This profile is already connected. You can run other profiles at the same time.")
        case .activeProfileDeletion:
            UpdateLocalization.text(ru: "Сначала отключите активную RDP/SSH-сессию и остановите SSH-туннели этого профиля.", en: "Disconnect the active RDP/SSH session and stop this profile’s SSH tunnels first.")
        case .profileKeychainDeletionFailed:
            UpdateLocalization.text(ru: "Не удалось удалить пароли из Keychain. Профиль сохранён; повторите попытку.", en: "Could not delete passwords from Keychain. The profile was kept; please try again.")
        }
    }
}

// Keep recovery actions tied to the alert that created them. New messages,
// display changes and dismissal must not inherit an earlier connection action.
enum AppErrorPresentation {
    case text(String)
    case display(RDPDisplayStatus)
    case rdp(RDPFailurePresentation)

    var message: String {
        switch self {
        case .text(let text): text
        case .display(let status): status.text
        case .rdp(let failure): failure.message
        }
    }

    var offersLocalNetworkSettings: Bool {
        guard case .rdp(let failure) = self else { return false }
        return failure.offersLocalNetworkSettings
    }

    static func session(
        log: String, status: Int32, failure: RDPFailurePresentation? = nil
    ) -> Self {
        // An ordinary denial is non-fatal and is handled as a disabled
        // optional channel. Keep a focused message only for an actual TCC
        // process crash caused by a malformed/missing usage declaration.
        if log.contains("__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__") {
            switch SessionLogClassifier.deniedCapturePermission(log) {
            case .microphone:
                return .text(UpdateLocalization.text(ru: "macOS аварийно остановила доступ к микрофону. Переустановите полную сборку приложения и повторите подключение.", en: "macOS stopped microphone access unexpectedly. Reinstall the full app build and reconnect."))
            case .camera:
                return .text(UpdateLocalization.text(ru: "macOS аварийно остановила доступ к камере. Переустановите полную сборку приложения и повторите подключение.", en: "macOS stopped camera access unexpectedly. Reinstall the full app build and reconnect."))
            case nil:
                break
            }
        }
        if status == SIGTERM || status == SIGKILL {
            return .text(UpdateLocalization.text(ru: "RDP-процесс был остановлен без штатной команды \(AppBrand.name). Откройте журнал — причина внутреннего отключения помечается совместимой строкой «SelectiveRemote Host».", en: "The RDP process stopped without a normal \(AppBrand.name) command. Open the log; the internal disconnect reason is marked with “SelectiveRemote Host”."))
        }
        return .rdp(failure ?? RDPFailureClassifier.presentation(status: status, log: log))
    }
}

enum SessionTerminationClassifier {
    static func isExpected(
        status: Int32,
        terminationReason: Process.TerminationReason,
        log: String,
        disconnectRequested: Bool
    ) -> Bool {
        if disconnectRequested || status == 0 {
            return true
        }
        if status == SIGTERM || status == SIGKILL {
            return log.contains("[SelectiveRemote Host] SIGTERM:")
        }
        guard terminationReason == .exit else { return false }
        // Windows Disconnect and Sign out return nonzero exit codes. In particular,
        // exit 11 must never be inferred from SIGSEGV or a failed connection.
        if status == 11 || status == 2 {
            return endedByWindows(status: status, log: log)
        }
        guard log.contains("ERRCONNECT_CONNECT_CANCELLED") else { return false }
        if status == 145 {
            return SessionLogClassifier.hasEstablishedDesktop(log)
                && log.split(whereSeparator: \.isNewline)
                    .contains(where: isDesktopCloseMarker)
        }
        return status == 131 && log.contains("Connection aborted by user")
    }

    private static func isDesktopCloseMarker(_ line: Substring) -> Bool {
        let marker = "[SelectiveRemote] RDP desktop window close requested"
        guard line.hasSuffix(marker) else { return false }
        // SDL and FreeRDP can write to the same log concurrently. Only allow
        // the observed interrupted timestamp/PID prefix, never arbitrary text.
        let prefix = line.dropLast(marker.count)
        return prefix.isEmpty || prefix.wholeMatch(of: #/\[[0-9]{2}:[0-9]{2}:[0-9]{2}:[0-9]{3}\] \[[0-9]{1,10}/#) != nil
    }

    private static func endedByWindows(status: Int32, log: String) -> Bool {
        // FreeRDP logs either the wire ERRINFO or its error-class-qualified value.
        // SDL returns exit 2 for user sign-out (wire 0x0C). Do not swallow
        // an administrator-initiated RPC logoff (wire 0x02).
        let (name, code) = status == 11
            ? ("ERRINFO_RPC_INITIATED_DISCONNECT_BY_USER", "000B")
            : ("ERRINFO_LOGOFF_BY_USER", "000C")
        let wire = "[rdp_print_errinfo]: \(name) (0x0000\(code)):"
        let client = " \(name) [0x0001\(code)]"
        var desktopReady = false
        var matched = false
        for line in log.split(whereSeparator: \.isNewline) {
            if line.contains("[com.freerdp.gdi]"), SessionLogClassifier.hasEstablishedDesktop(String(line)) {
                desktopReady = true
                matched = false
            } else if line.contains("[com.freerdp.core]"), line.contains("[rdp_print_errinfo]:") {
                matched = desktopReady && line.contains(wire)
            } else if line.contains("[com.freerdp.core]"),
                      line.contains("[freerdp_set_last_error_ex]:") || line.contains("[rdp_set_error_info]:"),
                      line.contains("ERRINFO_") {
                matched = desktopReady && line.hasSuffix(client)
            } else if line.contains("ERRCONNECT_") {
                desktopReady = false
                matched = false
            }
        }
        return matched
    }
}

enum SessionLogClassifier {
    static let windowReadyMarker = "[SelectiveRemote Host] Session window detected by macOS"

    enum CapturePermission: Equatable {
        case microphone
        case camera
    }

    /// Host markers and FreeRDP build warnings appear before authentication.
    /// The GDI framebuffer is created only after the remote desktop is ready.
    static func hasEstablishedDesktop(_ log: String) -> Bool {
        log.contains("[com.freerdp.gdi]")
            && (
                log.contains("Local framebuffer format")
                    || log.contains("Remote framebuffer format")
            )
    }

    static func deniedCapturePermission(_ log: String) -> CapturePermission? {
        if privacyPreflightFailed(log, permission: "camera") {
            return .camera
        }
        if privacyPreflightFailed(log, permission: "microphone")
            || log.contains("audin_mac_close]: not authorized") {
            return .microphone
        }
        if let permission = privacyViolationPermission(log) {
            return permission
        }
        return nil
    }

    static func pendingCapturePermission(_ log: String) -> CapturePermission? {
        for permission: CapturePermission in [.microphone, .camera] {
            let name = permission == .microphone ? "microphone" : "camera"
            guard log.contains("[SelectiveRemote Privacy] requesting \(name)")
            else { continue }
            let resolved = ["authorized", "granted", "denied", "restricted", "timeout", "unknown"]
                .contains { state in
                    log.contains("[SelectiveRemote Privacy] \(state) \(name)")
                }
            if !resolved { return permission }
        }
        return nil
    }

    static func hasCompletedCapturePermissionPreflight(_ log: String) -> Bool {
        log.contains("[SelectiveRemote Privacy] ready capture")
    }

    static func disabledCapturePermissions(_ log: String) -> [CapturePermission] {
        var result: [CapturePermission] = []
        if log.contains("[SelectiveRemote Privacy] disabled microphone")
            || log.contains("audin_mac_close]: not authorized") {
            result.append(.microphone)
        }
        if log.contains("[SelectiveRemote Privacy] disabled camera") {
            result.append(.camera)
        }
        return result
    }

    private static func privacyPreflightFailed(
        _ log: String,
        permission: String
    ) -> Bool {
        ["denied", "restricted", "timeout", "unknown"].contains { state in
            log.contains("[SelectiveRemote Privacy] \(state) \(permission)")
        }
    }

    private static func privacyViolationPermission(
        _ log: String
    ) -> CapturePermission? {
        guard log.contains("__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__")
        else { return nil }

        let microphone = log.range(
            of: "[SelectiveRemote Privacy] requesting microphone",
            options: .backwards
        )
        let camera = log.range(
            of: "[SelectiveRemote Privacy] requesting camera",
            options: .backwards
        )
        if let camera {
            guard let microphone else { return .camera }
            if camera.lowerBound > microphone.lowerBound {
                return .camera
            }
        }
        // Microphone is the safe default for old logs that lack a preflight
        // marker because audin is initialized before RDPECAM.
        return .microphone
    }
}

enum SessionWindowDetector {
    private static let minimumWidth = 640.0
    private static let minimumHeight = 400.0

    /// FreeRDP INFO messages can remain buffered while stdout is redirected to
    /// the session log. WindowServer provides an independent readiness signal
    /// that also works when the fullscreen window lives on another Space.
    static func hasSessionWindow(processIdentifier: Int32) -> Bool {
        guard processIdentifier > 0,
              let windows = CGWindowListCopyWindowInfo(
                .excludeDesktopElements,
                kCGNullWindowID
              ) as? [[String: Any]]
        else { return false }

        return hasSessionWindow(
            processIdentifier: processIdentifier,
            windows: windows
        )
    }

    static func hasSessionWindow(
        processIdentifier: Int32,
        windows: [[String: Any]]
    ) -> Bool {
        windows.contains { window in
            let ownerPID = number(
                window[kCGWindowOwnerPID as String]
            )?.int32Value
            guard ownerPID == processIdentifier,
                  number(window[kCGWindowLayer as String])?.intValue == 0,
                  (number(window[kCGWindowAlpha as String])?.doubleValue ?? 1) > 0.01,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let width = number(bounds["Width"])?.doubleValue,
                  let height = number(bounds["Height"])?.doubleValue
            else { return false }

            return width >= minimumWidth && height >= minimumHeight
        }
    }

    private static func number(_ value: Any?) -> NSNumber? {
        value as? NSNumber
    }
}

enum RDPSessionPhase: String, Equatable {
    case starting = "Запускается"
    case connected = "Подключено"
    case disconnecting = "Отключается"

    func localizedTitle(english: Bool = UpdateLocalization.usesEnglish) -> String {
        guard english else { return rawValue }
        return switch self {
        case .starting: "Starting"
        case .connected: "Connected"
        case .disconnecting: "Disconnecting"
        }
    }
}

enum RDPSessionInterruption: Equatable {
    case userRequested
    case monitorTopologyChanged
    case sleep

    var shouldAttemptSmartReconnect: Bool {
        self == .monitorTopologyChanged
    }
}

struct RDPSessionSummary: Identifiable, Equatable {
    let id: UUID
    let profileName: String
    let host: String
    let username: String
    let gatewayHost: String
    let windowMode: RDPWindowMode
    let windowWidth: Int
    let windowHeight: Int
    let processIdentifier: Int32
    let startedAt: Date
    let selectedDisplayIDs: Set<String>
    var phase: RDPSessionPhase
    let logURL: URL

    static func connectedCount(in sessions: some Collection<RDPSessionSummary>) -> Int {
        sessions.lazy.filter { $0.phase == .connected }.count
    }

    // A profile may be edited or deleted while the RDP helper starts.
    func connectedProfileIndex(
        in profiles: [ConnectionProfile],
        persistsProfileState: Bool,
        gatewayUsername: String
    ) -> Int? {
        guard persistsProfileState, phase == .connected else { return nil }
        return profiles.firstIndex {
            $0.id == id && $0.connectionType == .rdp && $0.host == host
                && $0.username == username && $0.gatewayHost == gatewayHost
                && (gatewayHost.isEmpty || $0.gatewayUsername == gatewayUsername)
        }
    }
}

@MainActor
private final class ManagedRDPSession {
    let profileID: UUID
    let profileName: String
    let host: String
    let username: String
    let gatewayHost: String
    let windowMode: RDPWindowMode
    let windowWidth: Int
    let windowHeight: Int
    let selectedDisplayIDs: Set<String>
    let connection: RunningRDPSession
    let persistsProfileState: Bool
    let reconnectTarget: RDPReconnectTarget?
    let gatewayUsername: String
    let startedAt = Date()
    var phase = RDPSessionPhase.starting
    var disconnectRequested = false
    var interruptionReason: String?
    var displayInterruptionStatus: RDPDisplayStatus?
    var interruption = RDPSessionInterruption.userRequested
    var startupWarningShown = false
    var privacyReadyAt: Date?
    var smartReconnectAttempt: Int?

    init(
        profile: ConnectionProfile,
        connection: RunningRDPSession,
        persistsProfileState: Bool,
        smartReconnectAttempt: Int? = nil
    ) {
        profileID = profile.id
        profileName = profile.friendlyName
        host = profile.host
        username = profile.username
        gatewayHost = profile.gatewayHost
        windowMode = profile.rdpWindowMode
        windowWidth = profile.windowWidth
        windowHeight = profile.windowHeight
        selectedDisplayIDs = profile.selectedDisplayIDs
        self.connection = connection
        self.persistsProfileState = persistsProfileState
        reconnectTarget = RDPReconnectTarget(profile, persistsProfileState: persistsProfileState)
        gatewayUsername = profile.gatewayUsername
        self.smartReconnectAttempt = smartReconnectAttempt
    }

    var summary: RDPSessionSummary {
        RDPSessionSummary(
            id: profileID,
            profileName: profileName,
            host: host,
            username: username,
            gatewayHost: gatewayHost,
            windowMode: windowMode,
            windowWidth: windowWidth,
            windowHeight: windowHeight,
            processIdentifier: connection.process.processIdentifier,
            startedAt: startedAt,
            selectedDisplayIDs: selectedDisplayIDs,
            phase: phase,
            logURL: connection.logURL
        )
    }
}

@MainActor
final class AppModel: NSObject, ObservableObject {
    let sftpWorkspace = SFTPWorkspaceModel()
    let connectionActivity = ConnectionActivityStore()
    let terminalSessionLogs = TerminalSessionLogStore()
    @Published var pendingPersonalVaultEnrollmentEpoch: UUID?
    var personalVaultEnrollmentTask: Task<Void, Never>?
    var personalVaultEnrollmentAllowed = true
    weak var mainWorkspaceWindow: NSWindow?
    @Published var requestedTeamHostsRoute: SelectiveRemoteTeamHostsRoute?
    @Published var cloudSignInPresentation: UUID?

    func cancelPersonalVaultEnrollment() {
        personalVaultEnrollmentTask?.cancel()
        personalVaultEnrollmentTask = nil
        pendingPersonalVaultEnrollmentEpoch = nil
    }

    @Published private(set) var displays: [DisplayDescriptor] = []
    @Published private(set) var cameras: [CameraDeviceDescriptor] = []
    @Published var profiles: [ConnectionProfile] {
        didSet { scheduleProfileSave() }
    }
    @Published var selectedProfileID: UUID? {
        didSet {
            saveSelectedProfileID()
            password = ""
            gatewayPassword = ""
            sshPassword = ""
            proxyPassword = ""
            errorMessage = nil
        }
    }
    @Published var password = ""
    @Published var gatewayPassword = ""
    @Published var sshPassword = ""
    @Published var proxyPassword = ""
    @Published var searchText = ""
    @Published var quickConnectPresented = false
    let worksets = WorksetStore(defaults: NativeCloudWorkspace.current.defaults)
    @Published var requestedWorksetID: UUID?

    func showWorkset(_ id: UUID) {
        guard worksets.items.contains(where: { $0.id == id }) else { return }
        worksets.select(id)
        requestedWorksetID = id
    }

    @Published var profileSortMode: ProfileSortMode {
        didSet { workspaceDefaults.set(profileSortMode.rawValue, forKey: sortModeKey) }
    }
    @Published var profileCollectionDisplayMode: ProfileCollectionDisplayMode {
        didSet {
            workspaceDefaults.set(
                profileCollectionDisplayMode.rawValue,
                forKey: profileCollectionDisplayModeKey
            )
        }
    }
    @Published var profileTagFilter: Set<String> = []
    @Published private var statusBackingMessage = ""
    private var displayStatus: RDPDisplayStatus?
    var statusMessage: String {
        get { displayStatus?.text ?? statusBackingMessage }
        set {
            displayStatus = nil
            statusBackingMessage = newValue
        }
    }

    private func setDisplayStatus(_ status: RDPDisplayStatus) {
        displayStatus = status
        statusBackingMessage = status.text
    }
    @Published private(set) var presentedError: AppErrorPresentation?
    var errorMessage: String? {
        get { presentedError?.message }
        set { presentedError = newValue.map(AppErrorPresentation.text) }
    }

    func setDisplayErrorStatus(_ status: RDPDisplayStatus) {
        presentedError = .display(status)
    }

    @Published private(set) var latestSnippetRun: TerminalSnippetRunSummary?
    @Published var updateMessage: String?
    @Published var showsUpdatePopover = false
    @Published private(set) var updateInstallationRolledBack =
        ProcessInfo.processInfo.arguments.contains(UpdateInstallationScript.rollbackArgument)
    @Published private(set) var isCheckingForUpdates = false
    @Published private(set) var updateCheckFailed = false
    @Published private var availableOfficialUpdate: SelectiveRemoteUpdateManifest?
    @Published private var availableCommunityUpdate: CommunitySignedUpdate?
    @Published private(set) var availableGitHubRelease: GitHubUpdateRelease?
    @Published private(set) var incompatibleUpdate: SelectiveRemoteUpdateManifest?
    var availableUpdateManifest: SelectiveRemoteUpdateManifest? {
        availableOfficialUpdate ?? availableCommunityUpdate?.manifest
    }
    var hasOfficialUpdate: Bool { availableOfficialUpdate != nil }
    var hasInstallableUpdate: Bool { hasOfficialUpdate || availableCommunityUpdate != nil }
    var canInstallAvailableUpdateAndRestart: Bool {
        hasInstallableUpdate && !isUpdateInstallationQueued && updateDownloadStage != .installing
    }
    var canOpenDownloadedCommunityUpdate: Bool {
        downloadedUpdateDMGURL != nil && updateDownloadStage == .ready
            && availableCommunityUpdate == nil && availableGitHubRelease?.download != nil
    }
    @Published private(set) var updateChannel = UserDefaults.standard.string(
        forKey: "SelectiveRemote.update.channel.v1"
    ).flatMap(UpdateChannel.init(rawValue:)) ?? .stable
    var availableUpdateVersion: String? {
        availableUpdateManifest?.displayVersion ?? availableGitHubRelease?.version
    }

    var availableUpdateDownloadURL: URL? {
        availableUpdateManifest?.downloadURL ?? availableGitHubRelease?.download?.url
    }
    @Published private(set) var isDownloadingUpdate = false
    @Published private(set) var updateDownloadProgress: UpdateDownloadProgress?
    @Published private(set) var updateDownloadStage: UpdateDownloadStage = .idle
    private enum UpdateInstallRequest { case user, automatic }
    @Published private var updateInstallRequest: UpdateInstallRequest?
    var isUpdateInstallationQueued: Bool { updateInstallRequest != nil }
    var updateDownloadProgressDetail: String? {
        updateDownloadProgress?.detail(locale: UpdateLocalization.locale)
    }
    var updateOperationDescription: String? {
        switch updateDownloadStage {
        case .downloading:
            let title = UpdateLocalization.text(ru: "Загрузка DMG…", en: "Downloading DMG…")
            return updateDownloadProgressDetail.map { "\(title) \($0)" } ?? title
        case .verifying:
            return UpdateLocalization.text(ru: "Проверка DMG…", en: "Verifying DMG…")
        case .installing:
            return UpdateLocalization.text(ru: "Установка и перезапуск…", en: "Installing and restarting…")
        case .idle, .ready:
            return nil
        }
    }
    @Published private(set) var downloadedUpdateDMGURL: URL?
    @Published private(set) var downloadedUpdateUsesCustomDestination = false
    @Published private(set) var lastSuccessfulUpdateCheckDate: Date?
    @Published var updateInstallError: String?
    @Published var postUpgradeHealthWarning: String?
    @Published var automaticallyCheckForUpdates = (
        UserDefaults.standard.object(forKey: "SelectiveRemote.update.autoCheck.v1") as? Bool
    ) ?? true {
        didSet {
            UserDefaults.standard.set(
                automaticallyCheckForUpdates,
                forKey: "SelectiveRemote.update.autoCheck.v1"
            )
            applyAutomaticUpdateSettings()
        }
    }
    @Published var automaticallyDownloadUpdates = (
        UserDefaults.standard.object(forKey: "SelectiveRemote.update.autoDownload.v1") as? Bool
    ) ?? true {
        didSet {
            UserDefaults.standard.set(
                automaticallyDownloadUpdates,
                forKey: "SelectiveRemote.update.autoDownload.v1"
            )
            applyAutomaticUpdateSettings()
        }
    }
    @Published var automaticallyInstallUpdates = (
        UserDefaults.standard.object(forKey: "SelectiveRemote.update.autoInstallOnLaunch.v1") as? Bool
    ) ?? ((try? UpdatePublisherIdentity.official(from: .main)) != nil) {
        didSet {
            UserDefaults.standard.set(
                automaticallyInstallUpdates,
                forKey: "SelectiveRemote.update.autoInstallOnLaunch.v1"
            )
            applyAutomaticUpdateSettings()
        }
    }
    var supportsAutomaticUpdateInstallation: Bool {
        (try? UpdatePublisherIdentity.official(from: .main)) != nil
    }
    @Published var automaticUpdateDownloadDirectoryPath = UserDefaults.standard.string(
        forKey: "SelectiveRemote.update.autoDownloadDirectory.v1"
    ) {
        didSet {
            let key = "SelectiveRemote.update.autoDownloadDirectory.v1"
            if let automaticUpdateDownloadDirectoryPath,
               !automaticUpdateDownloadDirectoryPath.isEmpty {
                UserDefaults.standard.set(automaticUpdateDownloadDirectoryPath, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
    var automaticUpdateDownloadDirectoryDisplayPath: String {
        if let automaticUpdateDownloadDirectoryPath,
           !automaticUpdateDownloadDirectoryPath.isEmpty {
            return automaticUpdateDownloadDirectoryPath
        }
        return (try? UpdateInstaller.defaultDownloadDirectoryURL().path)
            ?? "~/Library/Application Support/Selective Remote/Updates"
    }
    @Published private(set) var sessions: [UUID: RDPSessionSummary] = [:]
    @Published private(set) var passwordStoredProfileIDs: Set<String> = []
    @Published private(set) var gatewayPasswordStoredProfileIDs: Set<String> = []
    @Published private(set) var sshPasswordStoredProfileIDs: Set<String> = []
    @Published private(set) var sshPasswordUserPresenceProfileIDs: Set<String> = []
    @Published private(set) var sshKeyUserPresenceProfileIDs: Set<String> = []
    @Published private(set) var forwardingPasswordStoredIDs: Set<String> = []
    @Published private(set) var forwardingPasswordUserPresenceIDs: Set<String> = []
    @Published private(set) var reconnectCandidateProfileIDs: Set<UUID> = []
    @Published var sshKeys: [SSHKeyRecord] {
        didSet { saveSSHKeys() }
    }
    @Published private(set) var sshKeyPassphraseStoredIDs: Set<String> = []
    @Published private(set) var sshTunnels: [UUID: SSHTunnelSummary] = [:]
    @Published private(set) var sshTunnelLastErrors: [UUID: String] = [:]

    var updatePreventsClosingSettings: Bool {
        isDownloadingUpdate || updateDownloadStage == .installing
    }

    var isUpdateOperationInProgress: Bool {
        isCheckingForUpdates || updatePreventsClosingSettings
    }
    @Published private(set) var sshTunnelReconnectProgress: [UUID: SmartReconnectProgress] = [:]
    @Published private(set) var rdpReconnectProgress: [UUID: SmartReconnectProgress] = [:]
    private var sshTunnelReconnectSummaries: [UUID: SSHTunnelSummary] = [:]
    @Published private(set) var requestedSSHConsoleProfileID: UUID? = nil
    @Published var independentPortForwards: [IndependentPortForward] {
        didSet { saveIndependentPortForwards() }
    }

    private let displayManager = DisplayManager()
    private let overlay = DisplayNumberOverlay()
    private let freeRDP = FreeRDPService()
    var deleteProfilePasswords: (UUID) throws -> Void = {
        try KeychainService.deleteAllPasswords(profileID: $0)
    }
    private let workspaceDefaults = NativeCloudWorkspace.current.defaults
    private let profilesKey = NativeStorageMigration.newKey(for: "SelectiveRemote.connectionProfiles.v2")!
    private let selectedProfileKey = NativeStorageMigration.newKey(for: "SelectiveRemote.selectedProfileID.v2")!
    private let storedPasswordProfilesKey = NativeStorageMigration.newKey(for: "SelectiveRemote.storedPasswordProfiles.v1")!
    private let storedGatewayPasswordProfilesKey = NativeStorageMigration.newKey(for: "SelectiveRemote.storedGatewayPasswordProfiles.v1")!
    private let storedSSHPasswordProfilesKey = NativeStorageMigration.newKey(for: "SelectiveRemote.storedSSHPasswordProfiles.v1")!
    private let sshPasswordUserPresenceProfilesKey = NativeStorageMigration.newKey(for: "SelectiveRemote.sshPasswordUserPresenceProfiles.v1")!
    private let sshKeyUserPresenceProfilesKey = NativeStorageMigration.newKey(for: "SelectiveRemote.sshKeyUserPresenceProfiles.v1")!
    private let storedForwardingPasswordIDsKey = NativeStorageMigration.newKey(for: "SelectiveRemote.storedForwardingPasswordIDs.v1")!
    private let forwardingPasswordUserPresenceIDsKey = NativeStorageMigration.newKey(for: "SelectiveRemote.forwardingPasswordUserPresenceIDs.v1")!
    private let sshKeysKey = NativeStorageMigration.newKey(for: "SelectiveRemote.sshKeys.v1")!
    private let storedSSHKeyPassphrasesKey = NativeStorageMigration.newKey(for: "SelectiveRemote.storedSSHKeyPassphrases.v1")!
    private let sortModeKey = "SelectiveRemote.profileSortMode.v1"
    private let profileCollectionDisplayModeKey =
        "SelectiveRemote.profileCollectionDisplayMode.v1"
    private var lastSuccessfulUpdateCheckKey: String {
        switch updateChannel {
        case .stable: "SelectiveRemote.lastSuccessfulUpdateCheck.v1"
        case .prerelease: "SelectiveRemote.lastSuccessfulPrereleaseUpdateCheck.v1"
        }
    }
    private let automaticInstallAttemptsKey = "SelectiveRemote.update.automaticInstallAttempts.v1"
    private let lastLaunchedVersionKey = "SelectiveRemote.update.lastLaunchedVersion.v1"
    private let lastShownPostUpdateVersionKey = "SelectiveRemote.update.lastShownPostUpdateVersion.v1"
    private let lastPostUpgradeHealthCheckVersionKey = "SelectiveRemote.diagnostics.lastPostUpgradeCheckVersion.v1"
    private let lastNotifiedUpdateVersionKey = "SelectiveRemote.update.lastNotifiedVersion.v1"
    private let lastNotifiedUpdateDateKey = "SelectiveRemote.update.lastNotifiedDate.v1"
    private let lastSeenUpdateVersionKey = "SelectiveRemote.update.lastSeenVersion.v1"
    private let independentPortForwardsKey = NativeStorageMigration.newKey(for: "SelectiveRemote.independentPortForwards.v1")!
    private static let globalTerminalWorkspaceID = UUID(
        uuidString: "72A7656C-289F-4E2D-9775-8AC0C24EFD55"
    )!
    private static let localTerminalWorkspaceID = UUID(
        uuidString: "1E3FC23B-8AF2-4F1F-A822-7DB733149514"
    )!
    private static let globalForwardingProfileID = UUID(
        uuidString: "227C7A86-DA01-48C2-8098-0C995E75DB79"
    )!
    private var managedSessions: [UUID: ManagedRDPSession] = [:]
    private var lastSessionLogURLs: [UUID: URL] = [:]
    private var managedSSHTunnels: [UUID: RunningSSHTunnel] = [:]
    private var sshTunnelRuntimeSettings: [UUID: SSHConnectionSettings] = [:]
    private var lastSSHTunnelLogURLs: [UUID: URL] = [:]
    private var stoppingSSHTunnelIDs: Set<UUID> = []
    private var sshTerminalSessions: [UUID: TerminalSessionModel] = [:]
    private var sshTerminalObservers: [UUID: AnyCancellable] = [:]
    private var terminalWorkspaces: [UUID: TerminalWorkspaceModel] = [:]
    private var terminalWorkspaceObservers: [UUID: AnyCancellable] = [:]
    private var terminalRuntimeSettings: [UUID: SSHConnectionSettings] = [:]
    @Published var knownHostRecoveryCandidate: SSHKnownHostRecoveryCandidate?
    @Published private(set) var knownHostRecoveryWorking = false
    private var knownHostRecoveryRetry: (() -> Void)?
    private var knownHostRecoveryContextValid: (() -> Bool)?
    private var knownHostRecoverySettings: SSHConnectionSettings?
    private var terminalStartedAt: [UUID: Date] = [:]
    private var terminalLogObserverIDs: [UUID: UUID] = [:]
    private var terminalLogRecordIDs: [UUID: UUID] = [:]
    private var rdpActivityIDs: [UUID: UUID] = [:]
    private var sshActivityIDs: [UUID: UUID] = [:]
    private var terminalReconnectTasks: [UUID: Task<Void, Never>] = [:]
    private var sshTunnelReconnectTasks: [UUID: Task<Void, Never>] = [:]
    private var rdpReconnectTasks: [UUID: (target: RDPReconnectTarget, task: Task<Void, Never>)] = [:]
    /// Baseline virtual coordinates captured while the complete automatic
    /// monitor set is available. Kept in memory only; the user's saved profile
    /// remains in automatic mode.
    private var rdpStableAutomaticTopologyOrigins:
        [UUID: [String: VirtualDisplayPosition]] = [:]
    private var sshTunnelReconnectAttempts: [UUID: Int] = [:]
    private var sessionTimer: Timer?
    private var sshTunnelTimer: Timer?
    // A stable value for non-optional editor bindings during teardown after sync.
    private lazy var emptyProfileEditorValue = ConnectionProfile()
    private var profileSaveTask: Task<Void, Never>?
    private var displayRefreshTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?
    private var updateRequestTask: Task<Void, Never>?
    private var updateDownloadTask: Task<Void, Never>?
    private var updateInstallRetryTask: Task<Void, Never>?
    private var updateChannelGeneration = UUID()
    private var sleepInterruptedRDP: [UUID: RDPReconnectTarget] = [:]
    private var sleepInterruptedTerminalTabIDs: Set<UUID> = []
    private var sleepInterruptedTunnelIDs: Set<UUID> = []

    override init() {
        let savedProfiles: [ConnectionProfile]
        if let data = workspaceDefaults.data(forKey: profilesKey),
           let decoded = try? JSONDecoder().decode([ConnectionProfile].self, from: data) {
            savedProfiles = decoded
        } else {
            savedProfiles = [ConnectionProfile()]
        }
        if let data = workspaceDefaults.data(forKey: sshKeysKey),
           let decoded = try? JSONDecoder().decode([SSHKeyRecord].self, from: data) {
            sshKeys = decoded
        } else {
            sshKeys = []
        }
        if let data = workspaceDefaults.data(forKey: independentPortForwardsKey),
           let decoded = try? JSONDecoder().decode(
               [IndependentPortForward].self,
               from: data
           ) {
            independentPortForwards = decoded
        } else {
            independentPortForwards = []
        }

        profiles = savedProfiles
        let savedSort = workspaceDefaults.string(forKey: sortModeKey)
        profileSortMode = ProfileSortMode(rawValue: savedSort ?? "") ?? .favoritesAndName
        let savedDisplayMode = workspaceDefaults.string(
            forKey: profileCollectionDisplayModeKey
        )
        profileCollectionDisplayMode = ProfileCollectionDisplayMode(
            rawValue: savedDisplayMode ?? ""
        ) ?? .list
        if let rawID = workspaceDefaults.string(forKey: selectedProfileKey),
           let savedID = UUID(uuidString: rawID),
           savedProfiles.contains(where: { $0.id == savedID }) {
            selectedProfileID = savedID
        } else {
            selectedProfileID = savedProfiles.first?.id
        }

        super.init()
        showsUpdatePopover = updateInstallationRolledBack
        lastSuccessfulUpdateCheckDate = storedUpdateCheckDate
        passwordStoredProfileIDs = Set(
            workspaceDefaults.stringArray(forKey: storedPasswordProfilesKey) ?? []
        )
        gatewayPasswordStoredProfileIDs = Set(
            workspaceDefaults.stringArray(forKey: storedGatewayPasswordProfilesKey) ?? []
        )
        sshPasswordStoredProfileIDs = Set(
            workspaceDefaults.stringArray(forKey: storedSSHPasswordProfilesKey) ?? []
        )
        sshPasswordUserPresenceProfileIDs = Set(
            workspaceDefaults.stringArray(forKey: sshPasswordUserPresenceProfilesKey) ?? []
        )
        sshKeyUserPresenceProfileIDs = Set(
            workspaceDefaults.stringArray(forKey: sshKeyUserPresenceProfilesKey) ?? []
        )
        forwardingPasswordStoredIDs = Set(
            workspaceDefaults.stringArray(forKey: storedForwardingPasswordIDsKey) ?? []
        )
        forwardingPasswordUserPresenceIDs = Set(
            workspaceDefaults.stringArray(forKey: forwardingPasswordUserPresenceIDsKey) ?? []
        )
        if NativeCloudWorkspace.current.isLegacy {
            sshKeyPassphraseStoredIDs = Set(
                workspaceDefaults.stringArray(forKey: storedSSHKeyPassphrasesKey) ?? []
            )
        }
        refreshDisplays(configureEmptyProfile: true)
        refreshCameras(announce: false)
        installNotifications()
        updateCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            if self.automaticallyCheckForUpdates {
                self.checkForUpdates(announcesUpToDate: false)
            }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(18_000))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self.checkForUpdatesAutomatically()
            }
        }
    }

    var selectedProfileOrNil: ConnectionProfile? {
        profiles.first(where: { $0.id == selectedProfileID }) ?? profiles.first
    }

    var selectedProfile: ConnectionProfile {
        selectedProfileOrNil ?? emptyProfileEditorValue
    }

    func replaceSyncedProfiles(_ updated: [ConnectionProfile]) {
        if profiles != updated { profiles = updated }
        let selection = selectedProfileOrNil?.id
        if selectedProfileID != selection { selectedProfileID = selection }
    }

    var placements: [DisplayPlacement] {
        guard let profile = DisplaySelectionResolver.runtimeProfile(
            from: selectedProfile,
            displays: displays
        ) else { return [] }
        return VirtualTopologyMapper.layout(
            displays: displays,
            selectedIDs: profile.selectedDisplayIDs,
            primaryID: profile.primaryDisplayID,
            mode: profile.displayLayoutMode,
            customOrigins: profile.virtualDisplayOrigins
        )
    }

    var hasOverlappingPlacements: Bool {
        selectedProfile.displayLayoutMode == .custom
            && VirtualTopologyMapper.hasOverlaps(placements)
    }

    var unavailableSelectedDisplayCount: Int {
        let available = Set(displays.map(\.id))
        return selectedProfile.selectedDisplayIDs.subtracting(available).count
    }

    var effectiveSelectedDisplayIDs: Set<String> {
        DisplaySelectionResolver.runtimeProfile(
            from: selectedProfile,
            displays: displays
        )?.selectedDisplayIDs ?? []
    }

    var effectivePrimaryDisplayID: String? {
        DisplaySelectionResolver.runtimeProfile(
            from: selectedProfile,
            displays: displays
        )?.primaryDisplayID
    }

    var canConnect: Bool {
        let hostPresent = !selectedProfile.host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        switch selectedProfile.connectionType {
        case .rdp:
            return hostPresent
                && !placements.isEmpty
                && !hasOverlappingPlacements
                && !isSessionRunning(profileID: selectedProfile.id)
        case .ssh:
            return hostPresent && (1...65_535).contains(selectedProfile.sshPort)
        case .telnet:
            return hostPresent && (1...65_535).contains(selectedProfile.sshPort)
        case .serial:
            return !selectedProfile.serialDevicePath
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        }
    }

    var isSessionRunning: Bool { !sessions.isEmpty }
    var runningSessionCount: Int { sessions.count }
    var runningSSHTunnelCount: Int { sshTunnels.count }
    var runningIndependentSSHTunnelCount: Int {
        sshTunnels.values.filter { $0.profileID == Self.globalForwardingProfileID }.count
    }
    var runningSSHTerminalCount: Int {
        let remoteWorkspaces = terminalWorkspaces.filter {
            $0.key != Self.localTerminalWorkspaceID
        }
        let workspaceProfileIDs = Set(remoteWorkspaces.keys)
        let workspaceCount = remoteWorkspaces.values.reduce(0) {
            $0 + $1.runningSessionCount
        }
        let legacyCount = sshTerminalSessions
            .filter { !workspaceProfileIDs.contains($0.key) && $0.value.isRunning }
            .count
        return workspaceCount + legacyCount
    }
    var runningLocalTerminalCount: Int {
        terminalWorkspaces[Self.localTerminalWorkspaceID]?.runningSessionCount ?? 0
    }
    var isSelectedSessionRunning: Bool { isSessionRunning(profileID: selectedProfile.id) }
    var selectedProfileHasActiveTunnels: Bool {
        sshTunnels.values.contains(where: { $0.profileID == selectedProfile.id })
    }
    var isSelectedSSHTerminalRunning: Bool {
        isSSHTerminalRunning(profileID: selectedProfile.id)
    }
    var selectedProfileHasSavedPassword: Bool {
        passwordStoredProfileIDs.contains(selectedProfile.id.uuidString)
    }
    var selectedProfileHasSavedGatewayPassword: Bool {
        gatewayPasswordStoredProfileIDs.contains(selectedProfile.id.uuidString)
    }
    var selectedProfileHasSavedSSHPassword: Bool {
        hasSavedSSHPassword(profileID: selectedProfile.id)
    }
    var selectedSSHPasswordRequiresUserPresence: Bool {
        sshPasswordRequiresUserPresence(profileID: selectedProfile.id)
    }
    func hasSavedSSHPassword(profileID: UUID) -> Bool {
        sshPasswordStoredProfileIDs.contains(profileID.uuidString)
    }
    func sshPasswordRequiresUserPresence(profileID: UUID) -> Bool {
        sshPasswordUserPresenceProfileIDs.contains(profileID.uuidString)
    }
    var selectedProfileHasSavedProxyPassword: Bool {
        KeychainService.passwordExists(
            reference: KeychainService.credentialReference(profileID: selectedProfile.id, kind: .proxy)
        )
    }
    var selectedSSHKeyRequiresUserPresence: Bool {
        sshKeyRequiresUserPresence(profileID: selectedProfile.id)
    }
    func sshKeyRequiresUserPresence(profileID: UUID) -> Bool {
        sshKeyUserPresenceProfileIDs.contains(profileID.uuidString)
    }
    var touchIDAvailable: Bool {
        KeychainService.touchIDAvailable
    }

    func hasSavedForwardingPassword(_ tunnelID: UUID) -> Bool {
        forwardingPasswordStoredIDs.contains(tunnelID.uuidString)
    }
    func forwardingPasswordRequiresUserPresence(_ tunnelID: UUID) -> Bool {
        forwardingPasswordUserPresenceIDs.contains(tunnelID.uuidString)
    }
    var sessionLogURL: URL? {
        guard selectedProfile.connectionType == .rdp else { return nil }
        return sessions[selectedProfile.id]?.logURL ?? lastSessionLogURLs[selectedProfile.id]
    }
    var runningSessions: [RDPSessionSummary] {
        sessions.values.sorted { $0.startedAt < $1.startedAt }
    }
    var favoriteRDPProfiles: [ConnectionProfile] {
        profiles.filter { $0.connectionType == .rdp && $0.isFavorite }
            .sorted { $0.friendlyName.localizedCaseInsensitiveCompare($1.friendlyName) == .orderedAscending }
    }
    var canReconnectSelectedProfile: Bool {
        selectedProfile.connectionType == .rdp
            && reconnectCandidateProfileIDs.contains(selectedProfile.id)
            && !isSelectedSessionRunning
    }

    var selectedSSHKey: SSHKeyRecord? {
        guard let keyID = selectedProfile.sshIdentityID else { return nil }
        return sshKeys.first(where: { $0.id == keyID })
    }

    func hasSavedSSHKeyPassphrase(keyID: UUID) -> Bool {
        NativeCloudWorkspace.current.isLegacy && sshKeyPassphraseStoredIDs.contains(keyID.uuidString)
    }

    func isSSHTunnelRunning(ruleID: UUID) -> Bool {
        managedSSHTunnels[ruleID]?.process.isRunning == true
    }

    func isIndependentSSHTunnelRunning(tunnelID: UUID) -> Bool {
        guard managedSSHTunnels[tunnelID]?.process.isRunning == true else { return false }
        return sshTunnels[tunnelID]?.profileID == Self.globalForwardingProfileID
    }

    func isProfileSSHTunnelRunning(ruleID: UUID, profileID: UUID) -> Bool {
        guard managedSSHTunnels[ruleID]?.process.isRunning == true else { return false }
        return sshTunnels[ruleID]?.profileID == profileID
    }

    func isSSHTunnelStopping(_ id: UUID) -> Bool {
        stoppingSSHTunnelIDs.contains(id)
    }

    func sshTunnelLogURL(for id: UUID) -> URL? {
        sshTunnels[id]?.logURL ?? lastSSHTunnelLogURLs[id]
    }

    func sshTunnelLogExcerpt(_ id: UUID, maximumCharacters: Int = 12_000) -> String {
        guard let url = sshTunnelLogURL(for: id),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "" }
        guard text.count > maximumCharacters else { return text }
        return String(text.suffix(maximumCharacters))
    }

    func isSSHTerminalRunning(profileID: UUID) -> Bool {
        terminalWorkspaces[profileID]?.hasRunningSession == true
            || sshTerminalSessions[profileID]?.isRunning == true
    }

    private func isRunningTerminalTab(
        connection: TerminalTabConnection,
        tabID: UUID
    ) -> Bool {
        terminalWorkspaces.values.contains { workspace in
            workspace.tabs.contains { tab in
                tab.id == tabID
                    && tab.connection == connection
                    && tab.session.isRunning
            }
        }
    }

    func terminalSession(profileID: UUID) -> TerminalSessionModel {
        if let existing = sshTerminalSessions[profileID] {
            return existing
        }
        let session = TerminalSessionModel()
        sshTerminalSessions[profileID] = session
        sshTerminalObservers[profileID] = session.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.objectWillChange.send()
            }
        }
        return session
    }

    func terminalWorkspace(
        profileID: UUID,
        primaryConnection: TerminalTabConnection? = nil
    ) -> TerminalWorkspaceModel {
        if let existing = terminalWorkspaces[profileID] {
            return existing
        }
        let workspace = TerminalWorkspaceModel(
            profileID: profileID,
            primarySession: terminalSession(profileID: profileID),
            primaryConnection: primaryConnection
        )
        terminalWorkspaces[profileID] = workspace
        terminalWorkspaceObservers[profileID] = workspace.objectWillChange.sink {
            [weak self] _ in
            Task { @MainActor [weak self] in
                self?.objectWillChange.send()
            }
        }
        return workspace
    }

    func globalTerminalWorkspace() -> TerminalWorkspaceModel {
        let initialConnection = profiles.first(where: { $0.connectionType != .rdp })
            .map { TerminalTabConnection.savedProfile($0.id) }
            ?? .custom(host: "", username: "")
        return terminalWorkspace(
            profileID: Self.globalTerminalWorkspaceID,
            primaryConnection: initialConnection
        )
    }

    func localTerminalWorkspace() -> TerminalWorkspaceModel {
        terminalWorkspace(
            profileID: Self.localTerminalWorkspaceID,
            primaryConnection: .local(
                workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path
            )
        )
    }

    func connectionCenterSnapshot(now: Date = Date()) -> ConnectionCenterSnapshot {
        _ = now
        var items: [ConnectionCenterItem] = []

        for session in runningSessions {
            let port = connectionCenterRDPPort(for: session.host)
            let resolution: String
            switch session.windowMode {
            case .fixedWindow:
                resolution = "\(session.windowWidth) × \(session.windowHeight)"
            case .dynamicWindow:
                resolution = UpdateLocalization.text(ru: "Динамическое окно", en: "Dynamic window")
            case .fullScreen:
                resolution = session.selectedDisplayIDs.isEmpty
                    ? UpdateLocalization.text(ru: "Полный экран", en: "Full screen")
                    : UpdateLocalization.text(ru: "Полный экран · \(session.selectedDisplayIDs.count) диспл.", en: "Full screen · \(session.selectedDisplayIDs.count) displays")
            }
            let gateway = session.gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let state: ConnectionCenterState
            if rdpReconnectProgress[session.id] != nil {
                state = .reconnecting
            } else {
                state = switch session.phase {
                case .starting: .connecting
                case .connected: .connected
                case .disconnecting: .stopping
                }
            }
            var routeRows = [ConnectionCenterDetailRow(label: "Тип", value: gateway.isEmpty ? UpdateLocalization.text(ru: "Прямое", en: "Direct") : "RD Gateway")]
            if !gateway.isEmpty {
                routeRows.append(ConnectionCenterDetailRow(label: "Gateway", value: gateway))
            }
            routeRows.append(ConnectionCenterDetailRow(label: "Target", value: session.host))
            items.append(
                ConnectionCenterItem(
                    source: .rdp(profileID: session.id),
                    kind: .rdp,
                    profileName: session.profileName,
                    userHost: connectionCenterUserHost(username: session.username, host: session.host),
                    port: port,
                    route: gateway.isEmpty ? nil : gateway,
                    authentication: UpdateLocalization.text(ru: "Пароль", en: "Password"),
                    state: state,
                    startedAt: session.startedAt,
                    errorMessage: rdpReconnectProgress[session.id]?.reason,
                    detailSections: [
                        ConnectionCenterDetailSection(
                            title: "Основное",
                            rows: [
                                ConnectionCenterDetailRow(label: "Профиль", value: session.profileName),
                                ConnectionCenterDetailRow(label: "Host", value: session.host),
                                ConnectionCenterDetailRow(label: "Port", value: port.map(String.init) ?? "—"),
                                ConnectionCenterDetailRow(label: "Протокол", value: "RDP"),
                                ConnectionCenterDetailRow(label: "Режим", value: session.windowMode.title),
                                ConnectionCenterDetailRow(label: "Разрешение", value: resolution)
                            ]
                        ),
                        ConnectionCenterDetailSection(
                            title: "Аутентификация",
                            rows: [
                                ConnectionCenterDetailRow(label: "Метод", value: UpdateLocalization.text(ru: "Пароль", en: "Password")),
                                ConnectionCenterDetailRow(label: "Пользователь", value: session.username.isEmpty ? "—" : session.username)
                            ]
                        ),
                        ConnectionCenterDetailSection(title: "Маршрут", rows: routeRows),
                        ConnectionCenterDetailSection(
                            title: "Сессия",
                            rows: [
                                ConnectionCenterDetailRow(label: "PID", value: String(session.processIdentifier)),
                                ConnectionCenterDetailRow(label: "Запущено", value: connectionCenterDate(session.startedAt)),
                                ConnectionCenterDetailRow(label: "Лог", value: session.logURL.lastPathComponent)
                            ]
                        )
                    ]
                )
            )
        }

        for (profileID, progress) in rdpReconnectProgress
        where managedSessions[profileID] == nil {
            guard let profile = profiles.first(where: {
                $0.id == profileID && $0.connectionType == .rdp
            }) else { continue }
            let gateway = profile.gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
            var rows = [
                ConnectionCenterDetailRow(label: "Профиль", value: profile.friendlyName),
                ConnectionCenterDetailRow(label: "Host", value: profile.host),
                ConnectionCenterDetailRow(label: "State", value: UpdateLocalization.text(ru: "Переподключение", en: "Reconnecting")),
                ConnectionCenterDetailRow(label: "Попытка", value: "\(progress.attempt)/\(progress.maximumAttempts)")
            ]
            if let countdown = progress.countdownText() {
                rows.append(ConnectionCenterDetailRow(label: "Следующая", value: countdown))
            }
            items.append(
                ConnectionCenterItem(
                    source: .rdp(profileID: profileID),
                    kind: .rdp,
                    profileName: profile.friendlyName,
                    userHost: connectionCenterUserHost(username: profile.username, host: profile.host),
                    port: connectionCenterRDPPort(for: profile.host),
                    route: gateway.isEmpty ? nil : gateway,
                    authentication: UpdateLocalization.text(ru: "Пароль", en: "Password"),
                    state: .reconnecting,
                    startedAt: nil,
                    errorMessage: progress.reason,
                    detailSections: [
                        ConnectionCenterDetailSection(title: "Smart Reconnect", rows: rows)
                    ]
                )
            )
        }

        let workspaceProfileIDs = Set(terminalWorkspaces.keys)
        for (workspaceID, workspace) in terminalWorkspaces {
            if workspaceID == Self.localTerminalWorkspaceID { continue }
            let scope: ConnectionCenterTerminalScope = workspaceID == Self.globalTerminalWorkspaceID
                ? .global
                : .profile(workspaceID)
            for tab in workspace.tabs where tab.session.isRunning || tab.session.reconnectProgress != nil {
                guard let fields = connectionCenterTerminalFields(tab: tab) else { continue }
                items.append(
                    ConnectionCenterItem(
                        source: .terminal(scope: scope, tabID: tab.id),
                        kind: .terminal,
                        profileName: fields.profileName,
                        userHost: connectionCenterUserHost(username: fields.username, host: fields.host),
                        port: fields.port,
                        route: fields.route,
                        authentication: fields.authentication,
                        state: connectionCenterTerminalState(tab.session),
                        startedAt: terminalStartedAt[tab.id],
                        errorMessage: tab.session.reconnectProgress?.reason,
                        detailSections: [
                            ConnectionCenterDetailSection(
                                title: "Основное",
                                rows: [
                                    ConnectionCenterDetailRow(label: "Профиль", value: fields.profileName),
                                    ConnectionCenterDetailRow(label: "Вкладка", value: tab.title),
                                    ConnectionCenterDetailRow(label: "Host", value: fields.host),
                                    ConnectionCenterDetailRow(label: "Port", value: String(fields.port)),
                                    ConnectionCenterDetailRow(label: "Протокол", value: "SSH")
                                ]
                            ),
                            ConnectionCenterDetailSection(
                                title: "Аутентификация",
                                rows: connectionCenterAuthenticationRows(
                                    method: fields.authentication,
                                    identityName: fields.identityName
                                )
                            ),
                            ConnectionCenterDetailSection(
                                title: "Маршрут",
                                rows: connectionCenterRouteRows(
                                    jumpHost: fields.jumpHost,
                                    proxy: fields.proxy
                                )
                            ),
                            ConnectionCenterDetailSection(
                                title: "Сессия",
                                rows: [
                                    ConnectionCenterDetailRow(label: "State", value: tab.session.phase.title),
                                    ConnectionCenterDetailRow(label: "Terminal", value: "\(tab.session.terminalColumns) × \(tab.session.terminalRows)")
                                ]
                            )
                        ]
                    )
                )
            }
        }

        for (profileID, session) in sshTerminalSessions
        where !workspaceProfileIDs.contains(profileID) && session.isRunning {
            guard let profile = profiles.first(where: { $0.id == profileID && $0.connectionType == .ssh }) else {
                continue
            }
            let route = connectionCenterProfileRoute(profile)
            let identityName = profile.sshIdentityID
                .flatMap { keyID in sshKeys.first(where: { $0.id == keyID })?.name }
            items.append(
                ConnectionCenterItem(
                    source: .terminal(scope: .profile(profileID), tabID: profileID),
                    kind: .terminal,
                    profileName: profile.friendlyName,
                    userHost: connectionCenterUserHost(username: profile.username, host: profile.host),
                    port: profile.sshPort,
                    route: route.summary,
                    authentication: profile.sshAuthenticationMode.title,
                    state: connectionCenterTerminalState(session),
                    startedAt: terminalStartedAt[profileID],
                    errorMessage: nil,
                    detailSections: [
                        ConnectionCenterDetailSection(
                            title: "Основное",
                            rows: [
                                ConnectionCenterDetailRow(label: "Профиль", value: profile.friendlyName),
                                ConnectionCenterDetailRow(label: "Host", value: profile.host),
                                ConnectionCenterDetailRow(label: "Port", value: String(profile.sshPort)),
                                ConnectionCenterDetailRow(label: "Протокол", value: "SSH")
                            ]
                        ),
                        ConnectionCenterDetailSection(
                            title: "Аутентификация",
                            rows: connectionCenterAuthenticationRows(
                                method: profile.sshAuthenticationMode.title,
                                identityName: identityName
                            )
                        ),
                        ConnectionCenterDetailSection(
                            title: "Маршрут",
                            rows: connectionCenterRouteRows(jumpHost: route.jumpHost, proxy: route.proxy)
                        ),
                        ConnectionCenterDetailSection(
                            title: "Сессия",
                            rows: [ConnectionCenterDetailRow(label: "State", value: session.phase.title)]
                        )
                    ]
                )
            )
        }

        for tab in sftpWorkspace.tabs {
            appendConnectionCenterSFTP(pane: tab.left, into: &items)
            appendConnectionCenterSFTP(pane: tab.right, into: &items)
        }

        for tunnel in sshTunnels.values.sorted(by: { $0.startedAt < $1.startedAt }) {
            let independent = tunnel.profileID == Self.globalForwardingProfileID
            let source: ConnectionCenterSource = independent
                ? .independentTunnel(tunnelID: tunnel.id)
                : .profileTunnel(profileID: tunnel.profileID, ruleID: tunnel.id)
            let route = connectionCenterRoute(
                jumpHost: tunnel.jumpHostDestination,
                proxyMode: tunnel.proxyMode,
                proxyHost: tunnel.proxyHost,
                proxyPort: tunnel.proxyPort
            )
            let destination: String = switch tunnel.rule.kind {
            case .dynamic:
                "SOCKS dynamic"
            case .local, .remote:
                "\(tunnel.rule.destinationHost):\(tunnel.rule.destinationPort)"
            }
            items.append(
                ConnectionCenterItem(
                    source: source,
                    kind: .forwarding,
                    profileName: tunnel.ruleName,
                    userHost: connectionCenterUserHost(username: tunnel.username, host: tunnel.host),
                    port: tunnel.port,
                    route: route.summary,
                    authentication: tunnel.authenticationMode.title,
                    state: stoppingSSHTunnelIDs.contains(tunnel.id)
                        ? .stopping
                        : (sshTunnelReconnectProgress[tunnel.id] != nil ? .reconnecting : .connected),
                    startedAt: tunnel.startedAt,
                    errorMessage: sshTunnelReconnectProgress[tunnel.id]?.reason,
                    detailSections: [
                        ConnectionCenterDetailSection(
                            title: "Основное",
                            rows: [
                                ConnectionCenterDetailRow(label: "Имя", value: tunnel.ruleName),
                                ConnectionCenterDetailRow(label: "Тип", value: tunnel.rule.kind.title),
                                ConnectionCenterDetailRow(label: "Ownership", value: independent ? UpdateLocalization.text(ru: "Независимый", en: "Independent") : UpdateLocalization.text(ru: "Профиль", en: "Profile")),
                                ConnectionCenterDetailRow(label: "SSH-профиль", value: tunnel.profileName),
                                ConnectionCenterDetailRow(label: "SSH-host", value: tunnel.host)
                            ]
                        ),
                        ConnectionCenterDetailSection(
                            title: "Маршрут",
                            rows: [
                                ConnectionCenterDetailRow(label: "Bind", value: "\(tunnel.rule.bindAddress):\(tunnel.rule.sourcePort)"),
                                ConnectionCenterDetailRow(label: "Назначение", value: destination)
                            ] + connectionCenterRouteRows(jumpHost: route.jumpHost, proxy: route.proxy)
                        ),
                        ConnectionCenterDetailSection(
                            title: "Аутентификация",
                            rows: connectionCenterAuthenticationRows(
                                method: tunnel.authenticationMode.title,
                                identityName: tunnel.identityName
                            )
                        ),
                        ConnectionCenterDetailSection(
                            title: "Сессия",
                            rows: [
                                ConnectionCenterDetailRow(label: "Запущено", value: connectionCenterDate(tunnel.startedAt)),
                                ConnectionCenterDetailRow(label: "Лог", value: tunnel.logURL.lastPathComponent)
                            ]
                        )
                    ]
                )
            )
        }

        for (ruleID, progress) in sshTunnelReconnectProgress
        where sshTunnels[ruleID] == nil {
            guard let tunnel = sshTunnelReconnectSummaries[ruleID] else { continue }
            let independent = tunnel.profileID == Self.globalForwardingProfileID
            let source: ConnectionCenterSource = independent
                ? .independentTunnel(tunnelID: tunnel.id)
                : .profileTunnel(profileID: tunnel.profileID, ruleID: tunnel.id)
            let route = connectionCenterRoute(
                jumpHost: tunnel.jumpHostDestination,
                proxyMode: tunnel.proxyMode,
                proxyHost: tunnel.proxyHost,
                proxyPort: tunnel.proxyPort
            )
            let destination: String = switch tunnel.rule.kind {
            case .dynamic:
                "SOCKS dynamic"
            case .local, .remote:
                "\(tunnel.rule.destinationHost):\(tunnel.rule.destinationPort)"
            }
            var reconnectRows = [
                ConnectionCenterDetailRow(label: "State", value: UpdateLocalization.text(ru: "Переподключение", en: "Reconnecting")),
                ConnectionCenterDetailRow(label: "Попытка", value: "\(progress.attempt)/\(progress.maximumAttempts)"),
                ConnectionCenterDetailRow(label: "Причина", value: progress.reason)
            ]
            if let countdown = progress.countdownText() {
                reconnectRows.append(ConnectionCenterDetailRow(label: "Следующая", value: countdown))
            }
            items.append(
                ConnectionCenterItem(
                    source: source,
                    kind: .forwarding,
                    profileName: tunnel.ruleName,
                    userHost: connectionCenterUserHost(username: tunnel.username, host: tunnel.host),
                    port: tunnel.port,
                    route: route.summary,
                    authentication: tunnel.authenticationMode.title,
                    state: .reconnecting,
                    startedAt: nil,
                    errorMessage: progress.reason,
                    detailSections: [
                        ConnectionCenterDetailSection(
                            title: "Основное",
                            rows: [
                                ConnectionCenterDetailRow(label: "Имя", value: tunnel.ruleName),
                                ConnectionCenterDetailRow(label: "Тип", value: tunnel.rule.kind.title),
                                ConnectionCenterDetailRow(label: "Ownership", value: independent ? UpdateLocalization.text(ru: "Независимый", en: "Independent") : UpdateLocalization.text(ru: "Профиль", en: "Profile")),
                                ConnectionCenterDetailRow(label: "SSH-host", value: tunnel.host),
                                ConnectionCenterDetailRow(label: "Назначение", value: destination)
                            ]
                        ),
                        ConnectionCenterDetailSection(title: "Smart Reconnect", rows: reconnectRows),
                        ConnectionCenterDetailSection(
                            title: "Маршрут",
                            rows: connectionCenterRouteRows(jumpHost: route.jumpHost, proxy: route.proxy)
                        )
                    ]
                )
            )
        }

        items.sort {
            let lhsDate = $0.startedAt ?? .distantPast
            let rhsDate = $1.startedAt ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return $0.profileName.localizedCaseInsensitiveCompare($1.profileName) == .orderedAscending
        }
        return ConnectionCenterSnapshot(items: items.map(localizeConnectionCenterItem))
    }

    private func localizeConnectionCenterItem(_ item: ConnectionCenterItem) -> ConnectionCenterItem {
        ConnectionCenterItem(
            source: item.source,
            kind: item.kind,
            profileName: item.profileName,
            userHost: item.userHost,
            port: item.port,
            route: item.route,
            authentication: item.authentication,
            state: item.state,
            startedAt: item.startedAt,
            errorMessage: item.errorMessage,
            detailSections: item.detailSections.map { section in
                ConnectionCenterDetailSection(
                    title: connectionCenterLabel(section.title),
                    rows: section.rows.map { row in
                        ConnectionCenterDetailRow(
                            label: connectionCenterLabel(row.label),
                            value: row.value
                        )
                    }
                )
            }
        )
    }

    private func connectionCenterLabel(_ label: String) -> String {
        switch label {
        case "Основное": UpdateLocalization.text(ru: "Основное", en: "General")
        case "Аутентификация": UpdateLocalization.text(ru: "Аутентификация", en: "Authentication")
        case "Маршрут": UpdateLocalization.text(ru: "Маршрут", en: "Route")
        case "Сессия": UpdateLocalization.text(ru: "Сессия", en: "Session")
        case "Тип": UpdateLocalization.text(ru: "Тип", en: "Type")
        case "Профиль": UpdateLocalization.text(ru: "Профиль", en: "Profile")
        case "Протокол": UpdateLocalization.text(ru: "Протокол", en: "Protocol")
        case "Режим": UpdateLocalization.text(ru: "Режим", en: "Mode")
        case "Разрешение": UpdateLocalization.text(ru: "Разрешение", en: "Resolution")
        case "Метод": UpdateLocalization.text(ru: "Метод", en: "Method")
        case "Пользователь": UpdateLocalization.text(ru: "Пользователь", en: "User")
        case "Запущено": UpdateLocalization.text(ru: "Запущено", en: "Started")
        case "Лог": UpdateLocalization.text(ru: "Лог", en: "Log")
        case "Попытка": UpdateLocalization.text(ru: "Попытка", en: "Attempt")
        case "Следующая": UpdateLocalization.text(ru: "Следующая", en: "Next attempt")
        case "Вкладка": UpdateLocalization.text(ru: "Вкладка", en: "Tab")
        case "Имя": UpdateLocalization.text(ru: "Имя", en: "Name")
        case "Назначение": UpdateLocalization.text(ru: "Назначение", en: "Destination")
        case "SSH-профиль": UpdateLocalization.text(ru: "SSH-профиль", en: "SSH profile")
        case "SSH-host": UpdateLocalization.text(ru: "SSH-host", en: "SSH host")
        case "Причина": UpdateLocalization.text(ru: "Причина", en: "Reason")
        case "Панель": UpdateLocalization.text(ru: "Панель", en: "Pane")
        case "Путь": UpdateLocalization.text(ru: "Путь", en: "Path")
        case "State": UpdateLocalization.text(ru: "Состояние", en: "State")
        case "Ownership": UpdateLocalization.text(ru: "Принадлежность", en: "Ownership")
        case "Transfers": UpdateLocalization.text(ru: "Передачи", en: "Transfers")
        case "Target": UpdateLocalization.text(ru: "Цель", en: "Target")
        case "Port": UpdateLocalization.text(ru: "Порт", en: "Port")
        case "Gateway": UpdateLocalization.text(ru: "Шлюз", en: "Gateway")
        case "Bind": UpdateLocalization.text(ru: "Привязка", en: "Bind")
        case "Terminal": UpdateLocalization.text(ru: "Терминал", en: "Terminal")
        case "Smart Reconnect": UpdateLocalization.text(ru: "Умное переподключение", en: "Smart Reconnect")
        default: label
        }
    }

    func refreshConnectionCenterRuntimeState() {
        checkSessionProcesses()
        checkSSHTunnelProcesses()
        objectWillChange.send()
    }

    func reconnectConnectionCenterSource(_ source: ConnectionCenterSource) {
        switch source {
        case let .rdp(profileID):
            reconnect(profileID: profileID)
        case let .terminal(scope, tabID):
            let workspaceID: UUID = switch scope {
            case let .profile(profileID): profileID
            case .global: Self.globalTerminalWorkspaceID
            }
            guard let workspace = terminalWorkspaces[workspaceID],
                  let tab = workspace.tabs.first(where: { $0.id == tabID })
            else { return }
            cancelTerminalSmartReconnect(tabID: tabID, session: tab.session)
            if !tab.session.isRunning {
                connectSSHTerminal(
                    connection: tab.connection,
                    tabID: tab.id,
                    session: tab.session
                )
                return
            }
            tab.session.stop()
            Task { @MainActor [weak self, weak session = tab.session] in
                guard let self, let session else { return }
                for _ in 0..<40 {
                    if !session.isRunning {
                        guard let current = workspace.tabs.first(where: { $0.id == tabID }) else {
                            return
                        }
                        self.connectSSHTerminal(
                            connection: current.connection,
                            tabID: current.id,
                            session: current.session
                        )
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                self.errorMessage = UpdateLocalization.text(ru: "SSH-сессия не успела завершиться для повторного подключения", en: "The SSH session did not stop in time to reconnect")
            }
        case let .profileTunnel(profileID, ruleID):
            restartProfileSSHTunnel(ruleID: ruleID, profileID: profileID)
        case let .independentTunnel(tunnelID):
            restartIndependentPortForward(tunnelID)
        case let .sftp(.pane(paneID)):
            guard let pane = sftpWorkspace.pane(id: paneID),
                  let settings = pane.session.settings else { return }
            pane.session.disconnect()
            pane.session.connect(settings)
        }
    }

    func disconnectConnectionCenterSource(_ source: ConnectionCenterSource) {
        switch source {
        case let .rdp(profileID):
            cancelRDPSmartReconnect(profileID)
            requestDisconnect(profileID: profileID, interruptionReason: nil)
        case let .terminal(scope, tabID):
            let workspaceID: UUID = switch scope {
            case let .profile(profileID): profileID
            case .global: Self.globalTerminalWorkspaceID
            }
            if let tab = terminalWorkspaces[workspaceID]?.tabs.first(where: { $0.id == tabID }) {
                tab.session.stop()
            } else if case let .profile(profileID) = scope {
                sshTerminalSessions[profileID]?.stop()
            }
        case let .sftp(.pane(paneID)):
            sftpWorkspace.pane(id: paneID)?.clear()
        case let .profileTunnel(_, ruleID):
            stopSSHTunnel(ruleID)
        case let .independentTunnel(tunnelID):
            stopSSHTunnel(tunnelID)
        }
    }

    @discardableResult
    func selectConnectionCenterTerminal(
        scope: ConnectionCenterTerminalScope,
        tabID: UUID
    ) -> UUID? {
        let workspaceID: UUID = switch scope {
        case let .profile(profileID): profileID
        case .global: Self.globalTerminalWorkspaceID
        }
        guard let workspace = terminalWorkspaces[workspaceID] else { return nil }
        if workspace.tabs.contains(where: { $0.id == tabID }) {
            workspace.selectedTabID = tabID
        }
        return workspaceID
    }

    func activateRDP(profileID: UUID) {
        guard let pid = managedSessions[profileID]?.connection.process.processIdentifier,
              let application = NSRunningApplication(processIdentifier: pid)
        else { return }
        _ = application.activate()
    }

    private struct ConnectionCenterTerminalFields {
        let profileName: String
        let host: String
        let username: String
        let port: Int
        let authentication: String
        let identityName: String?
        let route: String?
        let jumpHost: String?
        let proxy: String?
    }

    private func connectionCenterTerminalFields(
        tab: TerminalWorkspaceTab
    ) -> ConnectionCenterTerminalFields? {
        if let settings = terminalRuntimeSettings[tab.id] {
            let route = connectionCenterRoute(settings: settings)
            return ConnectionCenterTerminalFields(
                profileName: settings.profileName,
                host: settings.host,
                username: settings.username,
                port: settings.port,
                authentication: settings.authenticationMode.title,
                identityName: settings.identity?.name,
                route: route.summary,
                jumpHost: route.jumpHost,
                proxy: route.proxy
            )
        }

        switch tab.connection.kind {
        case .savedProfile:
            guard let profileID = tab.connection.profileID,
                  let profile = profiles.first(where: { $0.id == profileID && $0.connectionType == .ssh })
            else { return nil }
            let route = connectionCenterProfileRoute(profile)
            return ConnectionCenterTerminalFields(
                profileName: profile.friendlyName,
                host: profile.host,
                username: profile.username,
                port: profile.sshPort,
                authentication: profile.sshAuthenticationMode.title,
                identityName: profile.sshIdentityID.flatMap { keyID in
                    sshKeys.first(where: { $0.id == keyID })?.name
                },
                route: route.summary,
                jumpHost: route.jumpHost,
                proxy: route.proxy
            )
        case .custom:
            let host = tab.connection.normalizedHost
            guard !host.isEmpty else { return nil }
            let authentication = tab.connection.authenticationMode ?? .automatic
            let identityName = tab.connection.identityID.flatMap { keyID in
                sshKeys.first(where: { $0.id == keyID })?.name
            }
            let jumpHost: String? = tab.connection.jumpHostProfileID.flatMap { jumpID in
                guard let jump = profiles.first(where: {
                    $0.id == jumpID && $0.connectionType == .ssh
                }) else { return nil }
                let user = jump.username.trimmingCharacters(in: .whitespacesAndNewlines)
                let destination = user.isEmpty ? jump.host : "\(user)@\(jump.host)"
                return jump.sshPort == 22 ? destination : "\(destination):\(jump.sshPort)"
            }
            let route = connectionCenterRoute(jumpHost: jumpHost, proxy: nil)
            return ConnectionCenterTerminalFields(
                profileName: tab.title,
                host: host,
                username: tab.connection.normalizedUsername,
                port: tab.connection.port,
                authentication: authentication.title,
                identityName: identityName,
                route: route.summary,
                jumpHost: route.jumpHost,
                proxy: route.proxy
            )
        case .telnet:
            return ConnectionCenterTerminalFields(
                profileName: tab.title,
                host: tab.connection.normalizedHost,
                username: "",
                port: tab.connection.port,
                authentication: UpdateLocalization.text(ru: "Без шифрования", en: "Unencrypted"),
                identityName: nil,
                route: "Telnet",
                jumpHost: nil,
                proxy: nil
            )
        case .serial:
            return ConnectionCenterTerminalFields(
                profileName: tab.title,
                host: tab.connection.serialDevicePath ?? "Serial",
                username: "",
                port: 0,
                authentication: "Serial",
                identityName: nil,
                route: tab.connection.serialBaudRate.map { "\($0) baud" },
                jumpHost: nil,
                proxy: nil
            )
        case .local:
            return nil
        }
    }

    private func appendConnectionCenterSFTP(
        pane: SFTPWorkspacePane,
        into items: inout [ConnectionCenterItem]
    ) {
        let session = pane.session
        guard pane.kind == .remote,
              let settings = session.settings,
              session.connectionState != .disconnected
        else { return }
        let route = connectionCenterRoute(settings: settings)
        let state: ConnectionCenterState = switch session.connectionState {
        case .disconnected: .disconnected
        case .connecting: .connecting
        case .connected: .connected
        case .error: .error
        }
        items.append(
            ConnectionCenterItem(
                source: .sftp(scope: .pane(pane.id)),
                kind: .sftp,
                profileName: settings.profileName,
                userHost: connectionCenterUserHost(
                    username: settings.username,
                    host: settings.host
                ),
                port: settings.port,
                route: route.summary,
                authentication: settings.authenticationMode.title,
                state: state,
                startedAt: session.connectedAt,
                errorMessage: session.lastErrorMessage,
                detailSections: [
                    ConnectionCenterDetailSection(
                        title: "Основное",
                        rows: [
                            ConnectionCenterDetailRow(
                                label: "Профиль",
                                value: settings.profileName
                            ),
                            ConnectionCenterDetailRow(label: "Панель", value: pane.title),
                            ConnectionCenterDetailRow(label: "Host", value: settings.host),
                            ConnectionCenterDetailRow(
                                label: "Port",
                                value: String(settings.port)
                            ),
                            ConnectionCenterDetailRow(
                                label: "Путь",
                                value: session.remote.currentPath
                            ),
                            ConnectionCenterDetailRow(
                                label: "Transfers",
                                value: String(session.transfers.activeCount)
                            )
                        ]
                    ),
                    ConnectionCenterDetailSection(
                        title: "Аутентификация",
                        rows: connectionCenterAuthenticationRows(
                            method: settings.authenticationMode.title,
                            identityName: settings.identity?.name
                        )
                    ),
                    ConnectionCenterDetailSection(
                        title: "Маршрут",
                        rows: connectionCenterRouteRows(
                            jumpHost: route.jumpHost,
                            proxy: route.proxy
                        )
                    )
                ]
            )
        )
    }

    private func connectionCenterTerminalState(
        _ session: TerminalSessionModel
    ) -> ConnectionCenterState {
        if session.reconnectProgress != nil { return .reconnecting }
        switch session.phase {
        case .starting:
            return .connecting
        case .running:
            return .connected
        case .stopping:
            return .stopping
        case .idle, .finished:
            return .disconnected
        }
    }

    private func connectionCenterRDPPort(for host: String) -> Int? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("["),
           let closing = trimmed.lastIndex(of: "]"),
           closing < trimmed.index(before: trimmed.endIndex) {
            let suffix = trimmed[trimmed.index(after: closing)...]
            if suffix.hasPrefix(":"),
               let port = Int(suffix.dropFirst()),
               (1...65_535).contains(port) {
                return port
            }
            return 3389
        }
        let colonCount = trimmed.filter { $0 == ":" }.count
        if colonCount == 1,
           let separator = trimmed.lastIndex(of: ":"),
           let port = Int(trimmed[trimmed.index(after: separator)...]),
           (1...65_535).contains(port) {
            return port
        }
        return colonCount == 0 ? 3389 : nil
    }

    private func connectionCenterUserHost(username: String, host: String) -> String {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty ? host : "\(user)@\(host)"
    }

    private func connectionCenterDate(_ date: Date) -> String {
        UpdateLocalization.dateTime(date)
    }

    private func connectionCenterAuthenticationRows(
        method: String,
        identityName: String?
    ) -> [ConnectionCenterDetailRow] {
        var rows = [ConnectionCenterDetailRow(label: "Метод", value: method)]
        if let identityName, !identityName.isEmpty {
            rows.append(ConnectionCenterDetailRow(label: "SSH ID", value: identityName))
        }
        return rows
    }

    private func connectionCenterProfileRoute(
        _ profile: ConnectionProfile
    ) -> (summary: String?, jumpHost: String?, proxy: String?) {
        let jumpHost: String? = profile.sshJumpHostProfileID.flatMap { jumpID in
            guard let jump = profiles.first(where: { $0.id == jumpID && $0.connectionType == .ssh }) else {
                return nil
            }
            let user = jump.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let destination = user.isEmpty ? jump.host : "\(user)@\(jump.host)"
            return jump.sshPort == 22 ? destination : "\(destination):\(jump.sshPort)"
        }
        let proxy: String? = profile.sshProxyMode == .none
            ? nil
            : "\(profile.sshProxyMode.title) · \(profile.sshProxyHost):\(profile.sshProxyPort)"
        return connectionCenterRoute(jumpHost: jumpHost, proxy: proxy)
    }

    private func connectionCenterRoute(
        settings: SSHConnectionSettings
    ) -> (summary: String?, jumpHost: String?, proxy: String?) {
        connectionCenterRoute(
            jumpHost: settings.jumpHostDestination,
            proxyMode: settings.proxyMode,
            proxyHost: settings.proxyHost,
            proxyPort: settings.proxyPort
        )
    }

    private func connectionCenterRoute(
        jumpHost: String?,
        proxyMode: SSHProxyMode,
        proxyHost: String,
        proxyPort: Int
    ) -> (summary: String?, jumpHost: String?, proxy: String?) {
        let proxy = proxyMode == .none
            ? nil
            : "\(proxyMode.title) · \(proxyHost):\(proxyPort)"
        return connectionCenterRoute(jumpHost: jumpHost, proxy: proxy)
    }

    private func connectionCenterRoute(
        jumpHost: String?,
        proxy: String?
    ) -> (summary: String?, jumpHost: String?, proxy: String?) {
        let normalizedJump = jumpHost?.trimmingCharacters(in: .whitespacesAndNewlines)
        let jump = normalizedJump?.isEmpty == false ? normalizedJump : nil
        let normalizedProxy = proxy?.trimmingCharacters(in: .whitespacesAndNewlines)
        let proxyValue = normalizedProxy?.isEmpty == false ? normalizedProxy : nil
        let summary: String?
        switch (proxyValue, jump) {
        case let (.some(proxyValue), .some(jump)):
            summary = "\(proxyValue) → \(jump)"
        case let (.some(proxyValue), .none):
            summary = proxyValue
        case let (.none, .some(jump)):
            summary = jump
        case (.none, .none):
            summary = nil
        }
        return (summary, jump, proxyValue)
    }

    private func connectionCenterRouteRows(
        jumpHost: String?,
        proxy: String?
    ) -> [ConnectionCenterDetailRow] {
        var rows: [ConnectionCenterDetailRow] = []
        if let proxy, !proxy.isEmpty {
            rows.append(ConnectionCenterDetailRow(label: "Proxy", value: proxy))
        }
        if let jumpHost, !jumpHost.isEmpty {
            rows.append(ConnectionCenterDetailRow(label: "Jump Host", value: jumpHost))
        }
        if rows.isEmpty {
            rows.append(ConnectionCenterDetailRow(label: "Маршрут", value: UpdateLocalization.text(ru: "Прямое", en: "Direct")))
        }
        return rows
    }

    func consumeSSHConsoleNavigationRequest() {
        requestedSSHConsoleProfileID = nil
    }

    var cameraSelectionToken: String {
        switch selectedProfile.cameraSelectionMode {
        case .builtIn:
            CameraSelectionToken.builtIn
        case .automatic:
            CameraSelectionToken.automatic
        case .specific:
            selectedProfile.cameraDeviceID.map(CameraSelectionToken.device)
                ?? CameraSelectionToken.builtIn
        }
    }

    var selectedCameraUnavailable: Bool {
        guard selectedProfile.cameraSelectionMode == .specific,
              let id = selectedProfile.cameraDeviceID
        else { return false }
        return !cameras.contains(where: { $0.id == id })
    }

    var cameraSelectionDescription: String {
        switch selectedProfile.cameraSelectionMode {
        case .builtIn:
            if let camera = cameras.first(where: { $0.kind == .builtIn }) {
                return UpdateLocalization.text(
                    ru: "\(camera.name) · встроенная",
                    en: "\(camera.name) · built-in"
                )
            }
            return UpdateLocalization.text(
                ru: "Встроенная камера не обнаружена · будет выбрана доступная",
                en: "Built-in camera not found · an available camera will be selected"
            )
        case .automatic:
            return UpdateLocalization.text(
                ru: "macOS выберет системную камеру",
                en: "macOS will select the system camera"
            )
        case .specific:
            guard let id = selectedProfile.cameraDeviceID else {
                return UpdateLocalization.text(
                    ru: "Устройство не выбрано · будет использована встроенная камера",
                    en: "No device selected · the built-in camera will be used"
                )
            }
            if let camera = cameras.first(where: { $0.id == id }) {
                return camera.displayName
            }
            let savedName = selectedProfile.cameraDeviceName
                ?? UpdateLocalization.text(ru: "Сохранённая камера", en: "Saved camera")
            return UpdateLocalization.text(
                ru: "\(savedName) · сейчас недоступна, будет использована встроенная",
                en: "\(savedName) · currently unavailable; the built-in camera will be used"
            )
        }
    }

    var profileGroupNames: [String] {
        Array(Set(profiles.map { $0.group.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var profileTagNames: [String] {
        var namesByFoldedValue: [String: String] = [:]
        for tag in profiles.flatMap(\.tags) {
            let normalized = Self.normalizedProfileTagName(tag)
            guard !normalized.isEmpty else { continue }
            let folded = normalized.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            namesByFoldedValue[folded] = namesByFoldedValue[folded] ?? normalized
        }
        return namesByFoldedValue.values.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    nonisolated static func normalizedProfileTagName(_ value: String) -> String {
        let words = value
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        return String(words.joined(separator: " ").prefix(32))
    }

    @discardableResult
    func addProfileTag(_ rawName: String, to profileID: UUID) -> Bool {
        let name = Self.normalizedProfileTagName(rawName)
        guard !name.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == profileID })
        else { return false }
        guard !profiles[index].tags.contains(where: {
            $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else { return false }
        profiles[index].tags.append(name)
        profiles[index].tags.sort {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        statusMessage = UpdateLocalization.text(ru: "Тег «\(name)» добавлен", en: "Tag “\(name)” added")
        return true
    }

    func removeProfileTag(_ name: String, from profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].tags.removeAll {
            $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let availableTags = profileTagNames
        profileTagFilter = Set(profileTagFilter.filter { selectedTag in
            availableTags.contains {
                $0.compare(
                    selectedTag,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ) == .orderedSame
            }
        })
        statusMessage = UpdateLocalization.text(ru: "Тег «\(name)» удалён из профиля", en: "Tag “\(name)” removed from profile")
    }

    func renameProfileTag(_ oldName: String, to rawNewName: String) {
        let newName = Self.normalizedProfileTagName(rawNewName)
        guard !newName.isEmpty else { return }
        for index in profiles.indices {
            guard profiles[index].tags.contains(where: {
                $0.compare(oldName, options: [.caseInsensitive, .diacriticInsensitive])
                    == .orderedSame
            }) else { continue }
            profiles[index].tags.removeAll {
                $0.compare(oldName, options: [.caseInsensitive, .diacriticInsensitive])
                    == .orderedSame
                    || $0.compare(newName, options: [.caseInsensitive, .diacriticInsensitive])
                    == .orderedSame
            }
            profiles[index].tags.append(newName)
            profiles[index].tags.sort {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        }
        if profileTagFilter.contains(oldName) {
            profileTagFilter.remove(oldName)
            profileTagFilter.insert(newName)
        }
        statusMessage = UpdateLocalization.text(ru: "Тег «\(oldName)» переименован в «\(newName)»", en: "Tag “\(oldName)” renamed to “\(newName)”")
    }

    func deleteProfileTag(_ name: String) {
        for index in profiles.indices {
            profiles[index].tags.removeAll {
                $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive])
                    == .orderedSame
            }
        }
        profileTagFilter.remove(name)
        statusMessage = UpdateLocalization.text(ru: "Тег «\(name)» удалён", en: "Tag “\(name)” deleted")
    }

    func toggleProfileTagFilter(_ name: String) {
        if profileTagFilter.contains(name) {
            profileTagFilter.remove(name)
        } else {
            profileTagFilter.insert(name)
        }
    }

    func setProfileGroup(profileID: UUID, group: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].group = SelectiveRemoteHostFolderPath.normalize(group)
        statusMessage = profiles[index].group.isEmpty
            ? UpdateLocalization.text(
                ru: "Host перемещён в «Без папки»",
                en: "Host moved to No Folder"
            )
            : UpdateLocalization.text(
                ru: "Host перемещён в папку «\(profiles[index].group)»",
                en: "Host moved to “\(profiles[index].group)”"
            )
    }

    func moveProfile(
        profileID: UUID,
        toFolder rawFolder: String,
        before targetID: UUID? = nil
    ) {
        let folder = SelectiveRemoteHostFolderPath.normalize(rawFolder)
        guard let updated = SelectiveRemoteHostOrder.move(
            profiles: profiles, profileID: profileID,
            toFolder: folder, before: targetID
        ) else { return }
        profiles = updated
        profileSortMode = .manual
        statusMessage = folder.isEmpty
            ? UpdateLocalization.text(ru: "Host перемещён без папки", en: "Host moved to No Folder")
            : UpdateLocalization.text(
                ru: "Host перемещён в «\(folder)»",
                en: "Host moved to “\(folder)”"
            )
    }

    @discardableResult
    func moveProfileFolder(
        _ folder: String, toParent parent: String, before target: String? = nil
    ) -> Bool {
        guard let updated = try? SelectiveRemoteHostFolderOrganizer.move(
            profiles: profiles, folder: folder, toParent: parent, before: target
        ), updated != profiles else { return false }
        profiles = updated
        profileSortMode = .manual
        return true
    }

    var profileGroups: [ProfileGroupSection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [ConnectionProfile]
        let tagFiltered = profiles.filter { profile in
            guard !profileTagFilter.isEmpty else { return true }
            let foldedTags = Set(profile.tags.map {
                $0.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
            })
            let foldedFilter = Set(profileTagFilter.map {
                $0.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
            })
            return foldedFilter.isSubset(of: foldedTags)
        }
        if query.isEmpty {
            filtered = tagFiltered
        } else {
            filtered = tagFiltered.filter { profile in
                profile.friendlyName.localizedCaseInsensitiveContains(query)
                    || profile.host.localizedCaseInsensitiveContains(query)
                    || profile.username.localizedCaseInsensitiveContains(query)
                    || profile.group.localizedCaseInsensitiveContains(query)
                    || profile.tags.contains {
                        $0.localizedCaseInsensitiveContains(query)
                    }
                    || profile.connectionType.title.localizedCaseInsensitiveContains(query)
            }
        }
        let grouped = Dictionary(grouping: filtered) { profile -> ProfileGroupSection.ID in
            let value = profile.group.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? .ungrouped : .named(value)
        }
        let order = SelectiveRemoteHostFolderOrganizer.Order(profiles: filtered)
        return grouped.keys.sorted { lhs, rhs in
            switch (lhs, rhs) {
            case (.ungrouped, .ungrouped):
                return false
            case (.ungrouped, _):
                return true
            case (_, .ungrouped):
                return false
            case let (.named(left), .named(right)):
                return order.precedes(left, right)
            }
        }.map { group in
            let name: String
            switch group {
            case .ungrouped:
                name = UpdateLocalization.text(ru: "Без группы", en: "No Group")
            case let .named(value):
                name = value
            }
            return ProfileGroupSection(id: group, name: name, profiles: sortProfiles(grouped[group] ?? []))
        }
    }

    var profileFolderRoots: [SelectiveRemoteProfileFolderNode] {
        SelectiveRemoteProfileFolderNode.roots(from: profileGroups)
    }

    var profileOutlineItems: [SelectiveRemoteProfileOutlineItem] {
        SelectiveRemoteProfileOutlineItem.roots(from: profileFolderRoots)
    }

    func isSessionRunning(profileID: UUID) -> Bool {
        sessions[profileID] != nil
    }

    func updateSelectedProfile(_ updated: ConnectionProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == updated.id }),
              profiles[index] != updated
        else { return }
        profiles[index] = updated
    }

    func mutateSelectedProfile(_ update: (inout ConnectionProfile) -> Void) {
        guard let index = profiles.firstIndex(where: { $0.id == selectedProfileID }) else { return }
        var updated = profiles[index]
        update(&updated)
        guard updated != profiles[index] else { return }
        profiles[index] = updated
    }

    func selectProfile(_ id: UUID) {
        selectedProfileID = id
        if let session = sessions[id] {
            statusMessage = session.phase.localizedTitle()
        } else if let profile = profiles.first(where: { $0.id == id }) {
            statusMessage = UpdateLocalization.text(ru: "\(profile.connectionType.title)-профиль выбран", en: "\(profile.connectionType.title) profile selected")
        }
    }

    func addProfile(connectionType: ConnectionType = .rdp) {
        var profile = ConnectionProfile(connectionType: connectionType)
        profile.sortIndex = (profiles.map(\.sortIndex).max() ?? -1) + 1
        if connectionType == .rdp {
            configureDefaultDisplays(for: &profile)
        }
        profiles.append(profile)
        selectedProfileID = profile.id
        statusMessage = UpdateLocalization.text(ru: "Создан новый \(connectionType.title)-профиль", en: "New \(connectionType.title) profile created")
    }

    @discardableResult
    func importSSHConfigHost(_ host: SSHConfigHost) -> UUID? {
        let alias = host.alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty else { return nil }
        if let existing = profiles.first(where: {
            $0.connectionType == .ssh
                && $0.host.caseInsensitiveCompare(alias) == .orderedSame
        }) {
            selectedProfileID = existing.id
            statusMessage = UpdateLocalization.text(ru: "SSH Host «\(alias)» уже есть в подключениях", en: "SSH Host “\(alias)” is already in Connections")
            return existing.id
        }

        var profile = ConnectionProfile(connectionType: .ssh)
        profile.friendlyName = alias
        // Сохраняем alias, а не HostName: системный OpenSSH продолжает применять
        // Include, IdentityFile, Match, ProxyJump и другие параметры ~/.ssh/config.
        profile.host = alias
        profile.username = host.user
        profile.sshPort = host.port
        profile.sshAuthenticationMode = .agent
        profiles.append(profile)
        selectedProfileID = profile.id
        statusMessage = UpdateLocalization.text(ru: "Импортирован SSH Host «\(alias)» из ~/.ssh/config", en: "SSH Host “\(alias)” imported from ~/.ssh/config")
        errorMessage = nil
        return profile.id
    }

    func toggleFavorite(profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].isFavorite.toggle()
        statusMessage = profiles[index].isFavorite
            ? UpdateLocalization.text(ru: "«\(profiles[index].friendlyName)» добавлен в избранное", en: "“\(profiles[index].friendlyName)” added to Favorites")
            : UpdateLocalization.text(ru: "«\(profiles[index].friendlyName)» удалён из избранного", en: "“\(profiles[index].friendlyName)” removed from Favorites")
    }

    @discardableResult
    func saveManualSSHProfile(
        host: String,
        username: String,
        port: Int,
        name: String,
        password: String = ""
    ) -> UUID? {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedHost.isEmpty, (1...65535).contains(port) else {
            errorMessage = UpdateLocalization.text(ru: "Укажите корректный SSH-адрес и порт", en: "Enter a valid SSH address and port")
            return nil
        }
        let normalizedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveUser = normalizedUser.isEmpty ? "root" : normalizedUser
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        var profile = ConnectionProfile(connectionType: .ssh)
        profile.friendlyName = normalizedName.isEmpty ? normalizedHost : normalizedName
        profile.host = normalizedHost
        profile.username = effectiveUser
        profile.sshPort = port
        profile.sshAuthenticationMode = password.isEmpty ? .automatic : .password
        profiles.append(profile)

        if !password.isEmpty {
            do {
                try KeychainService.savePassword(password, profileID: profile.id, kind: .ssh)
                setPasswordStored(true, profileID: profile.id, kind: .ssh)
            } catch {
                profiles.removeAll { $0.id == profile.id }
                errorMessage = error.localizedDescription
                return nil
            }
        }

        statusMessage = UpdateLocalization.text(ru: "SSH-подключение «\(profile.friendlyName)» сохранено", en: "SSH connection “\(profile.friendlyName)” saved")
        errorMessage = nil
        return profile.id
    }

    @discardableResult
    func saveQuickConnectSSHProfile(_ request: QuickConnectSSHRequest) -> UUID? {
        let target = request.target
        guard !target.host.isEmpty, (1...65_535).contains(target.port) else {
            errorMessage = UpdateLocalization.text(ru: "Укажите корректный SSH-адрес и порт", en: "Enter a valid SSH address and port")
            return nil
        }
        do {
            try SSHService.validateHost(SSHService.normalizedHost(target.host))
            try SSHService.validateUsername(target.username)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
        if (request.authenticationMode == .key || request.authenticationMode == .touchIDKey),
           request.identityID == nil {
            errorMessage = UpdateLocalization.text(ru: "Для выбранного способа входа укажите SSH ID", en: "Select an SSH ID for this authentication method")
            return nil
        }
        if request.authenticationMode == .touchIDKey,
           let identityID = request.identityID,
           let identity = sshKeys.first(where: { $0.id == identityID }),
           !SSHKeyService.isTouchIDCompatible(identity) {
            errorMessage = UpdateLocalization.text(ru: "Touch ID Key использует только ECDSA-ключи", en: "Touch ID Key supports ECDSA keys only")
            return nil
        }
        if let identityID = request.identityID,
           !sshKeys.contains(where: { $0.id == identityID }) {
            errorMessage = UpdateLocalization.text(ru: "Выбранный SSH ID больше недоступен", en: "The selected SSH ID is no longer available")
            return nil
        }
        if let jumpID = request.jumpHostProfileID,
           !profiles.contains(where: { $0.id == jumpID && $0.connectionType == .ssh }) {
            errorMessage = UpdateLocalization.text(ru: "Выбранный Jump Host больше недоступен", en: "The selected Jump Host is no longer available")
            return nil
        }

        var profile = ConnectionProfile(connectionType: .ssh)
        let requestedName = request.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.friendlyName = requestedName.isEmpty ? target.destination : requestedName
        profile.host = target.host
        profile.username = target.username
        profile.sshPort = target.port
        profile.sshAuthenticationMode = request.authenticationMode
        profile.sshIdentityID = request.identityID
        profile.sshJumpHostProfileID = request.jumpHostProfileID
        profiles.append(profile)

        let password = request.password
        if !password.isEmpty,
           request.authenticationMode == .password || request.authenticationMode == .automatic {
            do {
                try KeychainService.savePassword(password, profileID: profile.id, kind: .ssh)
                setPasswordStored(true, profileID: profile.id, kind: .ssh)
            } catch {
                profiles.removeAll { $0.id == profile.id }
                errorMessage = error.localizedDescription
                return nil
            }
        }

        selectedProfileID = profile.id
        statusMessage = UpdateLocalization.text(ru: "SSH-подключение «\(profile.friendlyName)» сохранено", en: "SSH connection “\(profile.friendlyName)” saved")
        errorMessage = nil
        return profile.id
    }

    func duplicateSelectedProfile() {
        guard var copy = selectedProfileOrNil else { return }
        copy.id = UUID()
        copy.friendlyName += " — копия"
        copy.isFavorite = false
        copy.createdAt = Date()
        copy.lastConnectedAt = nil
        copy.portForwards = copy.portForwards.map { rule in
            var value = rule
            value.id = UUID()
            return value
        }
        profiles.append(copy)
        selectedProfileID = copy.id
        statusMessage = UpdateLocalization.text(ru: "Профиль скопирован без паролей", en: "Profile copied without passwords")
    }

    func deleteSelectedProfile() {
        guard let id = selectedProfileID else { return }
        guard !isSessionRunning(profileID: id),
              !isSSHTerminalRunning(profileID: id),
              !sshTunnels.values.contains(where: { $0.profileID == id })
        else {
            errorMessage = SelectiveRemoteAppError.activeProfileDeletion.localizedDescription
            return
        }
        do {
            try deleteProfilePasswords(id)
        } catch {
            errorMessage = SelectiveRemoteAppError.profileKeychainDeletionFailed.localizedDescription
            return
        }
        setPasswordStored(false, profileID: id, kind: .rdp)
        setPasswordStored(false, profileID: id, kind: .gateway)
        setPasswordStored(false, profileID: id, kind: .ssh)
        reconnectCandidateProfileIDs.remove(id)
        rdpStableAutomaticTopologyOrigins.removeValue(forKey: id)
        sshTerminalSessions.removeValue(forKey: id)
        sshTerminalObservers.removeValue(forKey: id)
        terminalWorkspaces.removeValue(forKey: id)
        terminalWorkspaceObservers.removeValue(forKey: id)
        workspaceDefaults.removeObject(
            forKey: NativeStorageMigration.workspaceKey(for: id)
        )
        profiles.removeAll { $0.id == id }
        if profiles.isEmpty {
            var replacement = ConnectionProfile()
            configureDefaultDisplays(for: &replacement)
            profiles = [replacement]
        }
        selectedProfileID = profiles.first?.id
        statusMessage = UpdateLocalization.text(ru: "Профиль удалён", en: "Profile deleted")
    }

    func toggleFavorite() {
        mutateSelectedProfile { $0.isFavorite.toggle() }
    }

    func refreshDisplays() {
        refreshDisplays(configureEmptyProfile: true)
    }

    func refreshCameras() {
        refreshCameras(announce: true)
    }

    func setCameraSelectionToken(_ token: String) {
        mutateSelectedProfile { profile in
            switch token {
            case CameraSelectionToken.builtIn:
                profile.cameraSelectionMode = .builtIn
                profile.cameraDeviceID = nil
                profile.cameraDeviceName = nil
            case CameraSelectionToken.automatic:
                profile.cameraSelectionMode = .automatic
                profile.cameraDeviceID = nil
                profile.cameraDeviceName = nil
            default:
                guard let id = CameraSelectionToken.deviceID(from: token),
                      let device = cameras.first(where: { $0.id == id })
                else { return }
                profile.cameraSelectionMode = .specific
                profile.cameraDeviceID = device.id
                profile.cameraDeviceName = device.name
            }
        }
        statusMessage = UpdateLocalization.text(ru: "Камера: \(cameraSelectionDescription)", en: "Camera: \(cameraSelectionDescription)")
    }

    func forgetUnavailableDisplays() {
        let availableIDs = Set(displays.map(\.id))
        mutateSelectedProfile { profile in
            profile.selectedDisplayIDs.formIntersection(availableIDs)
            profile.virtualDisplayOrigins = profile.virtualDisplayOrigins.filter {
                availableIDs.contains($0.key)
            }
            if let primary = profile.primaryDisplayID,
               !profile.selectedDisplayIDs.contains(primary) {
                profile.primaryDisplayID = displays.first(where: {
                    profile.selectedDisplayIDs.contains($0.id)
                })?.id
            }
        }
        reconnectCandidateProfileIDs.remove(selectedProfile.id)
        statusMessage = UpdateLocalization.text(ru: "Недоступные мониторы удалены из профиля", en: "Unavailable monitors removed from profile")
    }

    func toggleSelection(_ display: DisplayDescriptor) {
        mutateSelectedProfile { profile in
            if profile.selectedDisplayIDs.contains(display.id) {
                profile.selectedDisplayIDs.remove(display.id)
                profile.virtualDisplayOrigins.removeValue(forKey: display.id)
                if profile.primaryDisplayID == display.id {
                    profile.primaryDisplayID = displays.first(where: {
                        profile.selectedDisplayIDs.contains($0.id)
                    })?.id
                }
            } else {
                if profile.displayLayoutMode == .custom && profile.virtualDisplayOrigins.isEmpty {
                    let existing = VirtualTopologyMapper.layout(
                        displays: displays,
                        selectedIDs: profile.selectedDisplayIDs,
                        primaryID: profile.primaryDisplayID,
                        mode: .automatic,
                        customOrigins: [:]
                    )
                    profile.virtualDisplayOrigins = VirtualTopologyMapper.origins(from: existing)
                }
                profile.selectedDisplayIDs.insert(display.id)
                if profile.primaryDisplayID == nil { profile.primaryDisplayID = display.id }
                if profile.displayLayoutMode == .custom {
                    let existing = VirtualTopologyMapper.layout(
                        displays: displays,
                        selectedIDs: profile.selectedDisplayIDs.subtracting([display.id]),
                        primaryID: profile.primaryDisplayID,
                        mode: .custom,
                        customOrigins: profile.virtualDisplayOrigins
                    )
                    let nextX = existing.map(\.virtualFrame.maxX).max() ?? 0
                    profile.virtualDisplayOrigins[display.id] = VirtualDisplayPosition(
                        x: Int(nextX.rounded()),
                        y: 0
                    )
                }
            }
        }
    }

    func setPrimary(_ display: DisplayDescriptor) {
        mutateSelectedProfile { profile in
            profile.selectedDisplayIDs.insert(display.id)
            profile.primaryDisplayID = display.id
            normalizeCustomOrigins(profile: &profile)
        }
    }

    func setDisplayLayoutMode(_ mode: DisplayLayoutMode) {
        mutateSelectedProfile { profile in
            if mode == .custom && profile.displayLayoutMode != .custom {
                let automatic = VirtualTopologyMapper.layout(
                    displays: displays,
                    selectedIDs: profile.selectedDisplayIDs,
                    primaryID: profile.primaryDisplayID,
                    mode: .automatic,
                    customOrigins: [:]
                )
                profile.virtualDisplayOrigins = VirtualTopologyMapper.origins(from: automatic)
            }
            profile.displayLayoutMode = mode
        }
    }

    func moveVirtualDisplay(_ id: String, to position: VirtualDisplayPosition) {
        mutateSelectedProfile { profile in
            profile.displayLayoutMode = .custom
            profile.virtualDisplayOrigins[id] = position
            normalizeCustomOrigins(profile: &profile)
        }
    }

    func arrangeVirtualDisplays(_ preset: DisplayArrangementPreset) {
        mutateSelectedProfile { profile in
            profile.displayLayoutMode = .custom
            profile.virtualDisplayOrigins = VirtualTopologyMapper.arrangedOrigins(
                displays: displays,
                selectedIDs: profile.selectedDisplayIDs,
                primaryID: profile.primaryDisplayID,
                preset: preset
            )
        }
    }

    func resetVirtualLayout() {
        mutateSelectedProfile { profile in
            profile.displayLayoutMode = .automatic
            profile.virtualDisplayOrigins = [:]
        }
    }

    func showNumbers() {
        overlay.show(displays: displays)
    }

    func savePassword() {
        saveCredential(password, kind: .rdp)
    }

    func deleteSavedPassword() {
        deleteCredential(kind: .rdp)
    }

    func saveGatewayPassword() {
        saveCredential(gatewayPassword, kind: .gateway)
    }

    func deleteSavedGatewayPassword() {
        deleteCredential(kind: .gateway)
    }

    @MainActor
    func revealSelectedCredential(kind: KeychainCredentialKind) async -> String? {
        guard let profile = selectedProfileOrNil else { return nil }
        let profileID = profile.id
        let profileName = profile.friendlyName
        do {
            let value = try await KeychainService.revealPassword(
                profileID: profileID,
                kind: kind,
                reason: UpdateLocalization.text(
                    ru: "Показать сохранённый пароль для «\(profileName)»",
                    en: "Reveal the saved password for “\(profileName)”"
                )
            )
            guard selectedProfileOrNil?.id == profileID else { return nil }
            guard let value, !value.isEmpty else {
                errorMessage = UpdateLocalization.text(
                    ru: "Сохранённый пароль не найден в Keychain.",
                    en: "The saved password was not found in Keychain."
                )
                return nil
            }
            statusMessage = UpdateLocalization.text(
                ru: "Пароль показан на 30 секунд",
                en: "Password revealed for 30 seconds"
            )
            errorMessage = nil
            return value
        } catch {
            guard selectedProfileOrNil?.id == profileID else { return nil }
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func saveSSHPassword() {
        saveCredential(
            sshPassword,
            kind: .ssh,
            requiresUserPresence: selectedSSHPasswordRequiresUserPresence
        )
    }

    func saveProxyPassword() {
        guard let selectedProfile = selectedProfileOrNil, !proxyPassword.isEmpty else { return }
        do {
            try KeychainService.savePassword(proxyPassword, profileID: selectedProfile.id, kind: .proxy)
            proxyPassword = ""
            statusMessage = UpdateLocalization.text(ru: "Пароль прокси сохранён в Keychain", en: "Proxy password saved in Keychain")
            errorMessage = nil
            objectWillChange.send()
        } catch { errorMessage = error.localizedDescription }
    }

    func deleteSavedProxyPassword() {
        guard let selectedProfile = selectedProfileOrNil else { return }
        do {
            try KeychainService.deletePassword(profileID: selectedProfile.id, kind: .proxy)
            proxyPassword = ""
            statusMessage = UpdateLocalization.text(ru: "Пароль прокси удалён из Keychain", en: "Proxy password removed from Keychain")
            errorMessage = nil
            objectWillChange.send()
        } catch { errorMessage = error.localizedDescription }
    }

    func setSelectedSSHPasswordUserPresence(_ enabled: Bool) {
        guard let selectedProfile = selectedProfileOrNil else { return }
        setSSHPasswordUserPresence(enabled, profileID: selectedProfile.id)
    }

    func setSelectedSSHKeyUserPresence(_ enabled: Bool) {
        guard let selectedProfile = selectedProfileOrNil else { return }
        setSSHKeyUserPresenceForProfile(enabled, profileID: selectedProfile.id)
    }

    func setSSHKeyUserPresenceForProfile(_ enabled: Bool, profileID: UUID) {
        do {
            try setSSHKeyUserPresence(enabled, profileID: profileID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setSSHKeyUserPresence(
        _ enabled: Bool,
        profileID: UUID,
        announce: Bool = true
    ) throws {
        if enabled && !KeychainService.touchIDAvailable {
            throw KeychainError.touchIDUnavailable(
                "Touch ID недоступен на этом Mac или для текущего пользователя."
            )
        }
        try KeychainService.setSSHKeyUseProtection(profileID: profileID, enabled: enabled)
        let key = profileID.uuidString
        if enabled { sshKeyUserPresenceProfileIDs.insert(key) }
        else { sshKeyUserPresenceProfileIDs.remove(key) }
        workspaceDefaults.set(
            sshKeyUserPresenceProfileIDs.sorted(),
            forKey: sshKeyUserPresenceProfilesKey
        )
        if announce {
            statusMessage = enabled
                ? UpdateLocalization.text(ru: "Для использования SSH-ключа требуется Touch ID", en: "Touch ID is required to use the SSH key")
                : UpdateLocalization.text(ru: "Touch ID перед использованием SSH-ключа отключён", en: "Touch ID protection for the SSH key disabled")
        }
        errorMessage = nil
    }

    func deleteSavedSSHPassword() {
        deleteCredential(kind: .ssh)
    }

    func deleteSavedSSHPassword(profileID: UUID) {
        do {
            try KeychainService.deletePassword(profileID: profileID, kind: .ssh)
            setPasswordStored(false, profileID: profileID, kind: .ssh)
            sshPasswordUserPresenceProfileIDs.remove(profileID.uuidString)
            workspaceDefaults.set(
                sshPasswordUserPresenceProfileIDs.sorted(),
                forKey: sshPasswordUserPresenceProfilesKey
            )
            if profileID == selectedProfile.id {
                sshPassword = ""
            }
            statusMessage = UpdateLocalization.text(ru: "SSH-пароль удалён из Keychain", en: "SSH password removed from Keychain")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func repairSelectedSSHCredentialAccess() {
        guard let selectedProfile = selectedProfileOrNil else { return }
        repairSSHCredentialAccess(profileID: selectedProfile.id)
    }

    func repairSSHCredentialAccess(profileID: UUID) {
        do {
            try KeychainService.repairPasswordAccess(profileID: profileID, kind: .ssh)
            setPasswordStored(false, profileID: profileID, kind: .ssh)
            sshPasswordUserPresenceProfileIDs.remove(profileID.uuidString)
            workspaceDefaults.set(
                sshPasswordUserPresenceProfileIDs.sorted(),
                forKey: sshPasswordUserPresenceProfilesKey
            )
            if profileID == selectedProfile.id {
                sshPassword = ""
            }
            statusMessage = UpdateLocalization.text(ru: "Проблемная запись SSH-пароля удалена. Откройте профиль и сохраните пароль заново.", en: "Invalid SSH password entry removed. Open the profile and save the password again.")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func repairForwardingCredentialAccess(_ tunnelID: UUID) {
        do {
            try KeychainService.repairPasswordAccess(profileID: tunnelID, kind: .forwarding)
            setForwardingPasswordStored(false, tunnelID: tunnelID)
            forwardingPasswordUserPresenceIDs.remove(tunnelID.uuidString)
            workspaceDefaults.set(
                forwardingPasswordUserPresenceIDs.sorted(),
                forKey: forwardingPasswordUserPresenceIDsKey
            )
            statusMessage = UpdateLocalization.text(ru: "Проблемная запись пароля туннеля удалена. Сохраните SSH-пароль заново.", en: "Invalid tunnel password entry removed. Save the SSH password again.")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveForwardingPassword(_ password: String, tunnelID: UUID) {
        guard !password.isEmpty else { return }
        do {
            try KeychainService.savePassword(
                password,
                profileID: tunnelID,
                kind: .forwarding,
                requiresUserPresence: forwardingPasswordRequiresUserPresence(tunnelID)
            )
            setForwardingPasswordStored(true, tunnelID: tunnelID)
            statusMessage = UpdateLocalization.text(ru: "SSH-пароль туннеля сохранён в Keychain", en: "SSH tunnel password saved in Keychain")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setForwardingPasswordUserPresence(_ enabled: Bool, tunnelID: UUID) {
        setForwardingPasswordUserPresencePreference(enabled, tunnelID: tunnelID)
    }

    func deleteSavedForwardingPassword(_ tunnelID: UUID) {
        do {
            try KeychainService.deletePassword(profileID: tunnelID, kind: .forwarding)
            setForwardingPasswordStored(false, tunnelID: tunnelID)
            setForwardingPasswordUserPresencePreference(false, tunnelID: tunnelID)
            statusMessage = UpdateLocalization.text(ru: "Сохранённый SSH-пароль туннеля удалён", en: "Saved SSH tunnel password removed")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importSSHKey() {
        importSSHKey(
            assignToProfileID: selectedProfile.connectionType == .ssh
                ? selectedProfile.id
                : nil
        )
    }

    func importSSHKey(assignToProfileID profileID: UUID?) {
        let panel = NSOpenPanel()
        panel.title = UpdateLocalization.text(ru: "Выберите приватный SSH-ключ", en: "Choose a Private SSH Key")
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importSSHKey(at: url, assignToProfileID: profileID)
    }

    func importSSHKey(at url: URL, assignToProfileID profileID: UUID?) {
        do {
            let result = try registerSSHKey(
                at: url,
                forProfileID: profileID
            )
            if result.wasExisting {
                statusMessage = profileID == nil
                    ? UpdateLocalization.text(ru: "SSH-ключ уже зарегистрирован", en: "SSH key is already registered")
                    : UpdateLocalization.text(ru: "SSH-ключ уже зарегистрирован и выбран", en: "SSH key is already registered and selected")
            } else {
                statusMessage = UpdateLocalization.text(ru: "SSH-ключ «\(result.key.name)» добавлен", en: "SSH key “\(result.key.name)” added")
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func generateSSHKey(
        _ request: SSHKeyGenerationRequest,
        session: TerminalSessionModel
    ) -> Bool {
        guard selectedProfile.connectionType == .ssh else {
            errorMessage = UpdateLocalization.text(ru: "Создайте или выберите SSH-профиль перед генерацией ключа", en: "Create or select an SSH profile before generating a key")
            return false
        }
        return generateSSHKey(
            request,
            session: session,
            profileID: selectedProfile.id
        )
    }

    @discardableResult
    func generateSSHKeyGlobally(
        _ request: SSHKeyGenerationRequest,
        session: TerminalSessionModel
    ) -> Bool {
        generateSSHKey(request, session: session, profileID: nil)
    }

    private func generateSSHKey(
        _ request: SSHKeyGenerationRequest,
        session: TerminalSessionModel,
        profileID: UUID?
    ) -> Bool {
        guard !session.isRunning else {
            errorMessage = UpdateLocalization.text(ru: "Дождитесь завершения текущей генерации SSH-ключа", en: "Wait for the current SSH key generation to finish")
            return false
        }

        do {
            let command = try SSHKeyService.prepareGeneration(request)
            try session.start(
                executable: SSHKeyService.sshKeygenPath,
                arguments: command.arguments,
                title: UpdateLocalization.text(ru: "Генерация \(request.algorithm.title)", en: "Generating \(request.algorithm.title)")
            ) { [weak self] exitCode in
                guard let self else { return }
                if exitCode == 0 {
                    do {
                        let result = try registerSSHKey(
                            at: command.privateKeyURL,
                            forProfileID: profileID
                        )
                        if request.protectUseWithUserPresence, let profileID {
                            try setSSHKeyUserPresence(
                                true,
                                profileID: profileID,
                                announce: false
                            )
                        }
                        if request.algorithm == .ecdsaP256TouchID,
                           let profileID,
                           let index = profiles.firstIndex(where: { $0.id == profileID }) {
                            profiles[index].sshAuthenticationMode = .touchIDKey
                        }
                        if profileID == nil {
                            statusMessage = result.wasExisting
                                ? UpdateLocalization.text(ru: "Созданный SSH-ключ уже зарегистрирован", en: "The generated SSH key is already registered")
                                : UpdateLocalization.text(ru: "SSH-ключ «\(result.key.name)» создан. Назначьте его SSH-профилю для использования Touch ID.", en: "SSH key “\(result.key.name)” created. Assign it to an SSH profile to use Touch ID.")
                        } else {
                            statusMessage = result.wasExisting
                                ? UpdateLocalization.text(ru: "Созданный SSH-ключ выбран", en: "The generated SSH key is selected")
                                : UpdateLocalization.text(ru: "SSH-ключ «\(result.key.name)» создан и выбран", en: "SSH key “\(result.key.name)” created and selected")
                        }
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                } else {
                    statusMessage = UpdateLocalization.text(ru: "Генерация SSH-ключа не завершена", en: "SSH key generation did not finish")
                }
            }
            statusMessage = UpdateLocalization.text(ru: "Введите passphrase нового ключа в отдельном терминале", en: "Enter the new key passphrase in the separate terminal")
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func registerSSHKey(
        at url: URL,
        forProfileID profileID: UUID?
    ) throws -> (key: SSHKeyRecord, wasExisting: Bool) {
        let inspected = try SSHKeyService.inspectPrivateKey(at: url)
        let existing = sshKeys.first {
            $0.privateKeyPath == inspected.privateKeyPath
                || (
                    inspected.fingerprint != "не определён"
                        && $0.fingerprint == inspected.fingerprint
                )
        }
        let record: SSHKeyRecord
        if let existing {
            record = existing
        } else {
            sshKeys.append(inspected)
            record = inspected
        }
        if let profileID,
           let index = profiles.firstIndex(where: { $0.id == profileID }) {
            profiles[index].sshIdentityID = record.id
        }
        return (record, existing != nil)
    }

    func updateSSHKey(_ updated: SSHKeyRecord) {
        guard let index = sshKeys.firstIndex(where: { $0.id == updated.id }),
              sshKeys[index] != updated
        else { return }
        sshKeys[index] = updated
    }

    func removeSSHKey(_ keyID: UUID) {
        guard sshKeys.contains(where: { $0.id == keyID }) else { return }
        if let activeRule = sshTunnels.values.first(where: { summary in
            guard let profile = profiles.first(where: { $0.id == summary.profileID })
            else { return false }
            return profile.sshIdentityID == keyID
        }) {
            errorMessage = UpdateLocalization.text(ru: "Сначала остановите SSH-туннель «\(activeRule.ruleName)»", en: "Stop SSH tunnel “\(activeRule.ruleName)” first")
            return
        }
        // The system agent and its Keychain entry may be shared with 0.31.
        // Removing this app's record must not change those shared resources.
        setSSHKeyPassphraseStored(false, keyID: keyID)
        sshKeys.removeAll { $0.id == keyID }
        profiles = profiles.map { profile in
            var updated = profile
            if updated.sshIdentityID == keyID {
                updated.sshIdentityID = nil
            }
            return updated
        }
        statusMessage = UpdateLocalization.text(ru: "Ключ удалён из \(AppBrand.name); исходный файл не изменён", en: "Key removed from \(AppBrand.name); the original file was not changed")
        errorMessage = nil
    }

    func removeSSHKeyFromAgentAndKeychain(_ keyID: UUID) {
        guard let key = sshKeys.first(where: { $0.id == keyID }) else { return }
        do {
            try SSHKeyService.removeFromAgentAndKeychain(key)
            setSSHKeyPassphraseStored(false, keyID: keyID)
            statusMessage = UpdateLocalization.text(ru: "SSH-ключ удалён из ssh-agent и Keychain OpenSSH", en: "SSH key removed from ssh-agent and OpenSSH Keychain")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addSSHKeyToAgent(_ keyID: UUID) {
        guard let key = sshKeys.first(where: { $0.id == keyID }) else { return }
        do {
            try SSHKeyService.addToAgent(
                key,
                useStoredPassphrase: hasSavedSSHKeyPassphrase(keyID: keyID)
            )
            setSSHKeyPassphraseStored(true, keyID: keyID)
            statusMessage = UpdateLocalization.text(ru: "SSH-ключ «\(key.name)» добавлен в ssh-agent", en: "SSH key “\(key.name)” added to ssh-agent")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeSSHKeyFromAgent(_ keyID: UUID) {
        guard let key = sshKeys.first(where: { $0.id == keyID }) else { return }
        do {
            try SSHKeyService.removeFromAgent(key)
            statusMessage = UpdateLocalization.text(ru: "SSH-ключ «\(key.name)» удалён из ssh-agent", en: "SSH key “\(key.name)” removed from ssh-agent")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func copySSHPublicKey(_ keyID: UUID) {
        guard let key = sshKeys.first(where: { $0.id == keyID }) else { return }
        do {
            let value = try SSHKeyService.publicKeyText(for: key)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            statusMessage = UpdateLocalization.text(ru: "Публичный SSH-ключ скопирован", en: "Public SSH key copied")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealSSHKey(_ keyID: UUID) {
        guard let path = sshKeys.first(where: { $0.id == keyID })?.privateKeyPath else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openKeychainAccess() {
        errorMessage = nil
        statusMessage = UpdateLocalization.text(ru: "Секретами Selective Remote нужно управлять из карточки подключения; приложение «Пароли» не показывает generic-password записи и SSH-файлы.", en: "Manage Selective Remote secrets from the connection details; the Passwords app does not show generic-password entries or SSH files.")
    }

    func effectiveSSHProfile(_ source: ConnectionProfile) -> ConnectionProfile {
        guard source.connectionType == .ssh,
              let group = SSHGroupConfigurationStore.shared.configuration(for: source.group)
        else { return source }
        var profile = source
        let inherit = source.sshGroupInheritance
        if inherit.username, !group.username.isEmpty { profile.username = group.username }
        if inherit.port, group.port > 0 { profile.sshPort = group.port }
        if inherit.jumpHost { profile.sshJumpHostProfileID = group.jumpHostProfileID }
        if inherit.keepAlive { profile.sshKeepAliveSeconds = max(0, group.keepAliveSeconds) }
        if inherit.startupSnippet {
            profile.sshStartupSnippetID = group.startupSnippetID
            profile.sshStartupSnippetMode = group.startupMode
            profile.sshStartupSnippetAfterReconnect = group.startupAfterReconnect
        }
        if inherit.variables {
            profile.terminalVariables = TerminalVariableResolver.mergedVariables(
                group: group.variables,
                profile: source.terminalVariables
            )
        }
        return profile
    }

    private func sshJumpHostProfile(for profile: ConnectionProfile) -> ConnectionProfile? {
        guard let jumpID = profile.sshJumpHostProfileID, jumpID != profile.id,
              let source = profiles.first(where: { $0.id == jumpID && $0.connectionType == .ssh })
        else { return nil }
        return effectiveSSHProfile(source)
    }

    func selectedSSHConnectionSettings() -> SSHConnectionSettings? {
        sshConnectionSettings(profileID: selectedProfile.id)
    }

    func sshConnectionSettings(profileID: UUID) -> SSHConnectionSettings? {
        guard let source = profiles.first(where: { $0.id == profileID }),
              source.connectionType == .ssh
        else { return nil }
        let profile = effectiveSSHProfile(source)
        let identity = profile.sshIdentityID.flatMap { keyID in
            sshKeys.first(where: { $0.id == keyID })
        }
        if profile.sshIdentityID != nil, identity == nil {
            errorMessage = UpdateLocalization.text(ru: "Выбранный SSH-ключ больше недоступен. Выберите другой ключ.", en: "The selected SSH key is no longer available. Choose another key.")
            return nil
        }
        if profile.sshAuthenticationMode == .touchIDKey,
           let identity,
           !SSHKeyService.isTouchIDCompatible(identity) {
            errorMessage = UpdateLocalization.text(ru: "Touch ID Key использует только ECDSA-ключи. Выберите ECDSA Touch ID Key или создайте новый.", en: "Touch ID Key supports ECDSA keys only. Select an ECDSA Touch ID Key or create a new one.")
            return nil
        }
        do {
            let jumpHost = sshJumpHostProfile(for: profile)
            let settings = try SSHConnectionSettings(
                profile: profile,
                identity: identity,
                jumpHost: jumpHost
            )
            errorMessage = nil
            return settings
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func prepareSelectedSSHConnection(
        requiresIndependentAuthentication: Bool = false
    ) -> SSHConnectionSettings? {
        prepareSSHConnection(
            connection: .savedProfile(selectedProfile.id),
            clientID: selectedProfile.id,
            requiresIndependentAuthentication: requiresIndependentAuthentication
        )
    }

    func prepareSSHConnection(
        connection: TerminalTabConnection,
        clientID: UUID,
        requiresIndependentAuthentication: Bool = false,
        reuseRunningTerminalAuthorization: Bool = false
    ) -> SSHConnectionSettings? {
        guard let settings = sshConnectionSettings(
            connection: connection,
            tabID: clientID
        ) else { return nil }
        let reusesTerminalAuthorization = reuseRunningTerminalAuthorization
            && isRunningTerminalTab(connection: connection, tabID: clientID)
        do {
            if let sourceProfileID = connection.profileID,
               let rawSourceProfile = profiles.first(where: { $0.id == sourceProfileID }),
               let jumpProfile = sshJumpHostProfile(for: effectiveSSHProfile(rawSourceProfile)) {
                if let jumpKeyID = jumpProfile.sshIdentityID,
                   let jumpKey = sshKeys.first(where: { $0.id == jumpKeyID }) {
                    if !reusesTerminalAuthorization
                        && (jumpProfile.sshAuthenticationMode == .touchIDKey
                            || sshKeyUserPresenceProfileIDs.contains(jumpProfile.id.uuidString)) {
                        try KeychainService.authorizeSSHKeyUse(
                            profileID: jumpProfile.id,
                            reason: UpdateLocalization.text(ru: "Подтвердите Touch ID для Jump Host «\(jumpProfile.friendlyName)»", en: "Confirm Touch ID for Jump Host “\(jumpProfile.friendlyName)”")
                        )
                    }
                    if jumpProfile.sshAuthenticationMode != .agent {
                        try SSHKeyService.addToAgent(
                            jumpKey,
                            useStoredPassphrase: hasSavedSSHKeyPassphrase(keyID: jumpKey.id)
                        )
                    }
                }
            }
            let matchingTerminalIsRunning = connection.profileID.map {
                isSSHTerminalRunning(profileID: $0)
            } ?? false
            let hasActiveControlSession = !requiresIndependentAuthentication
                && matchingTerminalIsRunning
            if !reusesTerminalAuthorization,
               let key = settings.identity,
               let profileID = connection.profileID,
               (settings.authenticationMode == .touchIDKey
                    || (settings.authenticationMode == .key
                        && sshKeyUserPresenceProfileIDs.contains(profileID.uuidString))) {
                try KeychainService.authorizeSSHKeyUse(
                    profileID: profileID,
                    reason: UpdateLocalization.text(ru: "Подтвердите Touch ID для использования SSH-ключа «\(key.name)»", en: "Confirm Touch ID to use SSH key “\(key.name)”")
                )
            }
            if (settings.authenticationMode == .automatic || settings.authenticationMode == .key),
               let key = settings.identity,
               SSHKeyService.shouldLoadIdentityIntoAgent(
                   hasIdentity: true,
                   hasActiveControlSession: hasActiveControlSession
               ) {
                try SSHKeyService.addToAgent(
                    key,
                    useStoredPassphrase: hasSavedSSHKeyPassphrase(keyID: key.id)
                )
                setSSHKeyPassphraseStored(true, keyID: key.id)
            }
            errorMessage = nil
            return settings
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func installSelectedSSHPublicKey() {
        guard let keyID = selectedProfile.sshIdentityID else {
            errorMessage = UpdateLocalization.text(ru: "Выберите SSH-ключ, который нужно установить на сервер", en: "Select the SSH key to install on the server")
            return
        }
        installSSHPublicKey(keyID: keyID, profileID: selectedProfile.id)
    }

    func installSSHPublicKey(keyID: UUID, profileID: UUID) {
        guard var profile = profiles.first(where: {
            $0.id == profileID && $0.connectionType == .ssh
        }), let key = sshKeys.first(where: { $0.id == keyID }) else {
            errorMessage = UpdateLocalization.text(ru: "Выберите SSH-профиль и ключ, который нужно установить на сервер", en: "Select an SSH profile and the key to install on the server")
            return
        }
        guard let publicKeyPath = key.publicKeyPath else {
            errorMessage = SSHKeyServiceError.publicKeyUnavailable.localizedDescription
            return
        }
        profile.sshIdentityID = keyID
        let settings: SSHConnectionSettings
        do {
            settings = try SSHConnectionSettings(
                profile: profile,
                identity: key,
                jumpHost: sshJumpHostProfile(for: profile)
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let session = terminalSession(profileID: profileID)
        guard !session.isRunning else {
            errorMessage = UpdateLocalization.text(ru: "Сначала завершите текущую SSH-сессию", en: "End the current SSH session first")
            return
        }
        guard FileManager.default.isExecutableFile(atPath: SSHService.sshPath) else {
            errorMessage = SSHServiceError.executableUnavailable(
                SSHService.sshPath
            ).localizedDescription
            return
        }

        do {
            let publicKeyText = try String(contentsOfFile: publicKeyPath, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try session.start(
                executable: SSHService.sshPath,
                arguments: SSHService.appendPublicKeyArguments(
                    settings: settings,
                    publicKeyText: publicKeyText
                ),
                title: UpdateLocalization.text(ru: "Установка ключа «\(key.name)»", en: "Installing key “\(key.name)”"),
                environment: try SSHKeyService.backgroundAuthenticationEnvironment(
                    settings: settings,
                    passwordCredential: KeychainService.credentialReference(
                        profileID: settings.profileID,
                        kind: .ssh
                    ),
                    proxyPasswordCredential: settings.proxyMode == .none ? nil : KeychainService.credentialReference(
                        profileID: settings.profileID,
                        kind: .proxy
                    ),
                    jumpHostPasswordCredential: settings.jumpHostProfileID.map {
                        KeychainService.credentialReference(profileID: $0, kind: .ssh)
                    }
                )
            ) { [weak self] exitCode in
                guard let self else { return }
                statusMessage = exitCode == 0
                    ? UpdateLocalization.text(ru: "Публичный SSH-ключ установлен на сервер", en: "Public SSH key installed on the server")
                    : UpdateLocalization.text(ru: "Установка SSH-ключа завершилась с кодом \(exitCode)", en: "SSH key installation exited with code \(exitCode)")
            }
            requestedSSHConsoleProfileID = settings.profileID
            statusMessage = hasSavedSSHPassword(profileID: profileID)
                ? UpdateLocalization.text(ru: "Ключ безопасно добавляется в authorized_keys с сохранённым SSH-паролем", en: "Adding the key to authorized_keys using the saved SSH password")
                : UpdateLocalization.text(ru: "Ключ будет добавлен в authorized_keys без удаления существующих ключей; при необходимости введите пароль сервера", en: "The key will be added to authorized_keys without removing existing keys; enter the server password if prompted")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addPortForward(_ kind: PortForwardKind) {
        _ = addPortForward(kind, profileID: selectedProfile.id)
    }

    @discardableResult
    func addPortForward(_ kind: PortForwardKind, profileID: UUID) -> UUID? {
        guard let index = profiles.firstIndex(where: {
            $0.id == profileID && $0.connectionType == .ssh
        }) else { return nil }
        let rule = PortForwardRule(kind: kind)
        profiles[index].portForwards.append(rule)
        statusMessage = UpdateLocalization.text(ru: "Добавлено правило: \(kind.title)", en: "Rule added: \(kind.title)")
        return rule.id
    }

    func updatePortForward(_ rule: PortForwardRule, profileID: UUID) {
        guard !isProfileSSHTunnelRunning(ruleID: rule.id, profileID: profileID),
              let profileIndex = profiles.firstIndex(where: { $0.id == profileID }),
              let ruleIndex = profiles[profileIndex].portForwards.firstIndex(where: { $0.id == rule.id })
        else { return }
        guard profiles[profileIndex].portForwards[ruleIndex] != rule else { return }
        profiles[profileIndex].portForwards[ruleIndex] = rule
    }

    func addIndependentPortForward(_ kind: PortForwardKind) {
        let connection = profiles.first(where: { $0.connectionType == .ssh })
            .map { TerminalTabConnection.savedProfile($0.id) }
            ?? .custom(host: "", username: "")
        independentPortForwards.append(
            IndependentPortForward(connection: connection, kind: kind)
        )
        statusMessage = UpdateLocalization.text(ru: "Добавлен независимый SSH-туннель", en: "Independent SSH tunnel added")
    }

    @discardableResult
    func duplicateIndependentPortForward(_ id: UUID) -> UUID? {
        guard let source = independentPortForwards.first(where: { $0.id == id }) else { return nil }
        var copy = source
        let newID = UUID()
        copy.id = newID
        copy.rule.id = newID
        copy.rule.name += " — копия"
        independentPortForwards.append(copy)
        statusMessage = UpdateLocalization.text(ru: "Туннель скопирован", en: "Tunnel copied")
        return newID
    }

    func updateIndependentPortForward(_ updated: IndependentPortForward) {
        guard let index = independentPortForwards.firstIndex(where: {
            $0.id == updated.id
        }), !isIndependentSSHTunnelRunning(tunnelID: updated.id) else { return }
        var normalized = updated
        normalized.rule.id = updated.id
        independentPortForwards[index] = normalized
    }

    func removeIndependentPortForward(_ id: UUID) {
        cancelSSHTunnelSmartReconnect(id)
        guard !isIndependentSSHTunnelRunning(tunnelID: id) else {
            errorMessage = UpdateLocalization.text(ru: "Сначала остановите этот SSH-туннель", en: "Stop this SSH tunnel first")
            return
        }
        independentPortForwards.removeAll { $0.id == id }
        try? KeychainService.deletePassword(profileID: id, kind: .forwarding)
        setForwardingPasswordStored(false, tunnelID: id)
        lastSSHTunnelLogURLs.removeValue(forKey: id)
        sshTunnelLastErrors.removeValue(forKey: id)
    }

    func restartIndependentPortForward(_ id: UUID) {
        if !isIndependentSSHTunnelRunning(tunnelID: id) {
            startIndependentPortForward(id)
            return
        }
        stopSSHTunnel(id)
        Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<30 {
                if !self.isIndependentSSHTunnelRunning(tunnelID: id) {
                    self.startIndependentPortForward(id)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self.errorMessage = UpdateLocalization.text(ru: "Не удалось перезапустить туннель: предыдущий процесс ещё завершается", en: "Unable to restart the tunnel: the previous process is still stopping")
        }
    }

    func startIndependentPortForward(_ id: UUID) {
        cancelSSHTunnelSmartReconnect(id)
        launchIndependentPortForward(id, smartReconnectAttempt: nil)
    }

    private func launchIndependentPortForward(
        _ id: UUID,
        smartReconnectAttempt: Int?
    ) {
        guard !isIndependentSSHTunnelRunning(tunnelID: id),
              let item = independentPortForwards.first(where: { $0.id == id })
        else { return }
        guard let settings = sshConnectionSettings(
            connection: item.connection,
            tabID: Self.globalForwardingProfileID
        ) else {
            if let errorMessage, !errorMessage.isEmpty {
                sshTunnelLastErrors[id] = errorMessage
            }
            if smartReconnectAttempt != nil {
                cancelSSHTunnelSmartReconnect(id)
            }
            return
        }

        do {
            if let identity = settings.identity,
               let profileID = item.connection.profileID,
               (settings.authenticationMode == .touchIDKey
                    || sshKeyUserPresenceProfileIDs.contains(profileID.uuidString)) {
                try KeychainService.authorizeSSHKeyUse(
                    profileID: profileID,
                    reason: UpdateLocalization.text(ru: "Подтвердите Touch ID для SSH-туннеля и ключа «\(identity.name)»", en: "Confirm Touch ID for the SSH tunnel and key “\(identity.name)”")
                )
            }
            if settings.authenticationMode != .touchIDKey,
               let identity = settings.identity,
               SSHKeyService.shouldLoadIdentityIntoAgent(
                   hasIdentity: true,
                   hasActiveControlSession: false
               ) {
                try SSHKeyService.addToAgent(
                    identity,
                    useStoredPassphrase: hasSavedSSHKeyPassphrase(keyID: identity.id)
                )
                setSSHKeyPassphraseStored(true, keyID: identity.id)
            }
            let credential: KeychainCredentialReference?
            switch item.connection.kind {
            case .savedProfile:
                credential = item.connection.profileID.map {
                    KeychainService.credentialReference(profileID: $0, kind: .ssh)
                }
            case .custom:
                credential = KeychainService.credentialReference(
                    profileID: item.id,
                    kind: .forwarding
                )
            case .telnet, .serial, .local:
                credential = nil
            }
            let effectiveCredential = (settings.authenticationMode == .automatic || settings.authenticationMode == .password)
                ? credential
                : nil
            let running = try SSHService.launchTunnel(
                settings: settings,
                rule: item.rule,
                passwordCredential: effectiveCredential
            )
            managedSSHTunnels[id] = running
            sshTunnelRuntimeSettings[id] = settings
            sshTunnels[id] = SSHTunnelSummary(
                id: id,
                profileID: Self.globalForwardingProfileID,
                profileName: settings.profileName,
                ruleName: item.rule.name,
                startedAt: Date(),
                logURL: running.logURL,
                host: settings.host,
                username: settings.username,
                port: settings.port,
                authenticationMode: settings.authenticationMode,
                identityName: settings.identity?.name,
                jumpHostDestination: settings.jumpHostDestination,
                proxyMode: settings.proxyMode,
                proxyHost: settings.proxyHost,
                proxyPort: settings.proxyPort,
                rule: item.rule
            )
            lastSSHTunnelLogURLs[id] = running.logURL
            stoppingSSHTunnelIDs.remove(id)
            sshTunnelLastErrors.removeValue(forKey: id)
            if let smartReconnectAttempt {
                sshTunnelReconnectAttempts[id] = smartReconnectAttempt
                sshTunnelReconnectProgress[id] = SmartReconnectProgress(
                    attempt: smartReconnectAttempt,
                    maximumAttempts: SmartReconnectPolicy.maximumAttempts,
                    nextAttemptAt: nil,
                    reason: UpdateLocalization.text(ru: "Восстановление SSH-туннеля", en: "Reconnecting SSH tunnel")
                )
                markSSHTunnelReconnectEstablishedAfterGrace(
                    id,
                    process: running.process,
                    attempt: smartReconnectAttempt
                )
            } else {
                sshTunnelReconnectAttempts.removeValue(forKey: id)
                sshTunnelReconnectProgress.removeValue(forKey: id)
            }
            startSSHTunnelMonitorIfNeeded()
            statusMessage = smartReconnectAttempt == nil
                ? UpdateLocalization.text(ru: "Независимый SSH-туннель «\(item.rule.name)» запущен", en: "Independent SSH tunnel “\(item.rule.name)” started")
                : UpdateLocalization.text(ru: "SSH-туннель «\(item.rule.name)» восстанавливается", en: "SSH tunnel “\(item.rule.name)” is reconnecting")
            errorMessage = nil
        } catch {
            let message = error.localizedDescription
            sshTunnelLastErrors[id] = message
            cancelSSHTunnelSmartReconnect(id)
            errorMessage = message
            statusMessage = UpdateLocalization.text(ru: "SSH-туннель не запущен", en: "SSH tunnel did not start")
        }
    }

    func removePortForward(_ ruleID: UUID) {
        removePortForward(ruleID, profileID: selectedProfile.id)
    }

    func removePortForward(_ ruleID: UUID, profileID: UUID) {
        cancelSSHTunnelSmartReconnect(ruleID)
        guard !isProfileSSHTunnelRunning(ruleID: ruleID, profileID: profileID) else {
            errorMessage = UpdateLocalization.text(ru: "Сначала остановите этот SSH-туннель", en: "Stop this SSH tunnel first")
            return
        }
        guard let profileIndex = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[profileIndex].portForwards.removeAll { $0.id == ruleID }
        lastSSHTunnelLogURLs.removeValue(forKey: ruleID)
        sshTunnelLastErrors.removeValue(forKey: ruleID)
        statusMessage = UpdateLocalization.text(ru: "Правило forwarding удалено", en: "Forwarding rule deleted")
    }

    func startSSHTunnel(_ ruleID: UUID) {
        startProfileSSHTunnel(ruleID: ruleID, profileID: selectedProfile.id)
    }

    func startProfileSSHTunnel(ruleID: UUID, profileID: UUID) {
        cancelSSHTunnelSmartReconnect(ruleID)
        launchProfileSSHTunnel(
            ruleID: ruleID,
            profileID: profileID,
            smartReconnectAttempt: nil
        )
    }

    private func launchProfileSSHTunnel(
        ruleID: UUID,
        profileID: UUID,
        smartReconnectAttempt: Int?
    ) {
        guard !isProfileSSHTunnelRunning(ruleID: ruleID, profileID: profileID),
              let profile = profiles.first(where: {
                  $0.id == profileID && $0.connectionType == .ssh
              }),
              let rule = profile.portForwards.first(where: { $0.id == ruleID })
        else { return }

        guard let settings = prepareSSHConnection(
            connection: .savedProfile(profileID),
            clientID: profileID,
            requiresIndependentAuthentication: true
        ) else {
            if let errorMessage, !errorMessage.isEmpty {
                sshTunnelLastErrors[ruleID] = errorMessage
            }
            if smartReconnectAttempt != nil {
                cancelSSHTunnelSmartReconnect(ruleID)
            }
            return
        }

        do {
            let credential: KeychainCredentialReference? =
                (settings.authenticationMode == .automatic || settings.authenticationMode == .password)
                ? KeychainService.credentialReference(
                    profileID: profileID,
                    kind: .ssh
                )
                : nil
            let running = try SSHService.launchTunnel(
                settings: settings,
                rule: rule,
                passwordCredential: credential
            )
            managedSSHTunnels[ruleID] = running
            sshTunnelRuntimeSettings[ruleID] = settings
            sshTunnels[ruleID] = SSHTunnelSummary(
                id: ruleID,
                profileID: profileID,
                profileName: profile.friendlyName,
                ruleName: rule.name,
                startedAt: Date(),
                logURL: running.logURL,
                host: settings.host,
                username: settings.username,
                port: settings.port,
                authenticationMode: settings.authenticationMode,
                identityName: settings.identity?.name,
                jumpHostDestination: settings.jumpHostDestination,
                proxyMode: settings.proxyMode,
                proxyHost: settings.proxyHost,
                proxyPort: settings.proxyPort,
                rule: rule
            )
            lastSSHTunnelLogURLs[ruleID] = running.logURL
            stoppingSSHTunnelIDs.remove(ruleID)
            sshTunnelLastErrors.removeValue(forKey: ruleID)
            if let smartReconnectAttempt {
                sshTunnelReconnectAttempts[ruleID] = smartReconnectAttempt
                sshTunnelReconnectProgress[ruleID] = SmartReconnectProgress(
                    attempt: smartReconnectAttempt,
                    maximumAttempts: SmartReconnectPolicy.maximumAttempts,
                    nextAttemptAt: nil,
                    reason: UpdateLocalization.text(ru: "Восстановление SSH-туннеля", en: "Reconnecting SSH tunnel")
                )
                markSSHTunnelReconnectEstablishedAfterGrace(
                    ruleID,
                    process: running.process,
                    attempt: smartReconnectAttempt
                )
            } else {
                sshTunnelReconnectAttempts.removeValue(forKey: ruleID)
                sshTunnelReconnectProgress.removeValue(forKey: ruleID)
            }
            startSSHTunnelMonitorIfNeeded()
            statusMessage = smartReconnectAttempt == nil
                ? UpdateLocalization.text(ru: "SSH-туннель «\(rule.name)» запущен", en: "SSH tunnel “\(rule.name)” started")
                : UpdateLocalization.text(ru: "SSH-туннель «\(rule.name)» восстанавливается", en: "SSH tunnel “\(rule.name)” is reconnecting")
            errorMessage = nil
        } catch {
            let message = error.localizedDescription
            sshTunnelLastErrors[ruleID] = message
            cancelSSHTunnelSmartReconnect(ruleID)
            errorMessage = message
            statusMessage = UpdateLocalization.text(ru: "SSH-туннель не запущен", en: "SSH tunnel did not start")
        }
    }

    func restartProfileSSHTunnel(ruleID: UUID, profileID: UUID) {
        if !isProfileSSHTunnelRunning(ruleID: ruleID, profileID: profileID) {
            startProfileSSHTunnel(ruleID: ruleID, profileID: profileID)
            return
        }
        stopSSHTunnel(ruleID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<30 {
                if !self.isProfileSSHTunnelRunning(ruleID: ruleID, profileID: profileID) {
                    self.startProfileSSHTunnel(ruleID: ruleID, profileID: profileID)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self.errorMessage = UpdateLocalization.text(ru: "Не удалось перезапустить туннель: предыдущий процесс ещё завершается", en: "Unable to restart the tunnel: the previous process is still stopping")
        }
    }

    func stopSSHTunnel(_ ruleID: UUID) {
        cancelSSHTunnelSmartReconnect(ruleID)
        guard let running = managedSSHTunnels[ruleID] else { return }
        stoppingSSHTunnelIDs.insert(ruleID)
        objectWillChange.send()
        if running.process.isRunning {
            running.process.terminate()
            Task { @MainActor [weak self, weak process = running.process] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let process, process.isRunning,
                      self.managedSSHTunnels[ruleID]?.process === process
                else { return }
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        } else {
            finishSSHTunnel(ruleID, status: running.process.terminationStatus)
        }
    }

    func revealSSHTunnelLog(_ ruleID: UUID) {
        guard let url = sshTunnels[ruleID]?.logURL ?? lastSSHTunnelLogURLs[ruleID] else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = UpdateLocalization.text(ru: "Выберите папку для удалённой сессии", en: "Choose a Folder for the Remote Session")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        mutateSelectedProfile { profile in
            if !profile.redirectedFolders.contains(url.path) {
                profile.redirectedFolders.append(url.path)
            }
        }
    }

    func removeFolder(_ path: String) {
        mutateSelectedProfile { $0.redirectedFolders.removeAll { $0 == path } }
    }

    func importProfiles() {
        let panel = NSOpenPanel()
        panel.title = UpdateLocalization.text(ru: "Импорт подключений", en: "Import Connections")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["rdp", "selectiveremote", "json"].compactMap {
            UTType(filenameExtension: $0)
        }
        guard panel.runModal() == .OK else { return }

        do {
            var imported: [ConnectionProfile] = []
            for url in panel.urls {
                let data = try Data(contentsOf: url)
                if url.pathExtension.lowercased() == "rdp" {
                    var profile = try RDPFileCodec.decode(
                        data,
                        suggestedName: url.deletingPathExtension().lastPathComponent
                    )
                    configureDefaultDisplays(for: &profile)
                    imported.append(profile)
                } else {
                    imported.append(contentsOf: try SelectiveRemoteProfileCodec.decode(data))
                }
            }
            guard !imported.isEmpty else { throw ProfileTransferError.emptyDocument }
            var usedIDs = Set(profiles.map(\.id))
            var usedRuleIDs = Set(profiles.flatMap { $0.portForwards.map(\.id) })
            for index in imported.indices {
                while usedIDs.contains(imported[index].id) {
                    imported[index].id = UUID()
                }
                usedIDs.insert(imported[index].id)
                for ruleIndex in imported[index].portForwards.indices {
                    while usedRuleIDs.contains(imported[index].portForwards[ruleIndex].id) {
                        imported[index].portForwards[ruleIndex].id = UUID()
                    }
                    usedRuleIDs.insert(imported[index].portForwards[ruleIndex].id)
                }
                if let keyID = imported[index].sshIdentityID,
                   !sshKeys.contains(where: { $0.id == keyID }) {
                    imported[index].sshIdentityID = nil
                }
            }
            profiles.append(contentsOf: imported)
            selectedProfileID = imported.first?.id
            statusMessage = UpdateLocalization.text(ru: "Импортировано профилей: \(imported.count). Пароли и SSH-ключи не импортировались.", en: "Profiles imported: \(imported.count). Passwords and SSH keys were not imported.")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportAllProfiles() {
        do {
            let panel = NSSavePanel()
            panel.title = UpdateLocalization.text(ru: "Экспорт профилей без паролей и SSH-ключей", en: "Export Profiles Without Passwords or SSH Keys")
            panel.nameFieldStringValue = "Selective-Remote-Profiles.selectiveremote"
            panel.allowedContentTypes = [UTType(filenameExtension: "selectiveremote") ?? .json]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try SelectiveRemoteProfileCodec.encode(profiles).write(to: url, options: .atomic)
            statusMessage = UpdateLocalization.text(ru: "Профили экспортированы без паролей и SSH-ключей", en: "Profiles exported without passwords or SSH keys")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportSelectedRDP() {
        guard let selectedProfile = selectedProfileOrNil else { return }
        guard selectedProfile.connectionType == .rdp else {
            errorMessage = UpdateLocalization.text(ru: "Формат .rdp доступен только для RDP-профилей", en: "The .rdp format is available for RDP profiles only")
            return
        }
        do {
            let panel = NSSavePanel()
            panel.title = UpdateLocalization.text(ru: "Экспорт подключения .rdp без паролей", en: "Export .rdp Connection Without Passwords")
            panel.nameFieldStringValue = "\(safeFilename(selectedProfile.friendlyName)).rdp"
            panel.allowedContentTypes = [UTType(filenameExtension: "rdp") ?? .data]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try RDPFileCodec.encode(selectedProfile).write(to: url, options: .atomic)
            statusMessage = UpdateLocalization.text(ru: "Файл .rdp экспортирован без паролей", en: ".rdp file exported without passwords")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func connect() {
        guard let selectedProfile = selectedProfileOrNil else { return }
        switch selectedProfile.connectionType {
        case .rdp:
            connectProfile(
                selectedProfile.id,
                typedPassword: password,
                typedGatewayPassword: gatewayPassword,
                automatic: false
            )
        case .ssh, .telnet, .serial:
            let workspace = terminalWorkspace(profileID: selectedProfile.id)
            let tab = workspace.tabs.first(where: \.isPrimary) ?? workspace.selectedTab
            connectTerminal(
                connection: tab.connection,
                tabID: tab.id,
                session: tab.session
            )
            requestedSSHConsoleProfileID = selectedProfile.id
        }
    }

    func connectTeamHost(
        _ teamProfile: ConnectionProfile,
        password: String,
        gatewayPassword: String
    ) {
        guard teamProfile.connectionType == .rdp,
              teamProfile.id.isSelectiveRemoteCloudUUID
        else {
            errorMessage = UpdateLocalization.text(
                ru: "Team Host содержит некорректный RDP-профиль",
                en: "The Team Host contains an invalid RDP profile"
            )
            return
        }
        guard !profiles.contains(where: { $0.id == teamProfile.id }) else {
            errorMessage = UpdateLocalization.text(
                ru: "Team Host пересекается с идентификатором Personal-профиля",
                en: "The Team Host collides with a Personal profile identifier"
            )
            return
        }

        var profile = teamProfile
        profile.selectedDisplayIDs = Set(displays.map(\.id))
        profile.primaryDisplayID = displays.first(where: \.isSystemMain)?.id ?? displays.first?.id
        profile.displayLayoutMode = .automatic
        profile.virtualDisplayOrigins = [:]
        profile.autoReconnect = false
        profile.reconnectAfterWake = false
        connectRDPProfile(
            profile,
            typedPassword: password,
            typedGatewayPassword: gatewayPassword,
            automatic: false,
            smartReconnectAttempt: nil,
            allowsStoredCredentials: false,
            persistsProfileState: false
        )
    }

    func sshConnectionSettings(
        connection: TerminalTabConnection,
        tabID: UUID
    ) -> SSHConnectionSettings? {
        switch connection.kind {
        case .savedProfile:
            guard let profileID = connection.profileID else {
                errorMessage = UpdateLocalization.text(ru: "Сохранённый SSH-профиль больше недоступен", en: "The saved SSH profile is no longer available")
                return nil
            }
            return sshConnectionSettings(profileID: profileID)
        case .custom:
            var profile = ConnectionProfile(connectionType: .ssh)
            profile.id = tabID
            profile.friendlyName = connection.normalizedUsername.isEmpty
                ? connection.normalizedHost
                : "\(connection.normalizedUsername)@\(connection.normalizedHost)"
            profile.host = connection.normalizedHost
            profile.username = connection.normalizedUsername
            profile.sshPort = connection.port
            profile.sshAuthenticationMode = connection.authenticationMode ?? .automatic
            profile.sshIdentityID = connection.identityID
            profile.sshJumpHostProfileID = connection.jumpHostProfileID

            let identity = connection.identityID.flatMap { keyID in
                sshKeys.first(where: { $0.id == keyID })
            }
            if connection.identityID != nil, identity == nil {
                errorMessage = UpdateLocalization.text(ru: "Выбранный SSH-ключ больше недоступен. Выберите другой ключ.", en: "The selected SSH key is no longer available. Choose another key.")
                return nil
            }
            if profile.sshAuthenticationMode == .touchIDKey,
               let identity,
               !SSHKeyService.isTouchIDCompatible(identity) {
                errorMessage = UpdateLocalization.text(ru: "Touch ID Key использует только ECDSA-ключи. Выберите ECDSA Touch ID Key или создайте новый.", en: "Touch ID Key supports ECDSA keys only. Select an ECDSA Touch ID Key or create a new one.")
                return nil
            }
            do {
                let settings = try SSHConnectionSettings(
                    profile: profile,
                    identity: identity,
                    jumpHost: sshJumpHostProfile(for: profile)
                )
                errorMessage = nil
                return settings
            } catch {
                errorMessage = error.localizedDescription
                return nil
            }
        case .telnet, .serial, .local:
            errorMessage = UpdateLocalization.text(ru: "Для выбранного Terminal-транспорта SSH-настройки не используются", en: "SSH settings are not used by the selected Terminal transport")
            return nil
        }
    }

    func connectTerminal(
        connection: TerminalTabConnection,
        tabID: UUID,
        session: TerminalSessionModel,
        temporaryPassword: String? = nil
    ) {
        if connection.kind == .savedProfile,
           let profileID = connection.profileID,
           let profile = profiles.first(where: { $0.id == profileID }) {
            switch profile.connectionType {
            case .telnet, .serial:
                connectTerminalTransport(
                    connection: terminalTransportConnection(for: profile),
                    tabID: tabID,
                    session: session,
                    sourceProfile: profile
                )
                return
            case .rdp, .ssh:
                break
            }
        }
        switch connection.kind {
        case .telnet, .serial:
            connectTerminalTransport(connection: connection, tabID: tabID, session: session)
        case .savedProfile, .custom:
            connectSSHTerminal(
                connection: connection,
                tabID: tabID,
                session: session,
                temporaryPassword: temporaryPassword
            )
        case .local:
            connectLocalTerminal(connection: connection, tabID: tabID, session: session)
        }
    }

    private func terminalTransportConnection(for profile: ConnectionProfile) -> TerminalTabConnection {
        switch profile.connectionType {
        case .telnet:
            return .telnet(host: profile.host, port: profile.sshPort)
        case .serial:
            return .serial(
                devicePath: profile.serialDevicePath,
                baudRate: profile.serialBaudRate,
                dataBits: profile.serialDataBits,
                parity: profile.serialParity,
                stopBits: profile.serialStopBits,
                flowControl: profile.serialFlowControl
            )
        case .rdp, .ssh:
            return .savedProfile(profile.id)
        }
    }

    private func connectTerminalTransport(
        connection: TerminalTabConnection,
        tabID: UUID,
        session: TerminalSessionModel,
        sourceProfile: ConnectionProfile? = nil
    ) {
        cancelTerminalSmartReconnect(tabID: tabID, session: session)
        guard !session.isRunning else {
            statusMessage = UpdateLocalization.text(ru: "Эта вкладка Terminal уже подключена", en: "This Terminal tab is already connected")
            return
        }
        do {
            let launch = try TerminalTransportService.launchConfiguration(connection: connection)
            try session.start(
                executable: launch.executable,
                arguments: launch.arguments,
                title: launch.title
            ) { [weak self, weak session] exitCode in
                guard let self, let session else { return }
                finishTerminalSessionLog(tabID: tabID, session: session, exitCode: exitCode)
                let output = session.recentOutputText()
                let failure = TerminalTransportService.userFacingFailure(
                    output: output,
                    connection: connection,
                    exitCode: exitCode
                )
                session.setFailureMessage(failure)
                let requested = session.lastTerminationWasRequested
                if let activityID = sshActivityIDs.removeValue(forKey: tabID) {
                    connectionActivity.finish(
                        activityID,
                        outcome: requested || exitCode == 0 ? .completed : .failed,
                        errorMessage: failure
                    )
                }
                statusMessage = requested || exitCode == 0
                    ? UpdateLocalization.text(ru: "\(connection.kind.title)-сессия завершена", en: "\(connection.kind.title) session ended")
                    : (failure ?? UpdateLocalization.text(ru: "\(connection.kind.title)-сессия завершилась с кодом \(exitCode)", en: "\(connection.kind.title) session exited with code \(exitCode)"))
                objectWillChange.send()
            }
            beginTerminalSessionLog(
                tabID: tabID,
                session: session,
                kind: launch.logKind,
                profileID: sourceProfile?.id,
                profileName: sourceProfile?.friendlyName ?? launch.title,
                target: launch.target
            )
            sshActivityIDs[tabID] = connectionActivity.begin(
                kind: launch.activityKind,
                profileID: sourceProfile?.id,
                profileName: sourceProfile?.friendlyName ?? launch.title,
                target: launch.target
            )
            terminalStartedAt[tabID] = Date()
            statusMessage = UpdateLocalization.text(ru: "\(connection.kind.title) подключается: \(launch.target)", en: "\(connection.kind.title) connecting: \(launch.target)")
            errorMessage = nil
        } catch {
            connectionActivity.recordFailure(
                kind: connection.kind == .serial ? .serial : .telnet,
                profileID: sourceProfile?.id,
                profileName: sourceProfile?.friendlyName ?? connection.kind.title,
                target: connection.displayLabel(profiles: profiles),
                errorMessage: error.localizedDescription
            )
            errorMessage = error.localizedDescription
            statusMessage = UpdateLocalization.text(ru: "\(connection.kind.title) не запущен", en: "\(connection.kind.title) did not start")
        }
    }

    func connectSSHTerminal(
        connection: TerminalTabConnection,
        tabID: UUID,
        session: TerminalSessionModel,
        temporaryPassword: String? = nil,
        smartReconnectAttempt: Int? = nil
    ) {
        if smartReconnectAttempt == nil {
            cancelTerminalSmartReconnect(tabID: tabID, session: session)
        }
        guard let settings = sshConnectionSettings(
            connection: connection,
            tabID: tabID
        ) else { return }
        guard !session.isRunning else {
            statusMessage = UpdateLocalization.text(ru: "Эта вкладка Terminal уже подключена", en: "This Terminal tab is already connected")
            return
        }
        var preparedAuthenticationEnvironment: [String: String]?
        do {
            if connection.kind == .custom,
               let temporaryPassword,
               !temporaryPassword.isEmpty {
                try KeychainService.savePassword(
                    temporaryPassword,
                    profileID: tabID,
                    kind: .ssh
                )
            }
            let authorizationProfileID = connection.profileID ?? settings.profileID
            if (settings.authenticationMode == .touchIDKey
                    || (settings.authenticationMode == .key
                        && sshKeyUserPresenceProfileIDs.contains(authorizationProfileID.uuidString))),
               let identity = settings.identity {
                try KeychainService.authorizeSSHKeyUse(
                    profileID: authorizationProfileID,
                    reason: UpdateLocalization.text(ru: "Подтвердите Touch ID для SSH-сессии и ключа «\(identity.name)»", en: "Confirm Touch ID for the SSH session and key “\(identity.name)”")
                )
            }
            let credential = SSHKeyService.terminalPasswordCredential(
                settings: settings,
                connection: connection,
                tabID: tabID,
                temporaryPassword: temporaryPassword
            )
            let launchConfiguration: (executable: String, arguments: [String])
            switch settings.terminalProtocol {
            case .ssh:
                launchConfiguration = (
                    executable: SSHService.sshPath,
                    arguments: SSHService.interactiveSSHArguments(settings: settings)
                )
            case .mosh:
                let mosh = try MoshService.launchConfiguration(settings: settings)
                launchConfiguration = (executable: mosh.executable, arguments: mosh.arguments)
            }
            let terminalProtocolTitle = settings.terminalProtocol.title
            let logKind: TerminalSessionLogKind = settings.terminalProtocol == .mosh ? .mosh : .ssh
            let activityKind: ConnectionActivityKind = settings.terminalProtocol == .mosh ? .mosh : .ssh
            var authenticationEnvironment = try SSHKeyService.backgroundAuthenticationEnvironment(
                settings: settings,
                passwordCredential: credential,
                proxyPasswordCredential: settings.proxyMode == .none ? nil : KeychainService.credentialReference(
                    profileID: settings.profileID,
                    kind: .proxy
                ),
                jumpHostPasswordCredential: settings.jumpHostProfileID.map {
                    KeychainService.credentialReference(profileID: $0, kind: .ssh)
                },
                terminalPasswordAttempt: settings.terminalProtocol == .ssh
                    && settings.authenticationMode == .password
            )
            if settings.terminalProtocol == .mosh {
                authenticationEnvironment["LANG"] = authenticationEnvironment["LANG"] ?? "en_US.UTF-8"
                authenticationEnvironment["LC_CTYPE"] = authenticationEnvironment["LC_CTYPE"] ?? "en_US.UTF-8"
            }
            preparedAuthenticationEnvironment = authenticationEnvironment
            let sessionAuthenticationEnvironment = authenticationEnvironment
            try session.start(
                executable: launchConfiguration.executable,
                arguments: launchConfiguration.arguments,
                title: "\(terminalProtocolTitle) · \(settings.profileName)",
                environment: authenticationEnvironment
            ) { [weak self, weak session] exitCode in
                SSHKeyService.cleanupAuthenticationEnvironment(sessionAuthenticationEnvironment)
                guard let self, let session else { return }
                finishTerminalSessionLog(
                    tabID: tabID,
                    session: session,
                    exitCode: exitCode
                )
                let recentOutput = session.recentOutputText()
                let moshFailure = settings.terminalProtocol == .mosh
                    ? MoshService.userFacingFailure(output: recentOutput, exitCode: exitCode)
                    : nil
                session.setFailureMessage(moshFailure)
                let terminationRequested = session.lastTerminationWasRequested
                terminalRuntimeSettings.removeValue(forKey: tabID)
                terminalStartedAt.removeValue(forKey: tabID)
                if connection.kind == .custom, temporaryPassword?.isEmpty == false {
                    try? KeychainService.deletePassword(profileID: tabID, kind: .ssh)
                }

                let nextAttempt = (smartReconnectAttempt ?? 0) + 1
                let shouldReconnect = !terminationRequested
                    && settings.terminalProtocol == .ssh
                    && canAutomaticallyReconnectSSH(
                       settings: settings,
                       connection: connection,
                       temporaryPassword: temporaryPassword
                    )
                    && SmartReconnectClassifier.shouldRetrySSH(
                       exitCode: exitCode,
                       output: recentOutput
                    )
                if let activityID = sshActivityIDs.removeValue(forKey: tabID) {
                    let outcome: ConnectionActivityOutcome
                    if shouldReconnect {
                        outcome = .interrupted
                    } else if terminationRequested || exitCode == 0 {
                        outcome = .completed
                    } else {
                        outcome = .failed
                    }
                    connectionActivity.finish(
                        activityID,
                        outcome: outcome,
                        errorMessage: outcome == .failed
                            ? (moshFailure ?? SmartReconnectClassifier.sshReason(output: recentOutput))
                            : nil
                    )
                }
                if shouldReconnect {
                    scheduleTerminalSmartReconnect(
                        connection: connection,
                        tabID: tabID,
                        session: session,
                        attempt: nextAttempt,
                        reason: SmartReconnectClassifier.sshReason(output: recentOutput)
                    )
                } else {
                    cancelTerminalSmartReconnect(tabID: tabID, session: session)
                    statusMessage = terminationRequested || exitCode == 0
                        ? UpdateLocalization.text(ru: "\(terminalProtocolTitle)-сессия завершена", en: "\(terminalProtocolTitle) session ended")
                        : (moshFailure ?? UpdateLocalization.text(ru: "\(terminalProtocolTitle)-сессия завершилась с кодом \(exitCode)", en: "\(terminalProtocolTitle) session exited with code \(exitCode)"))
                }
                if !terminationRequested, exitCode != 0,
                   settings.terminalProtocol == .ssh,
                   SSHKnownHostsService.isHostKeyMismatch(recentOutput) {
                    Task { [weak self, weak session] in
                        await self?.offerKnownHostRecovery(
                            settings: settings,
                            connection: connection,
                            tabID: tabID,
                            session: session
                        )
                    }
                }
                objectWillChange.send()
            }
            beginTerminalSessionLog(
                tabID: tabID,
                session: session,
                kind: logKind,
                profileID: connection.kind == .savedProfile ? connection.profileID : nil,
                profileName: settings.profileName,
                target: "\(settings.host):\(settings.port)"
            )
            let activityProfileID: UUID? = connection.kind == .savedProfile
                ? connection.profileID
                : nil
            let route = settings.jumpHostDestination
                ?? (settings.proxyMode == .none
                    ? nil
                    : "\(settings.proxyMode.title) · \(settings.proxyHost):\(settings.proxyPort)")
            sshActivityIDs[tabID] = connectionActivity.begin(
                kind: activityKind,
                profileID: activityProfileID,
                profileName: settings.profileName,
                target: "\(settings.host):\(settings.port)",
                route: route
            )
            terminalRuntimeSettings[tabID] = settings
            terminalStartedAt[tabID] = Date()
            scheduleStartupSnippetIfNeeded(
                connection: connection,
                tabID: tabID,
                session: session,
                isReconnect: smartReconnectAttempt != nil
            )
            if let smartReconnectAttempt {
                session.setReconnectProgress(
                    SmartReconnectProgress(
                        attempt: smartReconnectAttempt,
                        maximumAttempts: SmartReconnectPolicy.maximumAttempts,
                        nextAttemptAt: nil,
                        reason: UpdateLocalization.text(ru: "Проверяем восстановленное SSH-соединение", en: "Verifying the reconnected SSH session")
                    )
                )
                markTerminalReconnectEstablishedAfterGrace(
                    tabID: tabID,
                    session: session,
                    attempt: smartReconnectAttempt
                )
                statusMessage = UpdateLocalization.text(ru: "SSH: проверяем повторное подключение \(smartReconnectAttempt)/\(SmartReconnectPolicy.maximumAttempts)", en: "SSH: verifying reconnect \(smartReconnectAttempt)/\(SmartReconnectPolicy.maximumAttempts)")
            } else {
                statusMessage = UpdateLocalization.text(ru: "\(terminalProtocolTitle) подключается к \(settings.host)", en: "\(terminalProtocolTitle) connecting to \(settings.host)")
            }
            if connection.kind == .savedProfile,
               let profileID = connection.profileID,
               let index = profiles.firstIndex(where: { $0.id == profileID }) {
                profiles[index].lastConnectedAt = Date()
            }
            errorMessage = nil
        } catch {
            if let preparedAuthenticationEnvironment {
                SSHKeyService.cleanupAuthenticationEnvironment(preparedAuthenticationEnvironment)
            }
            if connection.kind == .custom, temporaryPassword?.isEmpty == false {
                try? KeychainService.deletePassword(profileID: tabID, kind: .ssh)
            }
            cancelTerminalSmartReconnect(tabID: tabID, session: session)
            let route = settings.jumpHostDestination
                ?? (settings.proxyMode == .none
                    ? nil
                    : "\(settings.proxyMode.title) · \(settings.proxyHost):\(settings.proxyPort)")
            connectionActivity.recordFailure(
                kind: settings.terminalProtocol == .mosh ? .mosh : .ssh,
                profileID: connection.kind == .savedProfile ? connection.profileID : nil,
                profileName: settings.profileName,
                target: "\(settings.host):\(settings.port)",
                route: route,
                errorMessage: error.localizedDescription
            )
            errorMessage = error.localizedDescription
            statusMessage = UpdateLocalization.text(ru: "\(settings.terminalProtocol.title) не запущен", en: "\(settings.terminalProtocol.title) did not start")
        }
    }

    private func offerKnownHostRecovery(
        settings: SSHConnectionSettings,
        connection: TerminalTabConnection,
        tabID: UUID,
        session: TerminalSessionModel?
    ) async {
        guard let session else { return }
        await offerKnownHostRecovery(
            settings: settings,
            contextValid: { [weak self, weak session] in
                guard let self, session != nil else { return false }
                return self.sshConnectionSettings(connection: connection, tabID: tabID) == settings
            },
            retry: { [weak self, weak session] in
                guard let self, let session,
                      self.sshConnectionSettings(connection: connection, tabID: tabID) == settings
                else { return }
                self.connectSSHTerminal(connection: connection, tabID: tabID, session: session)
            }
        )
    }

    func offerKnownHostRecovery(
        settings: SSHConnectionSettings,
        contextValid: @escaping () -> Bool,
        retry: @escaping () -> Void
    ) async {
        guard contextValid() else { return }
        MacNotificationCenter.shared.observeHostIdentity(profileID: settings.profileID)
        guard knownHostRecoveryCandidate == nil else { return }
        let candidate: SSHKnownHostRecoveryCandidate?
        if let jumpHost = settings.jumpHostName,
           let jumpPort = settings.jumpHostPort,
           let jumpID = settings.jumpHostProfileID {
            let jumpScan = try? await SSHService.observedJumpHostKey(
                host: jumpHost, port: jumpPort, username: settings.jumpHostUsername ?? ""
            )
            candidate = jumpScan.flatMap {
                SSHKnownHostsService.recoveryCandidate(
                    host: jumpHost, port: jumpPort, role: .jumpHost,
                    profileID: jumpID, scannedContents: $0
                )
            }
        } else {
            candidate = nil
        }
        let resolved: SSHKnownHostRecoveryCandidate?
        if let candidate {
            resolved = candidate
        } else {
            guard let observed = try? await observedDestinationKey(settings: settings) else { return }
            resolved = SSHKnownHostsService.recoveryCandidate(
                host: settings.host, port: settings.port, role: .destination,
                profileID: settings.profileID, scannedContents: observed
            )
        }
        guard let resolved else { return }
        presentKnownHostRecoveryCandidate(
            resolved, settings: settings, contextValid: contextValid, retry: retry
        )
    }

    func presentKnownHostRecoveryCandidate(
        _ candidate: SSHKnownHostRecoveryCandidate,
        settings: SSHConnectionSettings,
        contextValid: @escaping () -> Bool,
        retry: @escaping () -> Void
    ) {
        guard knownHostRecoveryCandidate == nil, contextValid() else { return }
        knownHostRecoverySettings = settings
        knownHostRecoveryContextValid = contextValid
        knownHostRecoveryRetry = retry
        knownHostRecoveryCandidate = candidate
    }

    private func observedDestinationKey(settings: SSHConnectionSettings) async throws -> String {
        let environment = try SSHKeyService.backgroundAuthenticationEnvironment(
            settings: settings,
            proxyPasswordCredential: settings.proxyMode == .none ? nil : KeychainService.credentialReference(
                profileID: settings.profileID, kind: .proxy
            ),
            jumpHostPasswordCredential: settings.jumpHostProfileID.map {
                KeychainService.credentialReference(profileID: $0, kind: .ssh)
            }
        )
        defer { SSHKeyService.cleanupAuthenticationEnvironment(environment) }
        return try await SSHService.observedDestinationKey(settings: settings, environment: environment)
    }

    func cancelKnownHostRecovery() {
        guard !knownHostRecoveryWorking else { return }
        knownHostRecoveryCandidate = nil
        knownHostRecoveryRetry = nil
        knownHostRecoveryContextValid = nil
        knownHostRecoverySettings = nil
    }

    func confirmKnownHostRecovery(candidateID: UUID) {
        guard let candidate = knownHostRecoveryCandidate,
              candidate.id == candidateID,
              let settings = knownHostRecoverySettings,
              knownHostRecoveryContextValid?() == true,
              !knownHostRecoveryWorking else { return }
        knownHostRecoveryWorking = true
        Task {
            defer { knownHostRecoveryWorking = false }
            do {
                let _ = try await SSHKnownHostsService.replaceConfirmed(candidate) {
                    if candidate.role == .jumpHost {
                        return try await SSHService.observedJumpHostKey(
                            host: candidate.host, port: candidate.port,
                            username: settings.jumpHostUsername ?? ""
                        )
                    }
                    return try await self.observedDestinationKey(settings: settings)
                }
                MacNotificationCenter.shared.resolveHostIdentity(profileID: settings.profileID)
                let contextStillValid = knownHostRecoveryContextValid?() == true
                knownHostRecoveryCandidate = nil
                let retry = knownHostRecoveryRetry
                knownHostRecoveryRetry = nil
                knownHostRecoveryContextValid = nil
                knownHostRecoverySettings = nil
                statusMessage = UpdateLocalization.text(
                    ru: "Ключ хоста заменён после проверки. Повторяем соединение.",
                    en: "Host key replaced after verification. Retrying the connection."
                )
                if contextStillValid { retry?() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func connectLocalTerminal(
        connection: TerminalTabConnection,
        tabID: UUID,
        session: TerminalSessionModel
    ) {
        guard connection.kind == .local else {
            errorMessage = AppLanguageStore.shared.localized("terminal.local.invalid_connection")
            return
        }
        guard !session.isRunning else {
            statusMessage = AppLanguageStore.shared.localized("terminal.local.already_running")
            return
        }

        let localTerminalTitle = AppLanguageStore.shared.localized("terminal.local.accessibility")
        let environment = ProcessInfo.processInfo.environment
        let configuredShell = environment["SHELL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shell = configuredShell?.isEmpty == false ? configuredShell! : "/bin/zsh"
        let directory = connection.workingDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        do {
            try session.start(
                executable: shell,
                arguments: ["-l"],
                title: AppLanguageStore.shared.localized("terminal.local.accessibility"),
                environment: environment,
                workingDirectory: directory
            ) { [weak self] exitCode in
                self?.finishTerminalSessionLog(
                    tabID: tabID,
                    session: session,
                    exitCode: exitCode
                )
                self?.terminalStartedAt.removeValue(forKey: tabID)
                self?.statusMessage = exitCode == 0
                    ? AppLanguageStore.shared.localized("terminal.local.finished")
                    : "\(AppLanguageStore.shared.localized("terminal.local.finished_with_code")) \(exitCode)"
                self?.objectWillChange.send()
            }
            beginTerminalSessionLog(
                tabID: tabID,
                session: session,
                kind: .local,
                profileID: nil,
                profileName: localTerminalTitle,
                target: directory
            )
            terminalStartedAt[tabID] = Date()
            statusMessage = AppLanguageStore.shared.localized("terminal.local.started")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = AppLanguageStore.shared.localized("terminal.local.not_started")
        }
    }

    private func beginTerminalSessionLog(
        tabID: UUID,
        session: TerminalSessionModel,
        kind: TerminalSessionLogKind,
        profileID: UUID?,
        profileName: String,
        target: String
    ) {
        if let observerID = terminalLogObserverIDs.removeValue(forKey: tabID) {
            session.removeOutputObserver(observerID)
        }
        terminalLogRecordIDs.removeValue(forKey: tabID)
        guard let recordID = terminalSessionLogs.begin(
            kind: kind,
            profileID: profileID,
            profileName: profileName,
            target: target
        ) else { return }
        terminalLogRecordIDs[tabID] = recordID
        terminalLogObserverIDs[tabID] = session.addOutputObserver { [weak self] data in
            self?.terminalSessionLogs.append(data, to: recordID)
        }
    }

    private func finishTerminalSessionLog(
        tabID: UUID,
        session: TerminalSessionModel,
        exitCode: Int32
    ) {
        if let observerID = terminalLogObserverIDs.removeValue(forKey: tabID) {
            session.removeOutputObserver(observerID)
        }
        guard let recordID = terminalLogRecordIDs.removeValue(forKey: tabID) else { return }
        terminalSessionLogs.finish(
            recordID,
            exitCode: exitCode,
            requested: session.lastTerminationWasRequested
        )
    }

    @discardableResult
    func runTerminalSnippet(_ snippet: TerminalCommandTemplate) -> TerminalSnippetRunResult {
        guard let input = TerminalSnippetExecution.inputData(for: snippet.command) else {
            return .invalidSnippet
        }
        let availableProfiles = Set(
            profiles.lazy.filter { $0.connectionType == .ssh }.map(\.id)
        )
        let targets = snippet.targets.filter { target in
            isAvailableSnippetTarget(target, availableProfiles: availableProfiles)
        }
        guard !targets.isEmpty else { return .noTargets }

        let runID = UUID()
        latestSnippetRun = TerminalSnippetRunSummary(
            id: runID,
            snippetID: snippet.id,
            title: snippet.title,
            startedAt: Date(),
            targets: targets.compactMap { target in
                snippetRunStatus(for: target)
            }
        )

        var startedConnection = false
        var acceptedTargets = 0
        for target in targets {
            if target == .localTerminal {
                let tab = localTerminalWorkspace().selectedTab
                acceptedTargets += 1
                if case .running = tab.session.phase {
                    sendSnippetInput(
                        input,
                        command: snippet.command,
                        profileID: Self.localTerminalWorkspaceID,
                        session: tab.session,
                        runID: runID
                    )
                } else {
                    startedConnection = true
                    if !tab.session.isRunning {
                        connectLocalTerminal(connection: tab.connection, tabID: tab.id, session: tab.session)
                    }
                    enqueueSnippetInputAfterConnect(
                        input,
                        command: snippet.command,
                        profileID: Self.localTerminalWorkspaceID,
                        session: tab.session,
                        runID: runID
                    )
                }
                continue
            }
            guard case .sshProfile(let profileID) = target else { continue }
            guard let tab = snippetTerminalTab(for: profileID) else {
                updateSnippetRun(
                    id: runID,
                    profileID: profileID,
                    state: .failed(UpdateLocalization.text(ru: "Не удалось подготовить вкладку терминала", en: "Unable to prepare the Terminal tab"))
                )
                continue
            }
            acceptedTargets += 1
            if case .running = tab.session.phase {
                sendSnippetInput(
                    input,
                    command: snippet.command,
                    profileID: profileID,
                    session: tab.session,
                    runID: runID
                )
            } else {
                startedConnection = true
                if !tab.session.isRunning {
                    connectSSHTerminal(
                        connection: tab.connection,
                        tabID: tab.id,
                        session: tab.session
                    )
                }
                enqueueSnippetInputAfterConnect(
                    input,
                    command: snippet.command,
                    profileID: profileID,
                    session: tab.session,
                    runID: runID
                )
            }
        }
        guard acceptedTargets > 0 else { return .noTargets }
        statusMessage = startedConnection
            ? UpdateLocalization.text(ru: "Snippets: подключаем Targets и готовим выполнение", en: "Snippets: connecting Targets and preparing to run")
            : UpdateLocalization.text(ru: "Snippets: команда отправлена на \(acceptedTargets) Targets", en: "Snippets: command sent to \(acceptedTargets) Targets")
        return startedConnection ? .connecting : .success
    }

    private func isAvailableSnippetTarget(
        _ target: TerminalSnippetTarget,
        availableProfiles: Set<UUID>
    ) -> Bool {
        switch target {
        case .sshProfile(let id): availableProfiles.contains(id)
        case .localTerminal: true
        }
    }

    private func snippetRunStatus(
        for target: TerminalSnippetTarget
    ) -> TerminalSnippetTargetRunStatus? {
        switch target {
        case .sshProfile(let profileID):
            guard let profile = profiles.first(where: { $0.id == profileID }) else { return nil }
            return TerminalSnippetTargetRunStatus(
                profileID: profileID,
                name: profile.friendlyName.isEmpty ? profile.host : profile.friendlyName,
                state: .connecting
            )
        case .localTerminal:
            return TerminalSnippetTargetRunStatus(
                profileID: Self.localTerminalWorkspaceID,
                name: UpdateLocalization.text(ru: "Локальный терминал", en: "Local Terminal"),
                state: .connecting
            )
        }
    }

    private func snippetTerminalTab(for profileID: UUID) -> TerminalWorkspaceTab? {
        let connection = TerminalTabConnection.savedProfile(profileID)
        if let running = terminalWorkspaces.values
            .flatMap(\.tabs)
            .first(where: { $0.connection == connection && $0.session.isRunning }) {
            return running
        }

        let global = globalTerminalWorkspace()
        if let existing = global.tabs.first(where: { $0.connection == connection }) {
            return existing
        }

        let profileWorkspace = terminalWorkspace(
            profileID: profileID,
            primaryConnection: connection
        )
        if let existing = profileWorkspace.tabs.first(where: { $0.connection == connection }) {
            return existing
        }
        return profileWorkspace.addTab(
            connection: connection,
            title: connection.displayLabel(profiles: profiles),
            select: false
        )
    }

    private func scheduleStartupSnippetIfNeeded(
        connection: TerminalTabConnection,
        tabID: UUID,
        session: TerminalSessionModel,
        isReconnect: Bool
    ) {
        guard connection.kind == .savedProfile,
              let profileID = connection.profileID,
              let raw = profiles.first(where: { $0.id == profileID })
        else { return }
        let profile = effectiveSSHProfile(raw)
        guard profile.sshStartupSnippetMode != .disabled,
              (!isReconnect || profile.sshStartupSnippetAfterReconnect),
              let snippetID = profile.sshStartupSnippetID,
              let snippet = TerminalCommandHistoryStore.shared.template(id: snippetID)
        else { return }
        let group = SSHGroupConfigurationStore.shared.configuration(for: raw.group)
        let variables = TerminalVariableResolver.dictionary(
            profile: profile,
            groupConfiguration: group
        )
        let command = TerminalVariableResolver.resolve(snippet.command, variables: variables)
        guard let input = TerminalSnippetExecution.inputData(for: command) else { return }

        Task { @MainActor [weak self, weak session] in
            var runningTicks = 0
            for _ in 0..<400 {
                guard let self, let session else { return }
                if case .running = session.phase {
                    runningTicks += 1
                    if runningTicks >= 10,
                       self.snippetShellAppearsReady(session.recentOutputText()) || runningTicks >= 300 {
                        if profile.sshStartupSnippetMode == .ask {
                            let alert = NSAlert()
                            alert.alertStyle = .informational
                            alert.messageText = UpdateLocalization.text(ru: "Выполнить Startup Snippet?", en: "Run Startup Snippet?")
                            alert.informativeText = "\(profile.friendlyName)\n\n\(snippet.title)\n\(command)"
                            alert.addButton(withTitle: UpdateLocalization.text(ru: "Выполнить", en: "Run"))
                            alert.addButton(withTitle: UpdateLocalization.text(ru: "Пропустить", en: "Skip"))
                            guard alert.runModal() == .alertFirstButtonReturn else { return }
                        }
                        _ = TerminalCommandHistoryStore.shared.record(
                            command: command,
                            profileID: profileID
                        )
                        session.sendInput(input)
                        self.statusMessage = UpdateLocalization.text(ru: "Startup Snippet «\(snippet.title)» выполнен", en: "Startup Snippet “\(snippet.title)” ran")
                        return
                    }
                } else {
                    runningTicks = 0
                }
                if case .finished = session.phase { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func enqueueSnippetInputAfterConnect(
        _ input: Data,
        command: String,
        profileID: UUID,
        session: TerminalSessionModel,
        runID: UUID
    ) {
        Task { @MainActor [weak self, weak session] in
            var runningTicks = 0
            for _ in 0..<400 {
                guard let self, let session else { return }
                if case .running = session.phase {
                    runningTicks += 1
                    if runningTicks >= 10,
                       self.snippetShellAppearsReady(session.recentOutputText())
                            || runningTicks >= 300 {
                        self.sendSnippetInput(
                            input,
                            command: command,
                            profileID: profileID,
                            session: session,
                            runID: runID
                        )
                        return
                    }
                } else {
                    runningTicks = 0
                }
                if case .finished = session.phase {
                    self.updateSnippetRun(
                        id: runID,
                        profileID: profileID,
                        state: .failed(UpdateLocalization.text(ru: "SSH-сессия завершилась до отправки команды", en: "The SSH session ended before the command was sent"))
                    )
                    self.errorMessage = UpdateLocalization.text(ru: "Snippets: SSH-подключение к Target завершилось до выполнения команды", en: "Snippets: the SSH connection to the Target ended before the command ran")
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self?.updateSnippetRun(
                id: runID,
                profileID: profileID,
                state: .failed(UpdateLocalization.text(ru: "SSH не подключился за 40 секунд", en: "SSH did not connect within 40 seconds"))
            )
            self?.errorMessage = UpdateLocalization.text(ru: "Snippets: SSH-подключение к Target не завершилось за 40 секунд", en: "Snippets: SSH connection to the Target did not complete within 40 seconds")
        }
    }

    private func snippetShellAppearsReady(_ output: String) -> Bool {
        let cleaned = output.replacingOccurrences(
            of: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]",
            with: "",
            options: .regularExpression
        )
        guard let line = cleaned
            .split(whereSeparator: { $0.isNewline })
            .last?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let marker = line.last
        else { return false }
        return marker == "$" || marker == "#" || marker == ">" || marker == "%"
    }

    private func sendSnippetInput(
        _ input: Data,
        command: String,
        profileID: UUID,
        session: TerminalSessionModel,
        runID: UUID
    ) {
        _ = TerminalCommandHistoryStore.shared.record(
            command: command,
            profileID: profileID
        )
        session.sendInput(input)
        updateSnippetRun(id: runID, profileID: profileID, state: .sent)
    }

    private func updateSnippetRun(
        id: UUID,
        profileID: UUID,
        state: TerminalSnippetTargetRunState
    ) {
        guard var summary = latestSnippetRun, summary.id == id,
              let index = summary.targets.firstIndex(where: { $0.profileID == profileID })
        else { return }
        summary.targets[index].state = state
        latestSnippetRun = summary
    }

    func disconnectTerminalSnippetTargets(_ profileIDs: [UUID]) {
        let targetIDs = Set(profileIDs)
        guard !targetIDs.isEmpty else { return }
        var stoppedSessions = Set<ObjectIdentifier>()
        var stoppedCount = 0
        for workspace in terminalWorkspaces.values {
            for tab in workspace.tabs {
                guard let profileID = tab.connection.profileID,
                      targetIDs.contains(profileID)
                else { continue }
                let identifier = ObjectIdentifier(tab.session)
                guard tab.session.isRunning, stoppedSessions.insert(identifier).inserted else { continue }
                tab.session.stop()
                stoppedCount += 1
            }
        }
        for profileID in targetIDs {
            guard let session = sshTerminalSessions[profileID], session.isRunning else { continue }
            let identifier = ObjectIdentifier(session)
            guard stoppedSessions.insert(identifier).inserted else { continue }
            session.stop()
            stoppedCount += 1
        }
        statusMessage = stoppedCount == 0
            ? UpdateLocalization.text(ru: "Snippets: активных SSH-сессий Targets нет", en: "Snippets: no active Target SSH sessions")
            : UpdateLocalization.text(ru: "Snippets: отключаем SSH-сессии Targets — \(stoppedCount)", en: "Snippets: disconnecting \(stoppedCount) Target SSH sessions")
    }

    private func canAutomaticallyReconnectSSH(
        settings: SSHConnectionSettings,
        connection: TerminalTabConnection,
        temporaryPassword: String?
    ) -> Bool {
        if temporaryPassword?.isEmpty == false { return false }
        if settings.authenticationMode == .touchIDKey { return false }
        if let jumpHostProfileID = settings.jumpHostProfileID,
           sshProfileRequiresUserPresenceForReconnect(jumpHostProfileID) {
            return false
        }
        guard let profileID = connection.profileID else { return connection.kind == .custom }
        if sshProfileRequiresUserPresenceForReconnect(profileID) { return false }
        return true
    }

    private func sshProfileRequiresUserPresenceForReconnect(_ profileID: UUID) -> Bool {
        if sshKeyUserPresenceProfileIDs.contains(profileID.uuidString) { return true }
        if sshPasswordUserPresenceProfileIDs.contains(profileID.uuidString) { return true }
        return profiles.first(where: { $0.id == profileID })?.sshAuthenticationMode == .touchIDKey
    }

    private func scheduleTerminalSmartReconnect(
        connection: TerminalTabConnection,
        tabID: UUID,
        session: TerminalSessionModel,
        attempt: Int,
        reason: String
    ) {
        guard attempt <= SmartReconnectPolicy.maximumAttempts else {
            cancelTerminalSmartReconnect(tabID: tabID, session: session)
            statusMessage = UpdateLocalization.text(ru: "SSH не восстановлен после \(SmartReconnectPolicy.maximumAttempts) попыток", en: "SSH did not reconnect after \(SmartReconnectPolicy.maximumAttempts) attempts")
            errorMessage = reason
            return
        }

        terminalReconnectTasks[tabID]?.cancel()
        let progress = SmartReconnectProgress(
            attempt: attempt,
            maximumAttempts: SmartReconnectPolicy.maximumAttempts,
            nextAttemptAt: SmartReconnectPolicy.nextAttemptDate(for: attempt),
            reason: reason
        )
        session.setReconnectProgress(progress)
        statusMessage = UpdateLocalization.text(ru: "SSH: переподключение, попытка \(attempt)/\(SmartReconnectPolicy.maximumAttempts)", en: "SSH: reconnecting, attempt \(attempt)/\(SmartReconnectPolicy.maximumAttempts)")

        terminalReconnectTasks[tabID] = Task { @MainActor [weak self, weak session] in
            do {
                try await Task.sleep(for: SmartReconnectPolicy.delay(for: attempt))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  let session,
                  session.reconnectProgress?.attempt == attempt,
                  !session.isRunning
            else { return }
            session.setReconnectProgress(
                SmartReconnectProgress(
                    attempt: attempt,
                    maximumAttempts: SmartReconnectPolicy.maximumAttempts,
                    nextAttemptAt: nil,
                    reason: reason
                )
            )
            self.connectSSHTerminal(
                connection: connection,
                tabID: tabID,
                session: session,
                temporaryPassword: nil,
                smartReconnectAttempt: attempt
            )
        }
    }

    private func markTerminalReconnectEstablishedAfterGrace(
        tabID: UUID,
        session: TerminalSessionModel,
        attempt: Int
    ) {
        terminalReconnectTasks[tabID]?.cancel()
        terminalReconnectTasks[tabID] = Task { @MainActor [weak self, weak session] in
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  let session,
                  session.isRunning,
                  session.reconnectProgress?.attempt == attempt
            else { return }
            session.setReconnectProgress(nil)
            self.terminalReconnectTasks[tabID] = nil
            self.statusMessage = UpdateLocalization.text(ru: "SSH восстановлен: попытка \(attempt)/\(SmartReconnectPolicy.maximumAttempts)", en: "SSH reconnected on attempt \(attempt)/\(SmartReconnectPolicy.maximumAttempts)")
            self.objectWillChange.send()
        }
    }

    private func cancelTerminalSmartReconnect(
        tabID: UUID,
        session: TerminalSessionModel
    ) {
        terminalReconnectTasks.removeValue(forKey: tabID)?.cancel()
        session.setReconnectProgress(nil)
    }

    func discoverTerminalContext(
        connection: TerminalTabConnection,
        tabID: UUID
    ) async throws -> TerminalRemoteContextSnapshot {
        guard isRunningTerminalTab(connection: connection, tabID: tabID) else {
            throw TerminalRemoteContextError.commandFailed(
                UpdateLocalization.text(ru: "активная SSH-сессия этой вкладки уже завершена", en: "this tab’s active SSH session has already ended")
            )
        }
        guard let settings = prepareSSHConnection(
            connection: connection,
            clientID: tabID,
            requiresIndependentAuthentication: true,
            reuseRunningTerminalAuthorization: true
        ) else {
            throw TerminalRemoteContextError.commandFailed(
                errorMessage ?? UpdateLocalization.text(ru: "подключение SSH больше недоступно", en: "the SSH connection is no longer available")
            )
        }

        let passwordCredential: KeychainCredentialReference?
        if settings.authenticationMode == .automatic || settings.authenticationMode == .password {
            switch connection.kind {
            case .savedProfile:
                passwordCredential = connection.profileID.map {
                    KeychainService.credentialReference(profileID: $0, kind: .ssh)
                }
            case .custom:
                // A temporary custom-tab password, when supplied during connect,
                // is stored under the tab ID for the lifetime of that SSH session.
                passwordCredential = KeychainService.credentialReference(
                    profileID: tabID,
                    kind: .ssh
                )
            case .telnet, .serial, .local:
                passwordCredential = nil
            }
        } else {
            passwordCredential = nil
        }

        let environment = try SSHKeyService.backgroundAuthenticationEnvironment(
            settings: settings,
            passwordCredential: passwordCredential,
            proxyPasswordCredential: settings.proxyMode == .none ? nil : KeychainService.credentialReference(
                profileID: settings.profileID,
                kind: .proxy
            ),
            jumpHostPasswordCredential: settings.jumpHostProfileID.map {
                KeychainService.credentialReference(profileID: $0, kind: .ssh)
            },
            requiresUserPresence: false
        )
        let snapshot = try await TerminalRemoteContextService.discover(
            settings: settings,
            environment: environment
        )
        persistDetectedOperatingSystem(snapshot, for: connection)
        return snapshot
    }

    private func persistDetectedOperatingSystem(
        _ snapshot: TerminalRemoteContextSnapshot,
        for connection: TerminalTabConnection
    ) {
        guard let profileID = connection.profileID,
              let index = profiles.firstIndex(where: {
                  $0.id == profileID && $0.connectionType == .ssh
              })
        else { return }

        let label = snapshot.systemLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return }
        let osID = snapshot.osID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let osLike = snapshot.osLike.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard profiles[index].detectedOperatingSystem != label
                || profiles[index].detectedOperatingSystemID != osID
                || profiles[index].detectedOperatingSystemLike != osLike
        else { return }

        profiles[index].detectedOperatingSystem = label
        profiles[index].detectedOperatingSystemID = osID
        profiles[index].detectedOperatingSystemLike = osLike
        profiles[index].operatingSystemDetectedAt = snapshot.refreshedAt ?? Date()
    }

    func reconnectSelectedProfile() {
        guard selectedProfile.connectionType == .rdp else { return }
        reconnectCandidateProfileIDs.remove(selectedProfile.id)
        connectProfile(
            selectedProfile.id,
            typedPassword: password,
            typedGatewayPassword: gatewayPassword,
            automatic: false
        )
    }

    func connectFavorite(profileID: UUID) {
        connectProfile(
            profileID,
            typedPassword: "",
            typedGatewayPassword: "",
            automatic: false
        )
    }

    func sendRDPCommand(_ command: RDPSessionCommand, profileID: UUID) {
        guard let runtime = managedSessions[profileID] else { return }
        if command == .disconnect {
            requestDisconnect(profileID: profileID, interruptionReason: nil)
            return
        }
        do {
            try RDPSessionCommandSender.send(
                command,
                to: runtime.connection.commandPipeURL
            )
            statusMessage = UpdateLocalization.text(ru: "Команда «\(command.title)» отправлена в «\(runtime.profileName)»", en: "Command “\(command.title)” sent to “\(runtime.profileName)”")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func showRDPControlPanel() {
        RDPSessionControlPanelController.shared.show(model: self)
    }

    func setMicrophoneEnabled(_ enabled: Bool, profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].redirectMicrophone = enabled
        statusMessage = UpdateLocalization.text(ru: "Настройка микрофона сохранена; переподключите RDP для применения", en: "Microphone setting saved; reconnect RDP to apply it")
    }

    func setCameraEnabled(_ enabled: Bool, profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].redirectCamera = enabled
        statusMessage = UpdateLocalization.text(ru: "Настройка камеры сохранена; переподключите RDP для применения", en: "Camera setting saved; reconnect RDP to apply it")
    }

    func setSoundEnabled(_ enabled: Bool, profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].audioMode = enabled ? .local : .muted
        statusMessage = UpdateLocalization.text(ru: "Настройка звука сохранена; переподключите RDP для применения", en: "Audio setting saved; reconnect RDP to apply it")
    }

    func reconnect(profileID: UUID) {
        guard let runtime = managedSessions[profileID] else {
            connectFavorite(profileID: profileID)
            return
        }
        guard let target = runtime.reconnectTarget, target.matchingProfile(in: profiles) != nil else {
            errorMessage = staleRDPReconnectMessage
            return
        }
        requestDisconnect(profileID: profileID, interruptionReason: nil)
        Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<30 {
                if self.managedSessions[profileID] == nil {
                    guard target.matchingProfile(in: self.profiles) != nil else {
                        self.errorMessage = self.staleRDPReconnectMessage
                        return
                    }
                    self.connectFavorite(profileID: profileID)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            self.errorMessage = UpdateLocalization.text(ru: "RDP не успел завершиться; повторите переподключение", en: "RDP did not stop in time; try reconnecting again")
        }
    }

    private var staleRDPReconnectMessage: String {
        UpdateLocalization.text(
            ru: "Переподключение отменено. Проверьте профиль и подключитесь вручную.",
            en: "Reconnect canceled. Check the profile and connect manually."
        )
    }

    func disconnect() {
        disconnect(profileID: selectedProfile.id)
    }

    func disconnect(profileID: UUID) {
        cancelRDPSmartReconnect(profileID)
        if isSSHTerminalRunning(profileID: profileID) {
            if let workspace = terminalWorkspaces[profileID] {
                workspace.stopAll()
                statusMessage = UpdateLocalization.text(ru: "Завершаем SSH-сессии профиля…", en: "Ending the profile’s SSH sessions…")
            } else {
                sshTerminalSessions[profileID]?.stop()
                statusMessage = UpdateLocalization.text(ru: "Завершаем SSH-сессию…", en: "Ending the SSH session…")
            }
        } else {
            requestDisconnect(profileID: profileID, interruptionReason: nil)
        }
    }

    func disconnectAll() {
        for profileID in Array(rdpReconnectTasks.keys) {
            cancelRDPSmartReconnect(profileID)
        }
        terminalReconnectTasks.values.forEach { $0.cancel() }
        terminalReconnectTasks.removeAll()
        for ruleID in Array(sshTunnelReconnectTasks.keys) {
            cancelSSHTunnelSmartReconnect(ruleID)
        }
        for profileID in Array(managedSessions.keys) {
            requestDisconnect(profileID: profileID, interruptionReason: nil)
        }
        for terminal in sshTerminalSessions.values where terminal.isRunning {
            terminal.stop()
        }
        terminalWorkspaces.values.forEach { $0.stopAll() }
    }

    func stopAllSSHTunnels() {
        let ruleIDs = Set(managedSSHTunnels.keys).union(sshTunnelReconnectProgress.keys)
        for ruleID in ruleIDs {
            stopSSHTunnel(ruleID)
        }
    }

    func stopAllSSHTerminals() {
        for (id, terminal) in sshTerminalSessions
        where id != Self.localTerminalWorkspaceID && terminal.isRunning {
            terminal.stop()
        }
        terminalWorkspaces
            .filter { $0.key != Self.localTerminalWorkspaceID }
            .values
            .forEach { $0.stopAll() }
    }

    func stopAllLocalTerminals() {
        terminalWorkspaces[Self.localTerminalWorkspaceID]?.stopAll()
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        let window = mainWorkspaceWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) })
        window?.makeKeyAndOrderFront(nil)
    }

    func quitApplication() {
        SSHKeyService.stopManagedAgent()
        NSApp.terminate(nil)
    }

    func revealSessionLog(profileID: UUID? = nil) {
        let id = profileID ?? selectedProfile.id
        guard let url = sessions[id]?.logURL ?? lastSessionLogURLs[id] else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func hasConnectionCenterLog(_ source: ConnectionCenterSource) -> Bool {
        connectionCenterLogURL(for: source) != nil
    }

    func revealConnectionCenterLog(_ source: ConnectionCenterSource) {
        guard let url = connectionCenterLogURL(for: source) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func rdpCapturePermissionEvidence() -> RDPCapturePermissionEvidence {
        let fileManager = FileManager.default
        let workspace = NativeCloudWorkspace.current
        let logsDirectory = workspace.supportDirectory.appendingPathComponent("Logs", isDirectory: true)
        var candidates = sessions.values.map(\.logURL)
            + Array(lastSessionLogURLs.values)

        let scopedPath = logsDirectory.standardizedFileURL.path
        if workspace.isLegacy || logsDirectory.resolvingSymlinksInPath().path == scopedPath,
           let persisted = try? fileManager.contentsOfDirectory(
            at: logsDirectory,
            includingPropertiesForKeys: [
                .contentModificationDateKey,
                .isRegularFileKey
            ],
            options: [.skipsHiddenFiles]
        ) {
            candidates += persisted.filter { url in
                url.lastPathComponent.hasPrefix("session-")
                    && url.pathExtension.lowercased() == "log"
            }
        }
        if !workspace.isLegacy {
            candidates = candidates.filter { url in
                url.resolvingSymlinksInPath().deletingLastPathComponent().path == scopedPath
            }
        }

        var seen = Set<URL>()
        let ordered = candidates
            .filter { seen.insert($0.standardizedFileURL).inserted }
            .sorted { lhs, rhs in
                let left = (try? lhs.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate) ?? .distantPast
                let right = (try? rhs.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate) ?? .distantPast
                return left > right
            }
            .prefix(20)

        let logs = ordered.compactMap { url -> String? in
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                return nil
            }
            defer { try? handle.close() }
            do {
                guard let data = try handle.read(upToCount: 262_144) else {
                    return nil
                }
                return String(decoding: data, as: UTF8.self)
            } catch {
                return nil
            }
        }
        return RDPCapturePermissionEvidence.parse(logs: Array(logs))
    }

    private func connectionCenterLogURL(for source: ConnectionCenterSource) -> URL? {
        switch source {
        case let .rdp(profileID):
            sessions[profileID]?.logURL ?? lastSessionLogURLs[profileID]
        case let .profileTunnel(_, ruleID), let .independentTunnel(ruleID):
            managedSSHTunnels[ruleID]?.logURL ?? lastSSHTunnelLogURLs[ruleID]
        case .terminal, .sftp:
            nil
        }
    }

    func checkForUpdates() {
        showsUpdatePopover = true
        checkForUpdates(announcesUpToDate: true)
    }

    func checkForUpdatesFromSettings() {
        // Settings keeps this feedback in its own window.
        checkForUpdates(announcesUpToDate: false)
    }

    func selectUpdateChannel(_ channel: UpdateChannel) {
        guard channel != updateChannel, updateDownloadStage != .installing else { return }
        updateChannelGeneration = UUID()
        updateRequestTask?.cancel()
        updateRequestTask = nil
        updateDownloadTask?.cancel()
        updateDownloadTask = nil
        isCheckingForUpdates = false
        isDownloadingUpdate = false
        clearDownloadState()
        availableOfficialUpdate = nil
        availableCommunityUpdate = nil
        availableGitHubRelease = nil
        incompatibleUpdate = nil
        updateCheckFailed = false
        updateMessage = nil
        updateChannel = channel
        UserDefaults.standard.set(channel.rawValue, forKey: "SelectiveRemote.update.channel.v1")
        lastSuccessfulUpdateCheckDate = storedUpdateCheckDate
        if automaticallyCheckForUpdates { checkForUpdates(announcesUpToDate: false) }
    }

    private var storedUpdateCheckDate: Date? {
        let timestamp = UserDefaults.standard.double(forKey: lastSuccessfulUpdateCheckKey)
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }

    private func checkForUpdatesAutomatically() {
        guard automaticallyCheckForUpdates else { return }
        if let lastCheck = lastSuccessfulUpdateCheckDate,
           Date().timeIntervalSince(lastCheck) < 5 * 60 * 60 { return }
        checkForUpdates(announcesUpToDate: false)
    }

    private func checkForUpdates(announcesUpToDate: Bool) {
        guard !isUpdateOperationInProgress else { return }
        let channel = updateChannel
        let generation = updateChannelGeneration
        isCheckingForUpdates = true
        if announcesUpToDate {
            updateMessage = nil
        }
        updateRequestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.updateChannelGeneration == generation {
                    self.updateRequestTask = nil
                    self.isCheckingForUpdates = false
                    self.finishQueuedUpdateInstallation()
                }
            }
            do {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                    ?? "0.0.0"
                let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0
                let releaseVersion = UpdateService.configuredReleaseVersion()
                let result = try await UpdateService.check(
                    feedURL: try? UpdateService.configuredFeedURL(channel: .stable),
                    prereleaseFeedURL: channel == .prerelease
                        ? try? UpdateService.configuredFeedURL(channel: .prerelease) : nil,
                    channel: channel,
                    allowsInAppInstallation: supportsAutomaticUpdateInstallation,
                    currentVersion: version,
                    currentBuild: build,
                    currentReleaseVersion: releaseVersion,
                    communityConfiguration: CommunityUpdateTrust.configuration()
                )
                guard self.updateChannelGeneration == generation, !Task.isCancelled,
                      !isDownloadingUpdate, updateDownloadStage != .installing else { return }
                updateCheckFailed = false
                let successfulCheckDate = Date()
                lastSuccessfulUpdateCheckDate = successfulCheckDate
                UserDefaults.standard.set(
                    successfulCheckDate.timeIntervalSince1970,
                    forKey: lastSuccessfulUpdateCheckKey
                )
                let official: SelectiveRemoteUpdateManifest?
                if case let .available(manifest) = result { official = manifest } else { official = nil }
                let community: CommunitySignedUpdate?
                if case let .communityAvailable(update) = result { community = update } else { community = nil }
                let github: GitHubUpdateRelease?
                if case let .githubRelease(release) = result { github = release } else { github = nil }
                let downloadedFileMissing = downloadedUpdateDMGURL.map {
                    !FileManager.default.fileExists(atPath: $0.path)
                } ?? false
                if availableOfficialUpdate != official || availableCommunityUpdate != community
                    || availableGitHubRelease != github || downloadedFileMissing {
                    clearDownloadState()
                }
                availableOfficialUpdate = official
                availableCommunityUpdate = community
                availableGitHubRelease = github
                incompatibleUpdate = nil

                switch result {
                case .upToDate:
                    if announcesUpToDate {
                        let installedVersion = releaseVersion ?? version
                        updateMessage = UpdateLocalization.text(ru: "Установлена актуальная версия \(AppBrand.name) \(installedVersion).", en: "The current version \(AppBrand.name) \(installedVersion) is installed.")
                    }
                case let .available(manifest):
                    if hasAttemptedAutomaticInstallation(manifest), updateInstallError == nil {
                        updateInstallError = UpdateLocalization.text(
                            ru: "Автоматическая установка этой сборки уже запускалась. Можно повторить вручную.",
                            en: "Automatic installation of this build was already attempted. You can retry manually."
                        )
                    }
                    if !canInstallUpdateAutomatically || updateInstallError != nil {
                        announceAvailableUpdate(
                            manifest.displayVersion,
                            message: UpdateLocalization.text(
                                ru: "Доступна новая версия \(AppBrand.name) \(manifest.displayVersion).",
                                en: "Version \(manifest.displayVersion) of \(AppBrand.name) is available."
                            ),
                            manualCheck: announcesUpToDate
                        )
                    }
                case let .incompatible(manifest):
                    incompatibleUpdate = manifest
                    let minimum = manifest.minimumMacOS
                        ?? UpdateLocalization.text(ru: "более новая версия macOS", en: "a newer version of macOS")
                    if announcesUpToDate {
                        updateMessage = UpdateLocalization.text(
                            ru: "Доступна \(AppBrand.name) \(manifest.displayVersion), но для неё требуется macOS \(minimum) или новее.",
                            en: "\(AppBrand.name) \(manifest.displayVersion) is available, but it requires macOS \(minimum) or later."
                        )
                    }
                case let .communityAvailable(update):
                    let version = update.manifest.displayVersion
                    announceAvailableUpdate(
                        version,
                        message: UpdateLocalization.text(
                            ru: "Доступна новая версия \(AppBrand.name) \(version).",
                            en: "Version \(version) of \(AppBrand.name) is available."
                        ),
                        manualCheck: announcesUpToDate
                    )
                case let .githubRelease(release):
                    announceAvailableUpdate(
                        release.version,
                        message: UpdateLocalization.text(
                            ru: "Доступна новая версия \(AppBrand.name) \(release.version).",
                            en: "A new version of \(AppBrand.name), \(release.version), is available."
                        ),
                        manualCheck: announcesUpToDate
                    )
                }
                applyAutomaticUpdateSettings()
            } catch is CancellationError {
                return
            } catch {
                guard self.updateChannelGeneration == generation, !Task.isCancelled else { return }
                cancelQueuedAutomaticInstallation()
                updateCheckFailed = true
                if announcesUpToDate {
                    updateMessage = UpdateLocalization.text(ru: "Не удалось проверить обновления: \(error.localizedDescription)", en: "Unable to check for updates: \(error.localizedDescription)")
                }
            }
        }
    }

    private func announceAvailableUpdate(
        _ version: String,
        message: String,
        manualCheck: Bool
    ) {
        if manualCheck {
            updateMessage = message
        } else if NSApp?.isActive != true {
            notifyUpdateIfNeeded(version: version)
        }
    }

    func dismissUpdateMessage() {
        if updateMessage != nil, !updateCheckFailed {
            markAvailableUpdateSeen()
        }
        updateMessage = nil
    }

    private func clearDownloadState() {
        cancelQueuedAutomaticInstallation()
        updateInstallRequest = nil
        downloadedUpdateDMGURL = nil
        downloadedUpdateUsesCustomDestination = false
        updateInstallError = nil
        updateDownloadProgress = nil
        updateDownloadStage = .idle
    }

    func openGitHubUpdateRelease() {
        guard let release = availableGitHubRelease else { return }
        NSWorkspace.shared.open(release.pageURL)
    }

    func requestAvailableUpdateInstallation() {
        guard canInstallAvailableUpdateAndRestart else { return }
        updateInstallationRolledBack = false
        updateInstallRequest = .user
        if downloadedUpdateDMGURL == nil, !isDownloadingUpdate {
            downloadAvailableUpdate()
        }
        finishQueuedUpdateInstallation()
    }

    private var canInstallUpdateAutomatically: Bool {
        supportsAutomaticUpdateInstallation && automaticallyCheckForUpdates
            && automaticallyDownloadUpdates && automaticallyInstallUpdates
    }

    private var isIdleForAutomaticUpdate: Bool {
        !isSessionRunning && runningSSHTunnelCount == 0
            && runningSSHTerminalCount == 0 && runningLocalTerminalCount == 0
            && sftpWorkspace.activeTransferCount == 0 && NSApp?.modalWindow == nil
            && NSApp?.windows.contains { $0.attachedSheet != nil } != true
    }

    private func automaticInstallAttemptID(_ manifest: SelectiveRemoteUpdateManifest) -> String {
        "\(manifest.displayVersion):\(manifest.build)"
    }

    private var automaticInstallAttempts: [String] {
        UserDefaults.standard.stringArray(forKey: automaticInstallAttemptsKey) ?? []
    }

    private func hasAttemptedAutomaticInstallation(_ manifest: SelectiveRemoteUpdateManifest) -> Bool {
        automaticInstallAttempts.contains(automaticInstallAttemptID(manifest))
    }

    private func applyAutomaticUpdateSettings() {
        guard updateDownloadStage != .installing else { return }
        let previouslyAttempted = availableOfficialUpdate.map(hasAttemptedAutomaticInstallation) ?? false
        if canInstallUpdateAutomatically, hasOfficialUpdate,
           !previouslyAttempted, updateInstallError == nil {
            if updateInstallRequest == nil { updateInstallRequest = .automatic }
        } else {
            cancelQueuedAutomaticInstallation()
        }
        if automaticallyCheckForUpdates, automaticallyDownloadUpdates, !previouslyAttempted,
           availableUpdateDownloadURL != nil, downloadedUpdateDMGURL == nil,
           !isDownloadingUpdate, updateInstallError == nil {
            downloadAvailableUpdate()
        }
        finishQueuedUpdateInstallation()
    }

    private func cancelQueuedAutomaticInstallation() {
        if updateInstallRequest == .automatic { updateInstallRequest = nil }
        updateInstallRetryTask?.cancel()
        updateInstallRetryTask = nil
    }

    private func finishQueuedUpdateInstallation() {
        guard hasInstallableUpdate, !isCheckingForUpdates, !isDownloadingUpdate, updateDownloadStage == .ready,
              let request = updateInstallRequest else { return }
        if request == .automatic {
            guard canInstallUpdateAutomatically else {
                cancelQueuedAutomaticInstallation()
                return
            }
            guard isIdleForAutomaticUpdate else {
                if updateInstallRetryTask == nil {
                    updateInstallRetryTask = Task { @MainActor [weak self] in
                        do {
                            try await Task.sleep(for: .seconds(5))
                        } catch {
                            return
                        }
                        guard let self, !Task.isCancelled else { return }
                        self.updateInstallRetryTask = nil
                        self.finishQueuedUpdateInstallation()
                    }
                }
                return
            }
        }
        cancelQueuedAutomaticInstallation()
        updateInstallRequest = nil
        installDownloadedUpdateAndRestart(automatically: request == .automatic)
    }

    func downloadAvailableUpdate() {
        guard let sourceURL = availableUpdateDownloadURL else { return }
        let destinationURL = automaticUpdateDownloadDirectoryPath.map {
            URL(fileURLWithPath: $0, isDirectory: true)
                .appendingPathComponent(sourceURL.lastPathComponent)
        }
        downloadAvailableUpdate(
            to: destinationURL,
            userSelectedDestination: destinationURL != nil
        )
    }

    func chooseAutomaticUpdateDownloadDirectory() {
        let panel = NSOpenPanel()
        panel.title = UpdateLocalization.text(
            ru: "Выберите каталог для автоматических обновлений",
            en: "Choose a Folder for Automatic Updates"
        )
        panel.prompt = UpdateLocalization.text(ru: "Выбрать", en: "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let automaticUpdateDownloadDirectoryPath {
            panel.directoryURL = URL(
                fileURLWithPath: automaticUpdateDownloadDirectoryPath,
                isDirectory: true
            )
        }
        guard panel.runModal() == .OK, let directoryURL = panel.url else { return }
        automaticUpdateDownloadDirectoryPath = directoryURL.standardizedFileURL.path
    }

    func resetAutomaticUpdateDownloadDirectory() {
        automaticUpdateDownloadDirectoryPath = nil
    }

    func downloadAvailableUpdateChoosingDestination() {
        guard let sourceURL = availableUpdateDownloadURL,
              !isDownloadingUpdate else { return }
        let panel = NSSavePanel()
        panel.title = UpdateLocalization.text(
            ru: "Сохранить обновление Selective Remote",
            en: "Save Selective Remote Update"
        )
        panel.nameFieldStringValue = sourceURL.lastPathComponent
        panel.allowedContentTypes = [.diskImage]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = UpdateLocalization.text(ru: "Сохранить", en: "Save")
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        downloadAvailableUpdate(to: destinationURL, userSelectedDestination: true)
    }

    private func downloadAvailableUpdate(to destinationURL: URL?, userSelectedDestination: Bool) {
        guard let sourceURL = availableUpdateDownloadURL,
              !isDownloadingUpdate, updateDownloadStage != .installing else { return }
        let publishedSHA256 = availableCommunityUpdate?.sha256 ?? availableGitHubRelease?.download?.sha256
        let publishedByteCount = availableCommunityUpdate?.byteCount
        let generation = updateChannelGeneration
        isDownloadingUpdate = true
        updateDownloadProgress = nil
        updateDownloadStage = .downloading
        updateInstallError = nil
        updateDownloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.updateChannelGeneration == generation {
                    self.updateDownloadTask = nil
                    self.isDownloadingUpdate = false
                    self.finishQueuedUpdateInstallation()
                }
            }
            do {
                let downloadedURL = try await UpdateInstaller.downloadAndValidateDMG(
                    from: sourceURL,
                    destinationURL: destinationURL,
                    publishedSHA256: publishedSHA256,
                    publishedByteCount: publishedByteCount,
                    progress: { [weak self] value in
                        guard let self, self.updateChannelGeneration == generation,
                              self.updateDownloadProgress != value else { return }
                        self.updateDownloadProgress = value
                    },
                    stage: { [weak self] stage in
                        guard let self, self.updateChannelGeneration == generation else { return }
                        self.updateDownloadStage = stage
                    }
                )
                guard self.updateChannelGeneration == generation, !Task.isCancelled else { return }
                self.downloadedUpdateDMGURL = downloadedURL
                self.downloadedUpdateUsesCustomDestination = userSelectedDestination
                self.updateDownloadStage = .ready
            } catch is CancellationError {
                return
            } catch {
                guard self.updateChannelGeneration == generation, !Task.isCancelled else { return }
                self.cancelQueuedAutomaticInstallation()
                self.updateInstallRequest = nil
                self.updateDownloadStage = .idle
                self.updateInstallError = error.localizedDescription
            }
        }
    }

    private func installDownloadedUpdateAndRestart(automatically: Bool) {
        guard !isDownloadingUpdate, updateDownloadStage != .installing,
              let downloadedUpdateDMGURL, hasInstallableUpdate else { return }
        updateInstallError = nil
        updateDownloadStage = .installing
        if let community = availableCommunityUpdate {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let mounted = try await UpdateInstaller.mountValidatedCommunityDMG(
                        downloadedUpdateDMGURL, expected: community
                    )
                    try UpdateInstaller.installAndRestart(mounted, retention: .keepAfterInstallation)
                } catch {
                    self.updateDownloadStage = .ready
                    self.updateInstallError = error.localizedDescription
                }
            }
            return
        }

        guard let manifest = availableOfficialUpdate else {
            updateDownloadStage = .ready
            return
        }
        let defaults = UserDefaults.standard
        var attemptsBeforeHandoff: [String]?
        do {
            let mounted = try UpdateInstaller.mountValidatedDMG(downloadedUpdateDMGURL, expected: manifest)
            if automatically {
                let attempt = automaticInstallAttemptID(manifest)
                let previousAttempts = automaticInstallAttempts.filter { $0 != attempt }
                attemptsBeforeHandoff = previousAttempts
                defaults.set(Array((previousAttempts + [attempt]).suffix(12)), forKey: automaticInstallAttemptsKey)
                guard defaults.synchronize() else {
                    try? NSWorkspace.shared.unmountAndEjectDevice(at: mounted.mountURL)
                    throw UpdateInstallerError.installerLaunchFailed
                }
            }
            try UpdateInstaller.installAndRestart(
                mounted,
                retention: downloadedUpdateUsesCustomDestination
                    ? .keepAfterInstallation
                    : .removeAfterInstallation
            )
        } catch {
            if let attemptsBeforeHandoff {
                defaults.set(attemptsBeforeHandoff, forKey: automaticInstallAttemptsKey)
                _ = defaults.synchronize()
            }
            updateDownloadStage = .ready
            updateInstallError = error.localizedDescription
        }
    }

    func openDownloadedCommunityUpdate() {
        guard canOpenDownloadedCommunityUpdate, let downloadedUpdateDMGURL else { return }
        openUpdateImage(downloadedUpdateDMGURL)
    }

    private func openUpdateImage(_ image: URL) {
        if !NSWorkspace.shared.open(image) {
            updateInstallError = UpdateLocalization.text(
                ru: "Не удалось открыть скачанный DMG.",
                en: "Unable to open the downloaded DMG."
            )
        }
    }

    func revealDownloadedUpdate() {
        guard let downloadedUpdateDMGURL else { return }
        UpdateInstaller.revealDMG(downloadedUpdateDMGURL)
    }

    func openAvailableReleaseNotes() {
        guard let manifest = availableUpdateManifest else {
            openInstalledReleaseNotes()
            return
        }
        UpdateReleaseNotesWindowController.shared.show(
            manifest: manifest,
            currentVersion: AppBuildInfo.version
        )
    }

    func openInstalledReleaseNotes() {
        UpdateReleaseNotesWindowController.shared.showInstalledHistory(
            currentVersion: AppBuildInfo.version
        )
    }

    func presentWhatsNewAfterUpgradeIfNeeded() {
        let currentVersion = AppBuildInfo.version
        let versionParts = currentVersion.split(separator: ".", omittingEmptySubsequences: false)
        guard versionParts.count >= 2,
              versionParts.allSatisfy({ Int($0) != nil })
        else { return }

        let defaults = UserDefaults.standard
        let previousVersion = defaults.string(forKey: lastLaunchedVersionKey)
        defaults.set(currentVersion, forKey: lastLaunchedVersionKey)

        guard defaults.string(forKey: lastShownPostUpdateVersionKey) != currentVersion else {
            return
        }

        guard let previousVersion else {
            // 0.21.9 is the first build that stores lastLaunchedVersion. On this
            // bootstrap launch, show the installed history once. Later upgrades
            // have an exact previousVersion and show only the skipped releases.
            defaults.set(currentVersion, forKey: lastShownPostUpdateVersionKey)
            UpdateReleaseNotesWindowController.shared.showInstalledHistory(
                currentVersion: currentVersion
            )
            return
        }

        guard UpdateReleaseNotesParser.compareVersions(
            previousVersion,
            currentVersion
        ) == .orderedAscending else { return }

        defaults.set(currentVersion, forKey: lastShownPostUpdateVersionKey)
        runPostUpgradeHealthCheckIfNeeded(currentVersion: currentVersion)
        UpdateReleaseNotesWindowController.shared.showPostUpdate(
            previousVersion: previousVersion,
            currentVersion: currentVersion
        )
    }

    private func runPostUpgradeHealthCheckIfNeeded(currentVersion: String) {
        let defaults = UserDefaults.standard
        guard defaults.string(
            forKey: lastPostUpgradeHealthCheckVersionKey
        ) != currentVersion else { return }
        defaults.set(currentVersion, forKey: lastPostUpgradeHealthCheckVersionKey)

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }

            let results = await SystemDiagnosticsCheckService
                .runPostUpgradeCriticalChecks()
            let attention = results.filter { item in
                item.status == .failed
                    || (item.id == "app-location" && item.status == .warning)
            }
            guard !attention.isEmpty else { return }

            let names = attention.map(\.title).joined(separator: ", ")
            self.postUpgradeHealthWarning = UpdateLocalization.text(
                ru: "После обновления требуется проверить: \(names). Откройте Центр диагностики — автоматические исправления не выполнялись.",
                en: "After the update, check: \(names). Open Diagnostics Center; no automatic fixes were performed."
            )
        }
    }

    func markAvailableUpdateSeen() {
        guard let version = availableUpdateVersion else { return }
        UserDefaults.standard.set(version, forKey: lastSeenUpdateVersionKey)
    }

    private nonisolated static func notificationAuthorizationStatusRawValue() async -> Int {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus.rawValue)
            }
        }
    }

    private func notifyUpdateIfNeeded(version: String) {
        let generation = updateChannelGeneration
        let defaults = UserDefaults.standard
        let lastVersion = defaults.string(forKey: lastNotifiedUpdateVersionKey)
        let lastTimestamp = defaults.double(forKey: lastNotifiedUpdateDateKey)
        let lastDate = lastTimestamp > 0 ? Date(timeIntervalSince1970: lastTimestamp) : nil
        let now = Date()
        let seenVersion = defaults.string(forKey: lastSeenUpdateVersionKey)
        guard UpdateNotificationPolicy.shouldNotify(
            version: version,
            seenVersion: seenVersion,
            lastVersion: lastVersion,
            lastDate: lastDate,
            now: now
        ) else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let center = UNUserNotificationCenter.current()
            do {
                let authorizationStatus = await Self.notificationAuthorizationStatusRawValue()
                var allowed = authorizationStatus == UNAuthorizationStatus.authorized.rawValue
                    || authorizationStatus == UNAuthorizationStatus.provisional.rawValue
                if authorizationStatus == UNAuthorizationStatus.notDetermined.rawValue {
                    guard self.updateChannelGeneration == generation else { return }
                    allowed = try await center.requestAuthorization(options: [.alert, .sound])
                }
                guard allowed, self.updateChannelGeneration == generation else { return }
                let content = UNMutableNotificationContent()
                content.title = AppBrand.name
                content.body = UpdateLocalization.text(ru: "Доступно обновление \(version)", en: "Update \(version) is available")
                content.sound = .default
                let request = UNNotificationRequest(
                    identifier: "selective-remote-update-\(version)",
                    content: content,
                    trigger: nil
                )
                try await center.add(request)
                guard self.updateChannelGeneration == generation else { return }
                UserDefaults.standard.set(version, forKey: self.lastNotifiedUpdateVersionKey)
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: self.lastNotifiedUpdateDateKey)
            } catch {
                // Notifications are optional; update discovery must remain usable without permission.
            }
        }
    }

    private func connectProfile(
        _ profileID: UUID,
        typedPassword: String,
        typedGatewayPassword: String,
        automatic: Bool,
        smartReconnectAttempt: Int? = nil
    ) {
        guard let profile = profiles.first(where: { $0.id == profileID }) else { return }
        connectRDPProfile(
            profile,
            typedPassword: typedPassword,
            typedGatewayPassword: typedGatewayPassword,
            automatic: automatic,
            smartReconnectAttempt: smartReconnectAttempt,
            allowsStoredCredentials: true,
            persistsProfileState: true
        )
    }

    private func connectRDPProfile(
        _ profile: ConnectionProfile,
        typedPassword: String,
        typedGatewayPassword: String,
        automatic: Bool,
        smartReconnectAttempt: Int?,
        allowsStoredCredentials: Bool,
        persistsProfileState: Bool
    ) {
        let profileID = profile.id
        if smartReconnectAttempt == nil {
            cancelRDPSmartReconnect(profileID)
        }
        guard profile.connectionType == .rdp else { return }
        guard !isSessionRunning(profileID: profileID) else {
            if !automatic { errorMessage = SelectiveRemoteAppError.profileAlreadyRunning.localizedDescription }
            return
        }

        let availableIDs = Set(displays.map(\.id))
        let missingCount = profile.selectedDisplayIDs.subtracting(availableIDs).count
        guard var runtimeProfile = DisplaySelectionResolver.runtimeProfile(
            from: profile,
            displays: displays
        ) else {
            if persistsProfileState {
                reconnectCandidateProfileIDs.insert(profileID)
            }
            if !automatic {
                if missingCount > 0 {
                    errorMessage = SelectiveRemoteAppError.selectedDisplaysUnavailable(missingCount).localizedDescription
                } else {
                    errorMessage = FreeRDPError.noSelectedMonitors.localizedDescription
                }
            }
            return
        }

        if smartReconnectAttempt != nil {
            runtimeProfile = RDPMonitorReconnectTopology.applyingStableAutomaticOrigins(
                to: runtimeProfile,
                savedProfile: profile,
                stableOrigins: rdpStableAutomaticTopologyOrigins[profileID]
            )
        }

        let currentPlacements = VirtualTopologyMapper.layout(
            displays: displays,
            selectedIDs: runtimeProfile.selectedDisplayIDs,
            primaryID: runtimeProfile.primaryDisplayID,
            mode: runtimeProfile.displayLayoutMode,
            customOrigins: runtimeProfile.virtualDisplayOrigins
        )
        guard !currentPlacements.isEmpty else {
            if !automatic { errorMessage = FreeRDPError.noSelectedMonitors.localizedDescription }
            return
        }
        guard runtimeProfile.displayLayoutMode != .custom
                || !VirtualTopologyMapper.hasOverlaps(currentPlacements)
        else {
            if !automatic { errorMessage = SelectiveRemoteAppError.overlappingDisplays.localizedDescription }
            return
        }

        // A normal/manual start with the complete automatic display set defines
        // the baseline order for subsequent monitor hot-plug reconnects.
        if persistsProfileState,
           smartReconnectAttempt == nil,
           profile.displayLayoutMode == .automatic,
           runtimeProfile.selectedDisplayIDs == profile.selectedDisplayIDs {
            rdpStableAutomaticTopologyOrigins[profileID] =
                VirtualTopologyMapper.origins(from: currentPlacements)
        }

        do {
            let connectionPassword: String
            if allowsStoredCredentials {
                connectionPassword = try resolvedPassword(
                    typed: typedPassword,
                    profileID: profileID,
                    kind: .rdp
                )
            } else {
                guard !typedPassword.isEmpty else {
                    throw SelectiveRemoteAppError.rdpPasswordRequired
                }
                connectionPassword = typedPassword
            }
            let resolvedGatewayPassword: String
            if profile.gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedGatewayPassword = ""
            } else if allowsStoredCredentials {
                resolvedGatewayPassword = try resolvedPassword(
                    typed: typedGatewayPassword,
                    profileID: profileID,
                    kind: .gateway,
                    required: false
                )
            } else {
                resolvedGatewayPassword = typedGatewayPassword
            }

            let connection = try freeRDP.launch(
                profile: runtimeProfile,
                displays: displays,
                password: connectionPassword,
                gatewayPassword: resolvedGatewayPassword
            )
            let runtime = ManagedRDPSession(
                profile: runtimeProfile,
                connection: connection,
                persistsProfileState: persistsProfileState,
                smartReconnectAttempt: smartReconnectAttempt
            )
            rdpActivityIDs[profileID] = connectionActivity.begin(
                kind: .rdp,
                profileID: persistsProfileState ? profileID : nil,
                profileName: profile.friendlyName,
                target: profile.host,
                route: profile.gatewayHost.isEmpty ? nil : profile.gatewayHost
            )
            managedSessions[profileID] = runtime
            sessions[profileID] = runtime.summary
            if persistsProfileState {
                reconnectCandidateProfileIDs.remove(profileID)
            }
            if persistsProfileState, selectedProfileID == profileID {
                password = ""
                gatewayPassword = ""
            }
            if let smartReconnectAttempt {
                rdpReconnectTasks[profileID] = nil
                rdpReconnectProgress[profileID] = SmartReconnectProgress(
                    attempt: smartReconnectAttempt,
                    maximumAttempts: SmartReconnectPolicy.maximumAttempts,
                    nextAttemptAt: nil,
                    reason: UpdateLocalization.text(ru: "Восстановление RDP-сессии", en: "Reconnecting RDP session"),
                    displayReason: rdpReconnectProgress[profileID]?.displayReason
                )
            }
            startSessionMonitorIfNeeded()
            if let smartReconnectAttempt {
                setDisplayStatus(.reconnecting(smartReconnectAttempt, SmartReconnectPolicy.maximumAttempts))
            } else if missingCount > 0 {
                statusMessage = UpdateLocalization.text(ru: "FreeRDP запущен; недоступные мониторы временно пропущены: \(missingCount)", en: "FreeRDP started; \(missingCount) unavailable monitors temporarily skipped")
            } else {
                statusMessage = UpdateLocalization.text(ru: "FreeRDP запущен для «\(profile.friendlyName)», ожидаем окно…", en: "FreeRDP started for “\(profile.friendlyName)”; waiting for the window…")
            }
            errorMessage = nil
        } catch {
            if smartReconnectAttempt != nil {
                cancelRDPSmartReconnect(profileID)
            }
            if !automatic || selectedProfileID == profileID {
                errorMessage = error.localizedDescription
                statusMessage = UpdateLocalization.text(ru: "Подключение не запущено", en: "Connection did not start")
            }
            connectionActivity.recordFailure(
                kind: .rdp,
                profileID: persistsProfileState ? profileID : nil,
                profileName: profile.friendlyName,
                target: profile.host,
                route: profile.gatewayHost.isEmpty ? nil : profile.gatewayHost,
                errorMessage: error.localizedDescription
            )
            if persistsProfileState {
                reconnectCandidateProfileIDs.insert(profileID)
            }
        }
    }

    private func resolvedPassword(
        typed: String,
        profileID: UUID,
        kind: KeychainCredentialKind,
        required: Bool = true
    ) throws -> String {
        if !typed.isEmpty { return typed }
        let marker = kind == .rdp
            ? passwordStoredProfileIDs.contains(profileID.uuidString)
            : gatewayPasswordStoredProfileIDs.contains(profileID.uuidString)
        if marker {
            if let stored = try KeychainService.readPassword(profileID: profileID, kind: kind),
               !stored.isEmpty {
                return stored
            }
            setPasswordStored(false, profileID: profileID, kind: kind)
            throw kind == .rdp
                ? SelectiveRemoteAppError.savedPasswordMissing
                : SelectiveRemoteAppError.savedGatewayPasswordMissing
        }
        if required { throw SelectiveRemoteAppError.rdpPasswordRequired }
        return ""
    }

    private func requestDisconnect(
        profileID: UUID,
        interruptionReason: String?,
        interruption: RDPSessionInterruption = .userRequested,
        displayStatus: RDPDisplayStatus? = nil
    ) {
        guard let runtime = managedSessions[profileID] else { return }
        runtime.interruptionReason = interruptionReason
        runtime.displayInterruptionStatus = displayStatus
        runtime.interruption = interruption
        runtime.phase = .disconnecting
        sessions[profileID] = runtime.summary
        if let interruptionReason {
            reconnectCandidateProfileIDs.insert(profileID)
            if let displayStatus {
                setDisplayStatus(displayStatus)
            } else {
                statusMessage = interruptionReason
            }
        } else {
            statusMessage = UpdateLocalization.text(ru: "Завершаем «\(runtime.profileName)»…", en: "Ending “\(runtime.profileName)”…")
        }

        let process = runtime.connection.process
        guard process.isRunning else {
            finishSession(profileID: profileID, status: process.terminationStatus)
            return
        }
        // A click after process exit must not turn a failure into an intentional disconnect.
        runtime.disconnectRequested = true
        let reason = interruptionReason ?? UpdateLocalization.text(ru: "Отключение запрошено пользователем", en: "Disconnect requested by the user")
        if let marker = "\n[SelectiveRemote Host] SIGTERM: \(reason)\n".data(using: .utf8) {
            try? runtime.connection.logHandle.write(contentsOf: marker)
        }
        process.terminate()
        Task { @MainActor [weak self, weak process] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, let process, process.isRunning,
                  self.managedSessions[profileID]?.connection.process === process
            else { return }
            Darwin.kill(process.processIdentifier, SIGKILL)
            self.statusMessage = UpdateLocalization.text(ru: "Сессия «\(runtime.profileName)» принудительно остановлена", en: "Session “\(runtime.profileName)” was force stopped")
        }
    }

    private func startSessionMonitorIfNeeded() {
        guard sessionTimer == nil else { return }
        sessionTimer = Timer.scheduledTimer(
            timeInterval: 0.5,
            target: self,
            selector: #selector(checkSessionProcesses),
            userInfo: nil,
            repeats: true
        )
    }

    @objc private func checkSessionProcesses() {
        guard !managedSessions.isEmpty else {
            sessionTimer?.invalidate()
            sessionTimer = nil
            return
        }
        let ended = managedSessions.compactMap { profileID, runtime -> (UUID, Int32)? in
            if runtime.connection.process.isRunning {
                checkSessionStartup(runtime)
                return nil
            }
            return (profileID, runtime.connection.process.terminationStatus)
        }
        for (profileID, status) in ended {
            finishSession(profileID: profileID, status: status)
        }
    }

    private func startSSHTunnelMonitorIfNeeded() {
        guard sshTunnelTimer == nil else { return }
        sshTunnelTimer = Timer.scheduledTimer(
            timeInterval: 0.5,
            target: self,
            selector: #selector(checkSSHTunnelProcesses),
            userInfo: nil,
            repeats: true
        )
    }

    @objc private func checkSSHTunnelProcesses() {
        guard !managedSSHTunnels.isEmpty else {
            sshTunnelTimer?.invalidate()
            sshTunnelTimer = nil
            return
        }
        let ended = managedSSHTunnels.compactMap { ruleID, running -> (UUID, Int32)? in
            running.process.isRunning
                ? nil
                : (ruleID, running.process.terminationStatus)
        }
        for (ruleID, status) in ended {
            finishSSHTunnel(ruleID, status: status)
        }
    }

    private func finishSSHTunnel(_ ruleID: UUID, status: Int32) {
        guard let running = managedSSHTunnels.removeValue(forKey: ruleID) else { return }
        let settings = sshTunnelRuntimeSettings.removeValue(forKey: ruleID)
        let summary = sshTunnels.removeValue(forKey: ruleID)
        let reconnectAttempt = sshTunnelReconnectAttempts[ruleID]
        let requested = stoppingSSHTunnelIDs.remove(ruleID) != nil
        let termination = running.process.terminationReason == .exit
            ? "код \(status)"
            : "сигнал \(status)"
        let marker = "\n[SelectiveRemote SSH] Process finished: \(termination)\n"
        try? running.logHandle.write(contentsOf: Data(marker.utf8))
        try? running.logHandle.synchronize()
        try? running.logHandle.close()

        if requested {
            cancelSSHTunnelSmartReconnect(ruleID)
            statusMessage = UpdateLocalization.text(ru: "SSH-туннель «\(summary?.ruleName ?? "Без названия")» остановлен", en: "SSH tunnel “\(summary?.ruleName ?? "Untitled")” stopped")
            return
        }

        let log = (try? String(contentsOf: running.logURL, encoding: .utf8)) ?? ""
        let details = log.trimmingCharacters(in: .whitespacesAndNewlines)
        let localizedTermination = running.process.terminationReason == .exit
            ? UpdateLocalization.text(ru: "код \(status)", en: "code \(status)")
            : UpdateLocalization.text(ru: "сигнал \(status)", en: "signal \(status)")
        let message = details.isEmpty
            ? UpdateLocalization.text(ru: "процесс завершился: \(localizedTermination)", en: "process exited: \(localizedTermination)")
            : String(details.suffix(3_000))
        sshTunnelLastErrors[ruleID] = message

        if status != 0, SSHKnownHostsService.isHostKeyMismatch(log),
           let settings, let summary {
            Task { [weak self] in
                guard let self else { return }
                await self.offerKnownHostRecovery(
                    settings: settings,
                    contextValid: { [weak self] in
                        guard let self else { return false }
                        if summary.profileID == Self.globalForwardingProfileID {
                            guard let item = self.independentPortForwards.first(where: { $0.id == ruleID }),
                                  item.connection.kind == .savedProfile else { return false }
                            return self.sshConnectionSettings(
                                connection: item.connection,
                                tabID: Self.globalForwardingProfileID
                            ) == settings
                        }
                        return self.sshConnectionSettings(profileID: summary.profileID) == settings
                            && self.profiles.contains(where: {
                                $0.id == summary.profileID && $0.portForwards.contains(where: { $0.id == ruleID })
                            })
                    },
                    retry: { [weak self] in
                        guard let self else { return }
                        if summary.profileID == Self.globalForwardingProfileID {
                            self.startIndependentPortForward(ruleID)
                        } else {
                            self.startProfileSSHTunnel(ruleID: ruleID, profileID: summary.profileID)
                        }
                    }
                )
            }
        }

        if let summary,
           canAutomaticallyReconnectSSHTunnel(summary),
           SmartReconnectClassifier.shouldRetryTunnel(status: status, log: log) {
            scheduleSSHTunnelSmartReconnect(
                summary: summary,
                attempt: (reconnectAttempt ?? 0) + 1,
                reason: SmartReconnectClassifier.sshReason(output: log)
            )
            if summary.profileID == selectedProfileID
                || summary.profileID == Self.globalForwardingProfileID {
                errorMessage = nil
            }
            return
        }

        cancelSSHTunnelSmartReconnect(ruleID)
        if summary?.profileID == selectedProfileID
            || summary?.profileID == Self.globalForwardingProfileID {
            errorMessage = UpdateLocalization.text(ru: "SSH-туннель «\(summary?.ruleName ?? "Без названия")» остановлен:\n\(message)", en: "SSH tunnel “\(summary?.ruleName ?? "Untitled")” stopped:\n\(message)")
        }
        statusMessage = UpdateLocalization.text(ru: "SSH-туннель неожиданно завершён", en: "SSH tunnel ended unexpectedly")
    }

    private func canAutomaticallyReconnectSSHTunnel(_ summary: SSHTunnelSummary) -> Bool {
        if summary.authenticationMode == .touchIDKey { return false }
        if summary.profileID == Self.globalForwardingProfileID {
            guard let tunnel = independentPortForwards.first(where: { $0.id == summary.id }) else {
                return false
            }
            switch tunnel.connection.kind {
            case .savedProfile:
                guard let profileID = tunnel.connection.profileID else { return false }
                if sshProfileRequiresUserPresenceForReconnect(profileID) { return false }
                if let profile = profiles.first(where: { $0.id == profileID }),
                   let jumpHostProfileID = profile.sshJumpHostProfileID,
                   sshProfileRequiresUserPresenceForReconnect(jumpHostProfileID) {
                    return false
                }
            case .custom:
                if forwardingPasswordUserPresenceIDs.contains(summary.id.uuidString) { return false }
            case .telnet, .serial, .local:
                return false
            }
            return true
        }
        if sshProfileRequiresUserPresenceForReconnect(summary.profileID) { return false }
        if let profile = profiles.first(where: { $0.id == summary.profileID }),
           let jumpHostProfileID = profile.sshJumpHostProfileID,
           sshProfileRequiresUserPresenceForReconnect(jumpHostProfileID) {
            return false
        }
        return true
    }

    private func scheduleSSHTunnelSmartReconnect(
        summary: SSHTunnelSummary,
        attempt: Int,
        reason: String
    ) {
        let ruleID = summary.id
        guard attempt <= SmartReconnectPolicy.maximumAttempts else {
            cancelSSHTunnelSmartReconnect(ruleID)
            statusMessage = UpdateLocalization.text(ru: "SSH-туннель «\(summary.ruleName)» не восстановлен", en: "SSH tunnel “\(summary.ruleName)” did not reconnect")
            errorMessage = UpdateLocalization.text(ru: "\(reason). Исчерпаны \(SmartReconnectPolicy.maximumAttempts) попытки переподключения.", en: "\(reason). All \(SmartReconnectPolicy.maximumAttempts) reconnect attempts were exhausted.")
            return
        }

        sshTunnelReconnectTasks[ruleID]?.cancel()
        sshTunnelReconnectAttempts[ruleID] = attempt
        sshTunnelReconnectSummaries[ruleID] = summary
        sshTunnelReconnectProgress[ruleID] = SmartReconnectProgress(
            attempt: attempt,
            maximumAttempts: SmartReconnectPolicy.maximumAttempts,
            nextAttemptAt: SmartReconnectPolicy.nextAttemptDate(for: attempt),
            reason: reason
        )
        statusMessage = UpdateLocalization.text(ru: "SSH-туннель «\(summary.ruleName)»: переподключение \(attempt)/\(SmartReconnectPolicy.maximumAttempts)", en: "SSH tunnel “\(summary.ruleName)”: reconnecting \(attempt)/\(SmartReconnectPolicy.maximumAttempts)")

        sshTunnelReconnectTasks[ruleID] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: SmartReconnectPolicy.delay(for: attempt))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.sshTunnelReconnectProgress[ruleID]?.attempt == attempt,
                  self.managedSSHTunnels[ruleID] == nil
            else { return }

            self.sshTunnelReconnectProgress[ruleID] = SmartReconnectProgress(
                attempt: attempt,
                maximumAttempts: SmartReconnectPolicy.maximumAttempts,
                nextAttemptAt: nil,
                reason: reason
            )
            if summary.profileID == Self.globalForwardingProfileID {
                self.launchIndependentPortForward(
                    ruleID,
                    smartReconnectAttempt: attempt
                )
            } else {
                self.launchProfileSSHTunnel(
                    ruleID: ruleID,
                    profileID: summary.profileID,
                    smartReconnectAttempt: attempt
                )
            }
        }
    }

    private func markSSHTunnelReconnectEstablishedAfterGrace(
        _ ruleID: UUID,
        process: Process,
        attempt: Int
    ) {
        sshTunnelReconnectTasks[ruleID]?.cancel()
        sshTunnelReconnectTasks[ruleID] = Task { @MainActor [weak self, weak process] in
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  let process,
                  process.isRunning,
                  self.managedSSHTunnels[ruleID]?.process === process,
                  self.sshTunnelReconnectProgress[ruleID]?.attempt == attempt
            else { return }
            self.sshTunnelReconnectProgress.removeValue(forKey: ruleID)
            self.sshTunnelReconnectAttempts.removeValue(forKey: ruleID)
            self.sshTunnelReconnectSummaries.removeValue(forKey: ruleID)
            self.sshTunnelReconnectTasks[ruleID] = nil
            self.sshTunnelLastErrors.removeValue(forKey: ruleID)
            self.statusMessage = UpdateLocalization.text(ru: "SSH-туннель восстановлен", en: "SSH tunnel reconnected")
        }
    }

    private func cancelSSHTunnelSmartReconnect(_ ruleID: UUID) {
        sshTunnelReconnectTasks.removeValue(forKey: ruleID)?.cancel()
        sshTunnelReconnectProgress.removeValue(forKey: ruleID)
        sshTunnelReconnectAttempts.removeValue(forKey: ruleID)
        sshTunnelReconnectSummaries.removeValue(forKey: ruleID)
    }

    private func checkSessionStartup(_ runtime: ManagedRDPSession) {
        guard runtime.phase == .starting else { return }
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: runtime.connection.logURL.path
        )
        let byteCount = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let log = byteCount > 0
            ? try? String(contentsOf: runtime.connection.logURL, encoding: .utf8)
            : nil
        if let log {
            if SessionLogClassifier.hasEstablishedDesktop(log) {
                markSessionReady(runtime, detectedFromWindow: false)
                return
            }

            if let permission = SessionLogClassifier.pendingCapturePermission(log) {
                runtime.startupWarningShown = false
                if selectedProfileID == runtime.profileID {
                    let name = permission == .microphone
                        ? UpdateLocalization.text(ru: "микрофону", en: "microphone")
                        : UpdateLocalization.text(ru: "камере", en: "camera")
                    statusMessage = UpdateLocalization.text(ru: "Ожидаем разрешение macOS на доступ к \(name)…", en: "Waiting for macOS permission to access the \(name)…")
                    errorMessage = nil
                }
                return
            }

            if runtime.privacyReadyAt == nil,
               SessionLogClassifier.hasCompletedCapturePermissionPreflight(log) {
                runtime.privacyReadyAt = Date()
                if selectedProfileID == runtime.profileID {
                    statusMessage = UpdateLocalization.text(ru: "Проверка разрешений завершена, запускаем FreeRDP…", en: "Permissions checked; starting FreeRDP…")
                }
            }
        }

        if SessionWindowDetector.hasSessionWindow(
            processIdentifier: runtime.connection.process.processIdentifier
        ) {
            markSessionReady(runtime, detectedFromWindow: true)
            return
        }

        guard !runtime.startupWarningShown,
              Date().timeIntervalSince(runtime.privacyReadyAt ?? runtime.startedAt) >= 8
        else { return }
        runtime.startupWarningShown = true
        if selectedProfileID == runtime.profileID {
            statusMessage = UpdateLocalization.text(ru: "FreeRDP запускается дольше обычного — процесс остаётся активным", en: "FreeRDP is taking longer than usual to start; the process is still active")
        }
    }

    private func markSessionReady(
        _ runtime: ManagedRDPSession,
        detectedFromWindow: Bool
    ) {
        runtime.phase = .connected
        if runtime.smartReconnectAttempt != nil {
            cancelRDPSmartReconnect(runtime.profileID)
            runtime.smartReconnectAttempt = nil
        }
        let summary = runtime.summary
        sessions[runtime.profileID] = summary
        if let index = summary.connectedProfileIndex(
            in: profiles,
            persistsProfileState: runtime.persistsProfileState,
            gatewayUsername: runtime.gatewayUsername
        ) {
            profiles[index].lastConnectedAt = Date()
        }

        if detectedFromWindow,
           let marker = (
               SessionLogClassifier.windowReadyMarker + "; "
                   + "buffered FreeRDP INFO output is not required for readiness\n"
           ).data(using: .utf8) {
            try? runtime.connection.logHandle.write(contentsOf: marker)
        }

        if selectedProfileID == runtime.profileID {
            let log = (try? String(
                contentsOf: runtime.connection.logURL,
                encoding: .utf8
            )) ?? ""
            let disabled = SessionLogClassifier.disabledCapturePermissions(log)
            if disabled.isEmpty {
                statusMessage = UpdateLocalization.text(ru: "RDP подключён — верхний край или правый ⇧ + D завершают сессию", en: "RDP connected — use the top edge or Right ⇧ + D to end the session")
            } else {
                let names = disabled.map {
                    $0 == .microphone
                        ? UpdateLocalization.text(ru: "микрофон", en: "microphone")
                        : UpdateLocalization.text(ru: "камера", en: "camera")
                }.joined(separator: UpdateLocalization.text(ru: " и ", en: " and "))
                statusMessage = UpdateLocalization.text(ru: "RDP подключён; \(names) не передаются из-за разрешений macOS", en: "RDP connected; \(names) unavailable because of macOS permissions")
            }
            if runtime.startupWarningShown {
                errorMessage = nil
            }
        }
    }

    private func finishSession(profileID: UUID, status: Int32) {
        guard let runtime = managedSessions[profileID] else { return }
        try? runtime.connection.logHandle.close()
        try? FileManager.default.removeItem(at: runtime.connection.commandPipeURL)
        let log = (try? String(contentsOf: runtime.connection.logURL, encoding: .utf8)) ?? ""
        let endedNormally = SessionTerminationClassifier.isExpected(
            status: status,
            terminationReason: runtime.connection.process.terminationReason,
            log: log,
            disconnectRequested: runtime.disconnectRequested
        )
        // Activity, Smart Reconnect and the alert refer to the same final log.
        // Keep the result only for this termination and skip parsing on normal exit.
        lazy var failure = RDPFailureClassifier.presentation(status: status, log: log)
        lazy var alert = AppErrorPresentation.session(log: log, status: status, failure: failure)
        let previousReconnectAttempt = runtime.smartReconnectAttempt
        let interruption = runtime.interruption
        if let activityID = rdpActivityIDs.removeValue(forKey: profileID) {
            let activityOutcome: ConnectionActivityOutcome
            switch interruption {
            case .monitorTopologyChanged, .sleep:
                activityOutcome = .interrupted
            case .userRequested:
                activityOutcome = endedNormally ? .completed : .failed
            }
            connectionActivity.finish(
                activityID,
                outcome: activityOutcome,
                errorMessage: activityOutcome == .failed
                    ? alert.message
                    : runtime.interruptionReason
            )
        }
        lastSessionLogURLs[profileID] = runtime.connection.logURL
        managedSessions.removeValue(forKey: profileID)
        sessions.removeValue(forKey: profileID)
        if !profiles.contains(where: { $0.id == profileID }) {
            reconnectCandidateProfileIDs.remove(profileID)
            rdpStableAutomaticTopologyOrigins.removeValue(forKey: profileID)
        }
        if managedSessions.isEmpty {
            sessionTimer?.invalidate()
            sessionTimer = nil
        }

        if interruption.shouldAttemptSmartReconnect {
            guard profiles.contains(where: { $0.id == profileID }) else {
                cancelRDPSmartReconnect(profileID)
                setDisplayStatus(.teamHostDisconnected)
                errorMessage = nil
                return
            }
            reconnectCandidateProfileIDs.insert(profileID)
            if let target = runtime.reconnectTarget,
               target.eligibleProfile(in: profiles, passwordStoredProfileIDs: passwordStoredProfileIDs) != nil {
                scheduleRDPSmartReconnect(
                    target: target,
                    attempt: (previousReconnectAttempt ?? 0) + 1,
                    reason: RDPDisplayStatus.topologyChangedShort.text,
                    fastTopologyRecovery: true,
                    displayReason: .topologyChangedShort
                )
                if selectedProfileID == profileID {
                    errorMessage = nil
                }
                return
            }
            cancelRDPSmartReconnect(profileID)
            if selectedProfileID == profileID {
                setDisplayStatus(.monitorDisconnected)
                errorMessage = nil
            }
            return
        }

        if !endedNormally,
           runtime.phase != .disconnecting,
           let target = runtime.reconnectTarget,
           target.eligibleProfile(in: profiles, passwordStoredProfileIDs: passwordStoredProfileIDs) != nil,
           SmartReconnectClassifier.shouldRetryRDP(status: status, failure: failure) {
            reconnectCandidateProfileIDs.insert(profileID)
            scheduleRDPSmartReconnect(
                target: target,
                attempt: (previousReconnectAttempt ?? 0) + 1,
                reason: failure.reconnectReason
            )
            if selectedProfileID == profileID {
                errorMessage = nil
            }
            return
        }

        cancelRDPSmartReconnect(profileID)
        if selectedProfileID == profileID {
            if endedNormally {
                if let displayStatus = runtime.displayInterruptionStatus {
                    setDisplayStatus(displayStatus)
                } else {
                    statusMessage = runtime.interruptionReason ?? UpdateLocalization.text(ru: "RDP-сессия завершена", en: "RDP session ended")
                }
                errorMessage = nil
            } else {
                statusMessage = UpdateLocalization.text(ru: "FreeRDP завершился с кодом \(status)", en: "FreeRDP exited with code \(status)")
                presentedError = alert
            }
        }
    }

    private func scheduleRDPSmartReconnect(
        target: RDPReconnectTarget,
        attempt: Int,
        reason: String,
        fastTopologyRecovery: Bool = false,
        displayReason: RDPDisplayStatus? = nil
    ) {
        let profileID = target.profileID
        guard attempt <= SmartReconnectPolicy.maximumAttempts else {
            cancelRDPSmartReconnect(profileID)
            reconnectCandidateProfileIDs.insert(profileID)
            setDisplayStatus(.reconnectExhausted(SmartReconnectPolicy.maximumAttempts))
            if selectedProfileID == profileID {
                if let displayReason {
                    setDisplayErrorStatus(displayReason)
                } else {
                    errorMessage = reason
                }
            }
            return
        }
        let reconnectDelay: Duration = fastTopologyRecovery
            ? .milliseconds(500)
            : SmartReconnectPolicy.delay(for: attempt)
        let reconnectDate = fastTopologyRecovery
            ? Date().addingTimeInterval(0.5)
            : SmartReconnectPolicy.nextAttemptDate(for: attempt)

        rdpReconnectTasks[profileID]?.task.cancel()
        rdpReconnectProgress[profileID] = SmartReconnectProgress(
            attempt: attempt,
            maximumAttempts: SmartReconnectPolicy.maximumAttempts,
            nextAttemptAt: reconnectDate,
            reason: reason,
            displayReason: displayReason
        )
        setDisplayStatus(.reconnecting(attempt, SmartReconnectPolicy.maximumAttempts))

        let task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: reconnectDelay)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.rdpReconnectProgress[profileID]?.attempt == attempt,
                  self.managedSessions[profileID] == nil
            else { return }
            self.rdpReconnectProgress[profileID] = SmartReconnectProgress(
                attempt: attempt,
                maximumAttempts: SmartReconnectPolicy.maximumAttempts,
                nextAttemptAt: nil,
                reason: reason,
                displayReason: displayReason
            )
            self.retryRDP(target, attempt: attempt)
        }
        rdpReconnectTasks[profileID] = (target, task)
    }

    private func retryRDP(_ target: RDPReconnectTarget, attempt: Int? = nil) {
        // Re-read eligibility after the delay, before any credential lookup.
        guard let profile = target.eligibleProfile(
            in: profiles, passwordStoredProfileIDs: passwordStoredProfileIDs, afterWake: attempt == nil
        ) else {
            if attempt != nil {
                cancelRDPSmartReconnect(target.profileID)
                if selectedProfileID == target.profileID {
                    statusMessage = staleRDPReconnectMessage
                }
            }
            return
        }
        connectRDPProfile(
            profile,
            typedPassword: "",
            typedGatewayPassword: "",
            automatic: true,
            smartReconnectAttempt: attempt,
            allowsStoredCredentials: true,
            persistsProfileState: true
        )
    }

    private func cancelRDPSmartReconnect(_ profileID: UUID) {
        rdpReconnectTasks.removeValue(forKey: profileID)?.task.cancel()
        rdpReconnectProgress.removeValue(forKey: profileID)
    }

    private func saveCredential(
        _ value: String,
        kind: KeychainCredentialKind,
        requiresUserPresence: Bool = false
    ) {
        guard let selectedProfile = selectedProfileOrNil else { return }
        guard !value.isEmpty else {
            switch kind {
            case .rdp: statusMessage = UpdateLocalization.text(ru: "Введите новый RDP-пароль перед сохранением", en: "Enter a new RDP password before saving")
            case .gateway: statusMessage = UpdateLocalization.text(ru: "Введите новый пароль RD Gateway перед сохранением", en: "Enter a new RD Gateway password before saving")
            case .ssh: statusMessage = UpdateLocalization.text(ru: "Введите SSH-пароль перед сохранением", en: "Enter an SSH password before saving")
            case .forwarding, .sshKeyAuthorization, .proxy: return
            }
            return
        }
        do {
            try KeychainService.savePassword(
                value,
                profileID: selectedProfile.id,
                kind: kind,
                requiresUserPresence: requiresUserPresence
            )
            setPasswordStored(true, profileID: selectedProfile.id, kind: kind)
            switch kind {
            case .rdp:
                password = ""
                statusMessage = UpdateLocalization.text(ru: "RDP-пароль сохранён в Keychain", en: "RDP password saved in Keychain")
            case .gateway:
                gatewayPassword = ""
                statusMessage = UpdateLocalization.text(ru: "Пароль RD Gateway сохранён в Keychain", en: "RD Gateway password saved in Keychain")
            case .ssh:
                sshPassword = ""
                statusMessage = UpdateLocalization.text(ru: "SSH-пароль сохранён в Keychain", en: "SSH password saved in Keychain")
            case .forwarding, .sshKeyAuthorization, .proxy:
                break
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteCredential(kind: KeychainCredentialKind) {
        guard let selectedProfile = selectedProfileOrNil else { return }
        do {
            try KeychainService.deletePassword(profileID: selectedProfile.id, kind: kind)
            setPasswordStored(false, profileID: selectedProfile.id, kind: kind)
            switch kind {
            case .rdp:
                password = ""
                statusMessage = UpdateLocalization.text(ru: "Сохранённый RDP-пароль удалён", en: "Saved RDP password removed")
            case .gateway:
                gatewayPassword = ""
                statusMessage = UpdateLocalization.text(ru: "Сохранённый пароль RD Gateway удалён", en: "Saved RD Gateway password removed")
            case .ssh:
                sshPassword = ""
                sshPasswordUserPresenceProfileIDs.remove(selectedProfile.id.uuidString)
                workspaceDefaults.set(
                    sshPasswordUserPresenceProfileIDs.sorted(),
                    forKey: sshPasswordUserPresenceProfilesKey
                )
                statusMessage = UpdateLocalization.text(ru: "Сохранённый SSH-пароль удалён", en: "Saved SSH password removed")
            case .forwarding, .sshKeyAuthorization, .proxy:
                break
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setPasswordStored(
        _ stored: Bool,
        profileID: UUID,
        kind: KeychainCredentialKind
    ) {
        let key = profileID.uuidString
        switch kind {
        case .rdp:
            if stored { passwordStoredProfileIDs.insert(key) }
            else { passwordStoredProfileIDs.remove(key) }
            workspaceDefaults.set(
                passwordStoredProfileIDs.sorted(),
                forKey: storedPasswordProfilesKey
            )
        case .gateway:
            if stored { gatewayPasswordStoredProfileIDs.insert(key) }
            else { gatewayPasswordStoredProfileIDs.remove(key) }
            workspaceDefaults.set(
                gatewayPasswordStoredProfileIDs.sorted(),
                forKey: storedGatewayPasswordProfilesKey
            )
        case .ssh:
            if stored { sshPasswordStoredProfileIDs.insert(key) }
            else { sshPasswordStoredProfileIDs.remove(key) }
            workspaceDefaults.set(
                sshPasswordStoredProfileIDs.sorted(),
                forKey: storedSSHPasswordProfilesKey
            )
        case .forwarding, .sshKeyAuthorization, .proxy:
            break
        }
    }

    private func setSSHPasswordUserPresence(_ enabled: Bool, profileID: UUID) {
        if enabled && !KeychainService.touchIDAvailable {
            errorMessage = UpdateLocalization.text(ru: "Touch ID недоступен на этом Mac или для текущего пользователя.", en: "Touch ID is unavailable on this Mac or for the current user.")
            return
        }
        let key = profileID.uuidString
        if selectedProfileHasSavedSSHPassword {
            do {
                let existing = try KeychainService.readPassword(
                    profileID: profileID,
                    kind: .ssh,
                    authenticationPrompt: UpdateLocalization.text(ru: "Подтвердите изменение защиты SSH-пароля", en: "Confirm the SSH password protection change")
                )
                if let existing {
                    try KeychainService.savePassword(
                        existing,
                        profileID: profileID,
                        kind: .ssh,
                        requiresUserPresence: enabled
                    )
                }
            } catch let error as KeychainError where error.needsCredentialRepair {
                errorMessage = error.localizedDescription
                return
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        if enabled { sshPasswordUserPresenceProfileIDs.insert(key) }
        else { sshPasswordUserPresenceProfileIDs.remove(key) }
        workspaceDefaults.set(
            sshPasswordUserPresenceProfileIDs.sorted(),
            forKey: sshPasswordUserPresenceProfilesKey
        )
        statusMessage = enabled
            ? UpdateLocalization.text(ru: "SSH-пароль будет выдаваться только после Touch ID", en: "The SSH password will be released only after Touch ID")
            : UpdateLocalization.text(ru: "Touch ID-защита SSH-пароля отключена", en: "Touch ID protection for the SSH password disabled")
        errorMessage = nil
    }

    private func setForwardingPasswordUserPresencePreference(_ enabled: Bool, tunnelID: UUID) {
        if enabled && !KeychainService.touchIDAvailable {
            errorMessage = UpdateLocalization.text(ru: "Touch ID недоступен на этом Mac или для текущего пользователя.", en: "Touch ID is unavailable on this Mac or for the current user.")
            return
        }
        let key = tunnelID.uuidString
        if hasSavedForwardingPassword(tunnelID) {
            do {
                let existing = try KeychainService.readPassword(
                    profileID: tunnelID,
                    kind: .forwarding,
                    authenticationPrompt: UpdateLocalization.text(ru: "Подтвердите изменение защиты пароля туннеля", en: "Confirm the tunnel password protection change")
                )
                if let existing {
                    try KeychainService.savePassword(
                        existing,
                        profileID: tunnelID,
                        kind: .forwarding,
                        requiresUserPresence: enabled
                    )
                }
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        if enabled { forwardingPasswordUserPresenceIDs.insert(key) }
        else { forwardingPasswordUserPresenceIDs.remove(key) }
        workspaceDefaults.set(
            forwardingPasswordUserPresenceIDs.sorted(),
            forKey: forwardingPasswordUserPresenceIDsKey
        )
        statusMessage = enabled
            ? UpdateLocalization.text(ru: "Пароль туннеля будет выдаваться только после Touch ID", en: "The tunnel password will be released only after Touch ID")
            : UpdateLocalization.text(ru: "Touch ID-защита пароля туннеля отключена", en: "Touch ID protection for the tunnel password disabled")
        errorMessage = nil
    }

    private func setForwardingPasswordStored(_ stored: Bool, tunnelID: UUID) {
        let key = tunnelID.uuidString
        if stored { forwardingPasswordStoredIDs.insert(key) }
        else { forwardingPasswordStoredIDs.remove(key) }
        workspaceDefaults.set(
            forwardingPasswordStoredIDs.sorted(),
            forKey: storedForwardingPasswordIDsKey
        )
    }

    private func configureDefaultDisplays(for profile: inout ConnectionProfile) {
        let external = displays.filter { !$0.isBuiltIn }
        let initial = external.isEmpty ? displays : external
        profile.selectedDisplayIDs = Set(initial.map(\.id))
        profile.primaryDisplayID = initial.first?.id
        profile.displayLayoutMode = .automatic
        profile.virtualDisplayOrigins = [:]
    }

    private func normalizeCustomOrigins(profile: inout ConnectionProfile) {
        guard profile.displayLayoutMode == .custom,
              let primaryID = profile.primaryDisplayID,
              let primary = profile.virtualDisplayOrigins[primaryID]
        else { return }
        profile.virtualDisplayOrigins = profile.virtualDisplayOrigins.mapValues {
            VirtualDisplayPosition(x: $0.x - primary.x, y: $0.y - primary.y)
        }
    }

    private func refreshDisplays(configureEmptyProfile: Bool) {
        freeRDP.invalidateMonitorCache()
        displays = displayManager.currentDisplays()
        if configureEmptyProfile,
           selectedProfile.connectionType == .rdp,
           selectedProfile.selectedDisplayIDs.isEmpty {
            mutateSelectedProfile { profile in configureDefaultDisplays(for: &profile) }
        }
        setDisplayStatus(.discovered(displays.count))
    }

    private func refreshCameras(announce: Bool) {
        cameras = CameraDiscovery.currentDevices()
        if announce {
            statusMessage = cameras.isEmpty
                ? UpdateLocalization.text(ru: "Камеры не обнаружены", en: "No cameras found")
                : UpdateLocalization.text(ru: "Обнаружено камер: \(cameras.count)", en: "Cameras found: \(cameras.count)")
        }
    }

    func handleConfirmedDisplayChange(
        previousIDs: Set<String>,
        firstSnapshot: [DisplayDescriptor],
        secondSnapshot: [DisplayDescriptor]
    ) {
        freeRDP.invalidateMonitorCache()
        let firstIDs = Set(firstSnapshot.map(\.id))
        let currentIDs = Set(secondSnapshot.map(\.id))
        displays = secondSnapshot

        // Fullscreen transitions can generate transient AppKit screen changes.
        // Do nothing until two separated snapshots agree on the same non-empty
        // physical topology.
        guard !currentIDs.isEmpty, firstIDs == currentIDs else {
            setDisplayStatus(.changing)
            return
        }

        let removed = DisplaySnapshotStability.confirmedRemoved(
            previous: previousIDs,
            first: firstIDs,
            second: currentIDs
        )
        let added = currentIDs.subtracting(previousIDs)
        guard !removed.isEmpty || !added.isEmpty else {
            setDisplayStatus(.updated(displays.count))
            return
        }

        var restarting: Set<UUID> = []

        // Removing a display that belongs to a running RDP session is always
        // handled by the app-level controlled reconnect. This covers cable
        // unplug and MacBook clamshell mode without letting SDL keep stale
        // display/window IDs alive.
        for (profileID, runtime) in managedSessions
        where !runtime.disconnectRequested
            && !runtime.selectedDisplayIDs.isDisjoint(with: removed) {
            restarting.insert(profileID)
            requestDisconnect(
                profileID: profileID,
                interruptionReason: RDPDisplayStatus.topologyChanged.text,
                interruption: .monitorTopologyChanged,
                displayStatus: .topologyChanged
            )
        }

        // A returned monitor may have been filtered from the runtime profile
        // while it was physically absent. Consult the saved profile so opening
        // the MacBook lid or reconnecting a selected monitor restores it and its
        // primary/virtual-layout settings.
        if !added.isEmpty {
            for (profileID, runtime) in managedSessions
            where runtime.phase == .connected
                && !runtime.disconnectRequested
                && !restarting.contains(profileID) {
                guard let savedProfile = profiles.first(where: { $0.id == profileID }),
                      !savedProfile.selectedDisplayIDs.isDisjoint(with: added)
                else { continue }

                restarting.insert(profileID)
                requestDisconnect(
                    profileID: profileID,
                    interruptionReason: RDPDisplayStatus.selectedMonitorReturned.text,
                    interruption: .monitorTopologyChanged,
                    displayStatus: .selectedMonitorReturned
                )
            }
        }

        if restarting.isEmpty {
            setDisplayStatus(.updated(displays.count))
        }
    }

    private func installNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(captureDevicesChanged(_:)),
            name: AVCaptureDevice.wasConnectedNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(captureDevicesChanged(_:)),
            name: AVCaptureDevice.wasDisconnectedNotification,
            object: nil
        )
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self,
            selector: #selector(workspaceWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(workspaceDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func captureDevicesChanged(_ notification: Notification) {
        _ = notification
        refreshCameras(announce: false)
        statusMessage = UpdateLocalization.text(ru: "Список камер обновлён: \(cameras.count)", en: "Camera list updated: \(cameras.count)")
    }

    @objc private func screenParametersChanged() {
        let previousDisplays = displays
        let previousIDs = Set(previousDisplays.map(\.id))

        let immediateSnapshot = displayManager.currentDisplays()
        let immediateRemoved = DisplaySnapshotStability.immediateBuiltInRemoval(
            previous: previousDisplays,
            current: immediateSnapshot
        )
        if !immediateRemoved.isEmpty {
            freeRDP.invalidateMonitorCache()
            displays = immediateSnapshot

            for (profileID, runtime) in managedSessions
            where !runtime.disconnectRequested
                && !runtime.selectedDisplayIDs.isDisjoint(with: immediateRemoved) {
                requestDisconnect(
                    profileID: profileID,
                    interruptionReason: RDPDisplayStatus.macBookClosed.text,
                    interruption: .monitorTopologyChanged,
                    displayStatus: .macBookClosed
                )
            }

            setDisplayStatus(.macBookClosed)
            errorMessage = nil
            displayRefreshTask?.cancel()
            return
        }

        displayRefreshTask?.cancel()
        displayRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // A real cable unplug leaves the same smaller display-ID set for
            // consecutive samples. Confirm that quickly only when a connected
            // RDP session actually uses the missing monitor.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let quickFirst = displayManager.currentDisplays()
            let quickFirstIDs = Set(quickFirst.map(\.id))
            let activeSelectedIDs = managedSessions.values.reduce(into: Set<String>()) {
                result, runtime in
                guard runtime.phase == .connected, !runtime.disconnectRequested else {
                    return
                }
                result.formUnion(runtime.selectedDisplayIDs)
            }
            if DisplaySnapshotStability.shouldFastTrackRemovalCandidate(
                previous: previousIDs,
                first: quickFirstIDs,
                activeSelectedIDs: activeSelectedIDs
            ) {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                let quickSecond = displayManager.currentDisplays()
                if Set(quickSecond.map(\.id)) == quickFirstIDs {
                    handleConfirmedDisplayChange(
                        previousIDs: previousIDs,
                        firstSnapshot: quickFirst,
                        secondSnapshot: quickSecond
                    )
                    return
                }
            }

            // Additions/rearrangements and unstable transitions keep a slower
            // fallback so fullscreen Space changes cannot trigger a false RDP
            // restart.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let first = displayManager.currentDisplays()
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            let second = displayManager.currentDisplays()
            handleConfirmedDisplayChange(
                previousIDs: previousIDs,
                firstSnapshot: first,
                secondSnapshot: second
            )
        }
    }

    @objc private func workspaceWillSleep() {
        sleepInterruptedRDP = managedSessions.compactMapValues { $0.reconnectTarget }
            .merging(rdpReconnectTasks.mapValues { $0.target }) { active, _ in active }
        sleepInterruptedTerminalTabIDs = Set(
            terminalWorkspaces
                .filter { $0.key != Self.localTerminalWorkspaceID }
                .values
                .flatMap { workspace in
                workspace.tabs.compactMap { tab in
                    (tab.session.isRunning || tab.session.reconnectProgress != nil) ? tab.id : nil
                }
            }
        )
        sleepInterruptedTunnelIDs = Set(managedSSHTunnels.keys).union(sshTunnelReconnectProgress.keys)

        rdpReconnectTasks.values.forEach { $0.task.cancel() }
        rdpReconnectTasks.removeAll()
        rdpReconnectProgress.removeAll()
        terminalReconnectTasks.values.forEach { $0.cancel() }
        terminalReconnectTasks.removeAll()
        sshTunnelReconnectTasks.values.forEach { $0.cancel() }
        sshTunnelReconnectTasks.removeAll()
        sshTunnelReconnectProgress.removeAll()
        sshTunnelReconnectAttempts.removeAll()
        sshTunnelReconnectSummaries.removeAll()

        for (workspaceID, workspace) in terminalWorkspaces
        where workspaceID != Self.localTerminalWorkspaceID {
            for tab in workspace.tabs
            where tab.session.isRunning || tab.session.reconnectProgress != nil {
                tab.session.stop()
            }
        }
        for ruleID in Array(managedSSHTunnels.keys) {
            stopSSHTunnel(ruleID)
        }
        for profileID in Array(managedSessions.keys) {
            guard let runtime = managedSessions[profileID] else { continue }
            requestDisconnect(
                profileID: profileID,
                interruptionReason: UpdateLocalization.text(ru: "Mac переходит в сон — сессия «\(runtime.profileName)» приостановлена", en: "Mac is going to sleep — session “\(runtime.profileName)” paused"),
                interruption: .sleep
            )
        }
    }

    @objc private func workspaceDidWake() {
        let interruptedRDP = sleepInterruptedRDP
        let interruptedTerminals = sleepInterruptedTerminalTabIDs
        let interruptedTunnels = sleepInterruptedTunnelIDs
        sleepInterruptedRDP = [:]
        sleepInterruptedTerminalTabIDs = []
        sleepInterruptedTunnelIDs = []

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            refreshDisplays(configureEmptyProfile: false)

            for target in interruptedRDP.values {
                reconnectCandidateProfileIDs.insert(target.profileID)
                retryRDP(target)
            }

            for tabID in interruptedTerminals {
                guard let tab = terminalWorkspaces.values
                    .lazy
                    .compactMap({ workspace in workspace.tabs.first(where: { $0.id == tabID }) })
                    .first,
                    !tab.session.isRunning,
                    let settings = sshConnectionSettings(
                        connection: tab.connection,
                        tabID: tab.id
                    ),
                    canAutomaticallyReconnectSSH(
                        settings: settings,
                        connection: tab.connection,
                        temporaryPassword: nil
                    )
                else { continue }
                scheduleTerminalSmartReconnect(
                    connection: tab.connection,
                    tabID: tab.id,
                    session: tab.session,
                    attempt: 1,
                    reason: UpdateLocalization.text(ru: "Mac вышел из сна", en: "Mac woke from sleep")
                )
            }

            for ruleID in interruptedTunnels {
                if independentPortForwards.contains(where: { $0.id == ruleID }) {
                    startIndependentPortForward(ruleID)
                    continue
                }
                guard let profile = profiles.first(where: { profile in
                    profile.connectionType == .ssh
                        && profile.portForwards.contains(where: { $0.id == ruleID })
                }) else { continue }
                startProfileSSHTunnel(ruleID: ruleID, profileID: profile.id)
            }

            if !reconnectCandidateProfileIDs.isEmpty
                || !interruptedTerminals.isEmpty
                || !interruptedTunnels.isEmpty {
                statusMessage = UpdateLocalization.text(ru: "Mac вышел из сна — восстанавливаем прерванные подключения", en: "Mac woke from sleep — reconnecting interrupted sessions")
            }
        }
    }

    @objc private func applicationWillTerminate() {
        sftpWorkspace.cancelAllTransfers()
        if !SFTPService.shutdown() {
            NSLog("SFTP shutdown timed out while waiting for staged uploads or owned processes")
        }
        updateChannelGeneration = UUID()
        updateCheckTask?.cancel()
        updateCheckTask = nil
        updateRequestTask?.cancel()
        updateRequestTask = nil
        updateDownloadTask?.cancel()
        updateDownloadTask = nil
        updateInstallRetryTask?.cancel()
        updateInstallRetryTask = nil
        profileSaveTask?.cancel()
        profileSaveTask = nil
        saveProfiles()
        displayRefreshTask?.cancel()
        terminalReconnectTasks.values.forEach { $0.cancel() }
        terminalReconnectTasks.removeAll()
        sshTunnelReconnectTasks.values.forEach { $0.cancel() }
        sshTunnelReconnectTasks.removeAll()
        rdpReconnectTasks.values.forEach { $0.task.cancel() }
        rdpReconnectTasks.removeAll()
        sessionTimer?.invalidate()
        sshTunnelTimer?.invalidate()
        for runtime in managedSessions.values where runtime.connection.process.isRunning {
            Darwin.kill(runtime.connection.process.processIdentifier, SIGKILL)
        }
        for running in managedSSHTunnels.values where running.process.isRunning {
            Darwin.kill(running.process.processIdentifier, SIGKILL)
            try? running.logHandle.close()
        }
        for terminal in sshTerminalSessions.values where terminal.isRunning {
            terminal.stop()
        }
    }

    private func sortProfiles(_ values: [ConnectionProfile]) -> [ConnectionProfile] {
        values.sorted { lhs, rhs in
            switch profileSortMode {
            case .manual:
                if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
                return lhs.friendlyName.localizedCaseInsensitiveCompare(rhs.friendlyName)
                    == .orderedAscending
            case .favoritesAndName:
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
                return lhs.friendlyName.localizedCaseInsensitiveCompare(rhs.friendlyName)
                    == .orderedAscending
            case .name:
                return lhs.friendlyName.localizedCaseInsensitiveCompare(rhs.friendlyName)
                    == .orderedAscending
            case .host:
                return lhs.host.localizedCaseInsensitiveCompare(rhs.host) == .orderedAscending
            case .recent:
                return (lhs.lastConnectedAt ?? .distantPast) > (rhs.lastConnectedAt ?? .distantPast)
            }
        }
    }

    private func scheduleProfileSave() {
        profileSaveTask?.cancel()
        profileSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            profileSaveTask = nil
            saveProfiles()
        }
    }

    private func saveProfiles() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        workspaceDefaults.set(data, forKey: profilesKey)
    }

    private func saveIndependentPortForwards() {
        guard let data = try? JSONEncoder().encode(independentPortForwards) else {
            return
        }
        workspaceDefaults.set(data, forKey: independentPortForwardsKey)
    }

    private func saveSSHKeys() {
        guard let data = try? JSONEncoder().encode(sshKeys) else { return }
        workspaceDefaults.set(data, forKey: sshKeysKey)
    }

    private func setSSHKeyPassphraseStored(_ stored: Bool, keyID: UUID) {
        guard NativeCloudWorkspace.current.isLegacy else { return }
        let key = keyID.uuidString
        if stored {
            sshKeyPassphraseStoredIDs.insert(key)
        } else {
            sshKeyPassphraseStoredIDs.remove(key)
        }
        workspaceDefaults.set(
            sshKeyPassphraseStoredIDs.sorted(),
            forKey: storedSSHKeyPassphrasesKey
        )
    }

    private func saveSelectedProfileID() {
        workspaceDefaults.set(selectedProfileID?.uuidString, forKey: selectedProfileKey)
    }

    private func safeFilename(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let result = value.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "-" }
        let name = String(result).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? AppBrand.name : name
    }
}
