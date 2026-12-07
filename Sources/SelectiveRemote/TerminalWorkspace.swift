import Combine
import Foundation

enum SerialParity: String, Codable, CaseIterable, Identifiable {
    case none
    case even
    case odd

    var id: String { rawValue }
    func localizedTitle(english: Bool = UpdateLocalization.usesEnglish) -> String {
        UpdateLocalization.key("terminal.serial.parity.\(rawValue)", english: english)
    }
    var title: String {
        switch self {
        case .none: "Нет"
        case .even: "Even"
        case .odd: "Odd"
        }
    }
}

enum SerialFlowControl: String, Codable, CaseIterable, Identifiable {
    case none
    case hardware
    case software

    var id: String { rawValue }
    func localizedTitle(english: Bool = UpdateLocalization.usesEnglish) -> String {
        UpdateLocalization.key("terminal.serial.flow.\(rawValue)", english: english)
    }
    var title: String {
        switch self {
        case .none: "Нет"
        case .hardware: "Hardware"
        case .software: "Software"
        }
    }
}

enum TerminalWorkspaceLayout: String, Codable, CaseIterable, Identifiable {
    case single
    case splitHorizontal
    case splitVertical
    case grid

    var id: String { rawValue }

    var localizedTitle: String {
        title(forEnglish: UpdateLocalization.usesEnglish)
    }

    private func title(forEnglish english: Bool) -> String {
        switch self {
        case .single: english ? "Single pane" : "Одна панель"
        case .splitHorizontal: english ? "Split left to right" : "Разделить слева направо"
        case .splitVertical: english ? "Split top to bottom" : "Разделить сверху вниз"
        case .grid: english ? "Grid of up to four panes" : "Сетка до четырёх панелей"
        }
    }

    func localizedSummary(tabCount: Int, english: Bool = UpdateLocalization.usesEnglish) -> String {
        let layout = title(forEnglish: english)
        if english {
            return "\(tabCount) \(tabCount == 1 ? "tab" : "tabs") · \(layout)"
        }
        let lastTwo = tabCount % 100
        let noun: String
        if (11...14).contains(lastTwo) {
            noun = "вкладок"
        } else {
            switch tabCount % 10 {
            case 1: noun = "вкладка"
            case 2...4: noun = "вкладки"
            default: noun = "вкладок"
            }
        }
        return "\(tabCount) \(noun) · \(layout)"
    }

    var title: String {
        switch self {
        case .single: "Одна панель"
        case .splitHorizontal: "Разделить слева направо"
        case .splitVertical: "Разделить сверху вниз"
        case .grid: "Сетка до четырёх панелей"
        }
    }

    var systemImage: String {
        switch self {
        case .single: "rectangle"
        case .splitHorizontal: "rectangle.split.2x1"
        case .splitVertical: "rectangle.split.1x2"
        case .grid: "square.grid.2x2"
        }
    }
}

enum TerminalWorkspaceSessionState: Equatable {
    case connecting
    case connected
    case reconnecting
    case stopping
    case disconnected
    case error(Int32)

    func localizedTitle(english: Bool = UpdateLocalization.usesEnglish) -> String {
        let suffix: String
        switch self {
        case .connecting: suffix = "connecting"
        case .connected: suffix = "connected"
        case .reconnecting: suffix = "reconnecting"
        case .stopping: suffix = "stopping"
        case .disconnected: suffix = "disconnected"
        case .error: suffix = "error"
        }
        return UpdateLocalization.key("terminal.state.\(suffix)", english: english)
    }

    func localizedDetail(english: Bool = UpdateLocalization.usesEnglish) -> String? {
        guard case let .error(code) = self else { return nil }
        return UpdateLocalization.formatted("terminal.state.exitCode", english: english, code)
    }

    static func resolve(
        phase: EmbeddedTerminalPhase,
        isReconnecting: Bool = false,
        terminationRequested: Bool = false
    ) -> TerminalWorkspaceSessionState {
        if isReconnecting {
            return .reconnecting
        }
        switch phase {
        case .idle:
            return .disconnected
        case .starting:
            return .connecting
        case .running:
            return .connected
        case .stopping:
            return .stopping
        case let .finished(code):
            return code == 0 || terminationRequested ? .disconnected : .error(code)
        }
    }

    var title: String {
        switch self {
        case .connecting:
            "Подключение…"
        case .connected:
            "Подключено"
        case .reconnecting:
            "Переподключение…"
        case .stopping:
            "Остановка…"
        case .disconnected:
            "Отключено"
        case .error:
            "Ошибка"
        }
    }

    var detail: String? {
        localizedDetail()
    }

    var systemImage: String {
        switch self {
        case .connecting:
            "circle.dotted"
        case .connected:
            "checkmark.circle.fill"
        case .reconnecting:
            "arrow.triangle.2.circlepath.circle.fill"
        case .stopping:
            "stop.circle"
        case .disconnected:
            "circle"
        case .error:
            "exclamationmark.triangle.fill"
        }
    }
}

struct TerminalTabConnection: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case savedProfile
        case custom
        case telnet
        case serial
        case local

        var id: String { rawValue }

        var title: String {
            switch self {
            case .savedProfile: "Из сохранённых"
            case .custom: "SSH"
            case .telnet: "Telnet"
            case .serial: "Serial"
            case .local: "Этот Mac"
            }
        }
    }

    var kind: Kind
    var profileID: UUID?
    var host: String
    var username: String
    var port: Int
    var authenticationMode: SSHAuthenticationMode?
    var identityID: UUID?
    var jumpHostProfileID: UUID?
    var workingDirectory: String?
    var serialDevicePath: String?
    var serialBaudRate: Int?
    var serialDataBits: Int?
    var serialParity: SerialParity?
    var serialStopBits: Int?
    var serialFlowControl: SerialFlowControl?

    static func savedProfile(_ id: UUID) -> TerminalTabConnection {
        TerminalTabConnection(
            kind: .savedProfile,
            profileID: id,
            host: "",
            username: "",
            port: 22,
            authenticationMode: nil,
            identityID: nil,
            jumpHostProfileID: nil,
            workingDirectory: nil,
            serialDevicePath: nil,
            serialBaudRate: nil,
            serialDataBits: nil,
            serialParity: nil,
            serialStopBits: nil,
            serialFlowControl: nil
        )
    }

    static func custom(
        host: String,
        username: String,
        port: Int = 22,
        authenticationMode: SSHAuthenticationMode? = nil,
        identityID: UUID? = nil,
        jumpHostProfileID: UUID? = nil
    ) -> TerminalTabConnection {
        TerminalTabConnection(
            kind: .custom,
            profileID: nil,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            authenticationMode: authenticationMode,
            identityID: identityID,
            jumpHostProfileID: jumpHostProfileID,
            workingDirectory: nil,
            serialDevicePath: nil,
            serialBaudRate: nil,
            serialDataBits: nil,
            serialParity: nil,
            serialStopBits: nil,
            serialFlowControl: nil
        )
    }

    static func telnet(host: String, port: Int = 23) -> TerminalTabConnection {
        TerminalTabConnection(
            kind: .telnet,
            profileID: nil,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            username: "",
            port: port,
            authenticationMode: nil,
            identityID: nil,
            jumpHostProfileID: nil,
            workingDirectory: nil,
            serialDevicePath: nil,
            serialBaudRate: nil,
            serialDataBits: nil,
            serialParity: nil,
            serialStopBits: nil,
            serialFlowControl: nil
        )
    }

    static func serial(
        devicePath: String,
        baudRate: Int = 9_600,
        dataBits: Int = 8,
        parity: SerialParity = .none,
        stopBits: Int = 1,
        flowControl: SerialFlowControl = .none
    ) -> TerminalTabConnection {
        TerminalTabConnection(
            kind: .serial,
            profileID: nil,
            host: "",
            username: "",
            port: 0,
            authenticationMode: nil,
            identityID: nil,
            jumpHostProfileID: nil,
            workingDirectory: nil,
            serialDevicePath: devicePath,
            serialBaudRate: baudRate,
            serialDataBits: dataBits,
            serialParity: parity,
            serialStopBits: stopBits,
            serialFlowControl: flowControl
        )
    }

    static func local(workingDirectory: String? = nil) -> TerminalTabConnection {
        TerminalTabConnection(
            kind: .local,
            profileID: nil,
            host: "",
            username: "",
            port: 0,
            authenticationMode: nil,
            identityID: nil,
            jumpHostProfileID: nil,
            workingDirectory: workingDirectory,
            serialDevicePath: nil,
            serialBaudRate: nil,
            serialDataBits: nil,
            serialParity: nil,
            serialStopBits: nil,
            serialFlowControl: nil
        )
    }

    var normalizedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isValidCustomConnection: Bool {
        kind == .custom
            && !normalizedHost.isEmpty
            && (1...65_535).contains(port)
            && !normalizedUsername.contains(where: { $0.isWhitespace || $0.isNewline })
    }

    var isValidTelnetConnection: Bool {
        kind == .telnet && !normalizedHost.isEmpty && (1...65_535).contains(port)
    }

    var isValidSerialConnection: Bool {
        guard kind == .serial,
              let path = serialDevicePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/dev/cu."),
              let baudRate = serialBaudRate,
              let dataBits = serialDataBits,
              let stopBits = serialStopBits
        else { return false }
        return !path.contains(where: { $0.isNewline })
            && TerminalTransportService.supportedBaudRates.contains(baudRate)
            && (5...8).contains(dataBits)
            && (1...2).contains(stopBits)
    }

    func displayLabel(profiles: [ConnectionProfile]) -> String {
        switch kind {
        case .savedProfile:
            guard let profileID,
                  let profile = profiles.first(where: { $0.id == profileID })
            else { return "Сохранённый профиль недоступен" }
            let user = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let destination = user.isEmpty ? profile.host : "\(user)@\(profile.host)"
            return profile.sshPort == 22 ? destination : "\(destination):\(profile.sshPort)"
        case .custom:
            let destination = normalizedUsername.isEmpty
                ? normalizedHost
                : "\(normalizedUsername)@\(normalizedHost)"
            return port == 22 ? destination : "\(destination):\(port)"
        case .telnet:
            return "telnet://\(normalizedHost):\(port)"
        case .serial:
            return serialDevicePath ?? "Serial device"
        case .local:
            return workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
        }
    }
}

struct TerminalWorkspaceTab: Identifiable {
    let id: UUID
    var title: String
    var generatedTitleNumber: Int?
    let session: TerminalSessionModel
    var isPrimary: Bool
    var connection: TerminalTabConnection
    var isPinned: Bool
    var colorIndex: Int
    var isEphemeral: Bool
    let appearance: TerminalAppearanceStore

    @MainActor
    init(
        id: UUID,
        title: String,
        generatedTitleNumber: Int? = nil,
        session: TerminalSessionModel,
        isPrimary: Bool,
        connection: TerminalTabConnection,
        isPinned: Bool,
        colorIndex: Int,
        isEphemeral: Bool = false,
        appearanceDefaults: UserDefaults = NativeCloudWorkspace.current.defaults
    ) {
        self.id = id
        self.title = title
        self.generatedTitleNumber = generatedTitleNumber
        self.session = session
        self.isPrimary = isPrimary
        self.connection = connection
        self.isPinned = isPinned
        self.colorIndex = colorIndex
        self.isEphemeral = isEphemeral
        appearance = TerminalAppearanceStore(
            defaults: appearanceDefaults,
            storageNamespace: "pane.\(id.uuidString)",
            cloneGlobalIfMissing: true
        )
    }

    @MainActor var isEmptyPlaceholder: Bool {
        !session.isRunning
            && connection.kind == .custom
            && connection.normalizedHost.isEmpty
            && connection.normalizedUsername.isEmpty
    }
}

struct StoredTerminalWorkspace: Codable {
    struct Tab: Codable {
        let id: UUID
        var title: String
        var generatedTitleNumber: Int?
        let isPrimary: Bool
        var connection: TerminalTabConnection?
        var isPinned: Bool?
        var colorIndex: Int?
    }

    var tabs: [Tab]
    var selectedTabID: UUID?
    var secondaryTabID: UUID?
    var layout: TerminalWorkspaceLayout
}

struct TerminalWorkspaceSnapshot: Codable, Equatable, Sendable {
    struct Tab: Codable, Equatable, Sendable {
        let id: UUID
        var title: String
        var generatedTitleNumber: Int?
        var isPrimary: Bool
        var connection: TerminalTabConnection
        var isPinned: Bool
        var colorIndex: Int
        var appearance: TerminalAppearanceWorkspaceSnapshot
    }

    var tabs: [Tab]
    var selectedTabID: UUID?
    var secondaryTabID: UUID?
    var layout: TerminalWorkspaceLayout
}

@MainActor
final class TerminalWorkspaceModel: ObservableObject {
    @Published private(set) var tabs: [TerminalWorkspaceTab]
    @Published var selectedTabID: UUID {
        didSet { normalizeSelectionAndPersist() }
    }
    @Published var secondaryTabID: UUID? {
        didSet { normalizeSelectionAndPersist() }
    }
    @Published var layout: TerminalWorkspaceLayout {
        didSet { normalizeSelectionAndPersist() }
    }
    @Published private(set) var remoteContexts: [UUID: TerminalRemoteContextSnapshot] = [:]

    let profileID: UUID

    private let defaults: UserDefaults
    private let language: AppLanguageStore
    private var languageObserver: AnyCancellable?
    private var sessionObservers: [UUID: AnyCancellable] = [:]
    private var sessionPhaseObservers: [UUID: AnyCancellable] = [:]
    private var appearanceObservers: [UUID: AnyCancellable] = [:]
    private var isRestoring = true
    private var storageKey: String {
        NativeStorageMigration.workspaceKey(for: profileID)
    }

    init(
        profileID: UUID,
        primarySession: TerminalSessionModel,
        primaryConnection: TerminalTabConnection? = nil,
        defaults: UserDefaults = NativeCloudWorkspace.current.defaults,
        language: AppLanguageStore = .shared
    ) {
        self.profileID = profileID
        self.defaults = defaults
        self.language = language

        let initialStorageKey = NativeStorageMigration.workspaceKey(for: profileID)
        let stored = defaults.data(forKey: initialStorageKey)
            .flatMap { try? JSONDecoder().decode(StoredTerminalWorkspace.self, from: $0) }
        let primaryMetadata = stored?.tabs.first(where: \.isPrimary)
            ?? stored?.tabs.first
            ?? StoredTerminalWorkspace.Tab(
                id: UUID(),
                title: Self.generatedTitle(1, language: language.selection),
                generatedTitleNumber: 1,
                isPrimary: true,
                connection: nil,
                isPinned: false,
                colorIndex: 0
            )
        var restoredTabs = [
            TerminalWorkspaceTab(
                id: primaryMetadata.id,
                title: primaryMetadata.generatedTitleNumber.map {
                    Self.generatedTitle($0, language: language.selection)
                } ?? primaryMetadata.title,
                generatedTitleNumber: primaryMetadata.generatedTitleNumber,
                session: primarySession,
                isPrimary: true,
                connection: primaryMetadata.connection
                    ?? primaryConnection
                    ?? .savedProfile(profileID),
                isPinned: primaryMetadata.isPinned ?? false,
                colorIndex: primaryMetadata.colorIndex ?? 0,
                appearanceDefaults: defaults
            )
        ]
        let additionalMetadata = Array(
            (stored?.tabs.filter { $0.id != primaryMetadata.id } ?? []).prefix(7)
        )
        for metadata in additionalMetadata {
            restoredTabs.append(
                TerminalWorkspaceTab(
                    id: metadata.id,
                    title: metadata.generatedTitleNumber.map {
                        Self.generatedTitle($0, language: language.selection)
                    } ?? metadata.title,
                    generatedTitleNumber: metadata.generatedTitleNumber,
                    session: TerminalSessionModel(),
                    isPrimary: false,
                    connection: metadata.connection ?? .savedProfile(profileID),
                    isPinned: metadata.isPinned ?? false,
                    colorIndex: metadata.colorIndex ?? restoredTabs.count % 6,
                    appearanceDefaults: defaults
                )
            )
        }
        if let storedOrder = stored?.tabs.map(\.id) {
            let positions = Dictionary(
                uniqueKeysWithValues: storedOrder.enumerated().map {
                    ($0.element, $0.offset)
                }
            )
            restoredTabs.sort {
                positions[$0.id, default: Int.max] < positions[$1.id, default: Int.max]
            }
        }
        tabs = restoredTabs
        selectedTabID = stored?.selectedTabID.flatMap { id in
            restoredTabs.contains(where: { $0.id == id }) ? id : nil
        } ?? restoredTabs[0].id
        secondaryTabID = stored?.secondaryTabID.flatMap { id in
            restoredTabs.contains(where: { $0.id == id }) ? id : nil
        }
        layout = stored?.layout ?? .single
        observeSessions()
        languageObserver = language.$selection.dropFirst().sink { [weak self] selection in
            self?.refreshGeneratedTitles(for: selection)
        }
        isRestoring = false
        normalizeSelectionAndPersist()
    }

    var selectedTab: TerminalWorkspaceTab {
        tabs.first(where: { $0.id == selectedTabID }) ?? tabs[0]
    }

    var secondaryTab: TerminalWorkspaceTab? {
        guard layout != .single,
              let secondaryTabID,
              secondaryTabID != selectedTabID
        else { return nil }
        return tabs.first(where: { $0.id == secondaryTabID })
    }

    var runningSessionCount: Int {
        tabs.filter { $0.session.isRunning }.count
    }

    var hasRunningSession: Bool { runningSessionCount > 0 }

    var isEmptyState: Bool {
        tabs.count == 1 && tabs[0].isEmptyPlaceholder
    }

    var displayedTabs: [TerminalWorkspaceTab] {
        isEmptyState ? [] : tabs
    }

    func visibleTabs(limit: Int = 4) -> [TerminalWorkspaceTab] {
        Array(displayedTabs.prefix(max(1, limit)))
    }

    func orderedSplitTabs() -> [TerminalWorkspaceTab] {
        guard let secondaryTab else { return [selectedTab] }
        let visibleIDs = Set([selectedTab.id, secondaryTab.id])
        return tabs.filter { visibleIDs.contains($0.id) }
    }

    /// The menu command may reuse only a proven generated, dormant primary tab.
    /// A persisted title without provenance might be user-defined, even when its
    /// text resembles a default title, so opening a new tab must preserve it.
    func tabForNewLocalTerminalCommand(workingDirectory: String) -> TerminalWorkspaceTab? {
        if displayedTabs.count == 1,
           let primary = displayedTabs.first,
           primary.generatedTitleNumber != nil,
           !primary.session.isRunning {
            selectedTabID = primary.id
            return primary
        }
        return addTab(connection: .local(workingDirectory: workingDirectory))
    }

    func moveTab(_ draggedID: UUID, to targetID: UUID) {
        guard draggedID != targetID,
              let sourceIndex = tabs.firstIndex(where: { $0.id == draggedID }),
              let targetIndex = tabs.firstIndex(where: { $0.id == targetID })
        else { return }
        let draggedTab = tabs.remove(at: sourceIndex)
        let destinationIndex = min(targetIndex, tabs.endIndex)
        tabs.insert(draggedTab, at: destinationIndex)
        persist()
        objectWillChange.send()
    }

    @discardableResult
    func addTab(
        connection: TerminalTabConnection? = nil,
        title: String? = nil,
        select: Bool = true,
        ephemeral: Bool = false
    ) -> TerminalWorkspaceTab? {
        if isEmptyState {
            let resolvedConnection = connection ?? .savedProfile(profileID)
            let generated = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
            tabs[0].connection = resolvedConnection
            tabs[0].title = Self.normalizedTitle(
                title ?? Self.generatedTitle(1, language: language.selection),
                fallback: Self.generatedTitle(1, language: language.selection)
            )
            tabs[0].generatedTitleNumber = generated ? 1 : nil
            tabs[0].isEphemeral = ephemeral
            selectedTabID = tabs[0].id
            persist()
            objectWillChange.send()
            return tabs[0]
        }
        guard tabs.count < 8 else { return nil }
        let number = (tabs.compactMap(\.generatedTitleNumber).max() ?? 0) + 1
        let generated = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        let tab = TerminalWorkspaceTab(
            id: UUID(),
            title: Self.normalizedTitle(
                title ?? Self.generatedTitle(number, language: language.selection),
                fallback: Self.generatedTitle(number, language: language.selection)
            ),
            generatedTitleNumber: generated ? number : nil,
            session: TerminalSessionModel(),
            isPrimary: false,
            connection: connection ?? .savedProfile(profileID),
            isPinned: false,
            colorIndex: tabs.count % 6,
            isEphemeral: ephemeral,
            appearanceDefaults: defaults
        )
        tabs.append(tab)
        observe(tab)
        if select { selectedTabID = tab.id }
        persist()
        objectWillChange.send()
        return tab
    }

    @discardableResult
    func duplicateTab(_ id: UUID) -> TerminalWorkspaceTab? {
        guard let source = tabs.first(where: { $0.id == id }), tabs.count < 8 else { return nil }
        let baseTitle = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let created = addTab(
            connection: source.connection,
            title: baseTitle.isEmpty ? "Копия терминала" : "\(baseTitle) · копия",
            ephemeral: source.isEphemeral
        ) else { return nil }
        if let index = tabs.firstIndex(where: { $0.id == created.id }) {
            tabs[index].colorIndex = source.colorIndex
            tabs[index].appearance.copySettings(from: source.appearance)
            tabs[index].isPinned = false
            persist()
            objectWillChange.send()
        }
        return tabs.first(where: { $0.id == created.id })
    }

    func togglePinned(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].isPinned.toggle()
        persist()
        objectWillChange.send()
    }

    func cycleColor(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].colorIndex = (tabs[index].colorIndex + 1) % 6
        persist()
        objectWillChange.send()
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), !tabs[index].isPinned else { return }
        if tabs.count == 1 {
            tabs[0].session.stop()
            remoteContexts[id] = nil
            tabs[0].title = Self.generatedTitle(0, language: language.selection)
            tabs[0].generatedTitleNumber = 0
            tabs[0].connection = .custom(host: "", username: "")
            tabs[0].isPrimary = true
            tabs[0].isEphemeral = false
            layout = .single
            secondaryTabID = nil
            persist()
            objectWillChange.send()
            return
        }
        let wasPrimary = tabs[index].isPrimary
        tabs[index].session.stop()
        remoteContexts[id] = nil
        sessionObservers[id] = nil
        sessionPhaseObservers[id] = nil
        appearanceObservers[id] = nil
        tabs.remove(at: index)
        if wasPrimary {
            tabs[0].isPrimary = true
        }
        if selectedTabID == id {
            selectedTabID = tabs[min(index, tabs.count - 1)].id
        }
        if secondaryTabID == id { secondaryTabID = nil }
        normalizeSelectionAndPersist()
        objectWillChange.send()
    }

    func renameTab(_ id: UUID, to rawTitle: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].title = Self.normalizedTitle(
            rawTitle,
            fallback: Self.generatedTitle(index + 1, language: language.selection)
        )
        tabs[index].generatedTitleNumber = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? index + 1 : nil
        persist()
        objectWillChange.send()
    }

    @discardableResult
    func updateConnection(
        tabID: UUID,
        connection: TerminalTabConnection,
        suggestedTitle: String
    ) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }),
              !tabs[index].session.isRunning
        else { return false }
        tabs[index].connection = connection
        remoteContexts[tabID] = nil
        let generatedNumber = suggestedTitle == tabs[index].title
            ? tabs[index].generatedTitleNumber : nil
        tabs[index].title = Self.normalizedTitle(
            suggestedTitle,
            fallback: Self.generatedTitle(index + 1, language: language.selection)
        )
        tabs[index].generatedTitleNumber = generatedNumber
        persist()
        objectWillChange.send()
        return true
    }

    func remoteContext(for tabID: UUID) -> TerminalRemoteContextSnapshot? {
        remoteContexts[tabID]
    }

    func setRemoteContext(
        _ context: TerminalRemoteContextSnapshot?,
        for tabID: UUID
    ) {
        if let context {
            remoteContexts[tabID] = context
        } else {
            remoteContexts.removeValue(forKey: tabID)
        }
    }

    func invalidateRemoteContext(for tabID: UUID) {
        remoteContexts.removeValue(forKey: tabID)
    }

    func setLayout(_ newLayout: TerminalWorkspaceLayout) {
        guard !isEmptyState else {
            layout = newLayout
            secondaryTabID = nil
            return
        }
        if newLayout != .single, tabs.count == 1 {
            _ = addTab(select: false)
        }
        layout = newLayout
        if newLayout != .single {
            secondaryTabID = tabs.first(where: { $0.id != selectedTabID })?.id
        }
    }

    func selectSecondary(_ id: UUID?) {
        guard let id,
              id != selectedTabID,
              tabs.contains(where: { $0.id == id })
        else {
            secondaryTabID = nil
            return
        }
        secondaryTabID = id
    }

    func workspaceSnapshot() -> TerminalWorkspaceSnapshot {
        TerminalWorkspaceSnapshot(
            tabs: tabs.filter { !$0.isEphemeral }.map { tab in
                TerminalWorkspaceSnapshot.Tab(
                    id: tab.id,
                    title: tab.title,
                    generatedTitleNumber: tab.generatedTitleNumber,
                    isPrimary: tab.isPrimary,
                    connection: tab.connection,
                    isPinned: tab.isPinned,
                    colorIndex: tab.colorIndex,
                    appearance: tab.appearance.workspaceSnapshot
                )
            },
            selectedTabID: selectedTabID,
            secondaryTabID: secondaryTabID,
            layout: layout
        )
    }

    @discardableResult
    func restoreWorkspaceSnapshot(_ snapshot: TerminalWorkspaceSnapshot) -> Bool {
        guard !hasRunningSession else { return false }
        var metadata = Array(snapshot.tabs.prefix(8))
        guard !metadata.isEmpty else { return false }

        var seen = Set<UUID>()
        metadata = metadata.filter { seen.insert($0.id).inserted }
        guard !metadata.isEmpty else { return false }
        let primaryIndex = metadata.firstIndex(where: { $0.isPrimary }) ?? 0
        for index in metadata.indices {
            metadata[index].isPrimary = index == primaryIndex
        }

        let reusablePrimarySession = tabs.first(where: { $0.isPrimary })?.session
            ?? tabs.first?.session
            ?? TerminalSessionModel()

        isRestoring = true
        sessionObservers.removeAll()
        sessionPhaseObservers.removeAll()
        appearanceObservers.removeAll()
        remoteContexts.removeAll()

        var restored: [TerminalWorkspaceTab] = []
        for item in metadata {
            let tab = TerminalWorkspaceTab(
                id: item.id,
                title: item.generatedTitleNumber.map {
                    Self.generatedTitle($0, language: language.selection)
                } ?? item.title,
                generatedTitleNumber: item.generatedTitleNumber,
                session: item.isPrimary ? reusablePrimarySession : TerminalSessionModel(),
                isPrimary: item.isPrimary,
                connection: item.connection,
                isPinned: item.isPinned,
                colorIndex: item.colorIndex,
                appearanceDefaults: defaults
            )
            tab.appearance.applyWorkspaceSnapshot(item.appearance)
            restored.append(tab)
        }

        tabs = restored
        selectedTabID = snapshot.selectedTabID.flatMap { id in
            restored.contains(where: { $0.id == id }) ? id : nil
        } ?? restored[0].id
        secondaryTabID = snapshot.secondaryTabID.flatMap { id in
            restored.contains(where: { $0.id == id && $0.id != selectedTabID }) ? id : nil
        }
        layout = snapshot.layout
        observeSessions()
        isRestoring = false
        normalizeSelectionAndPersist()
        objectWillChange.send()
        return true
    }

    func stopAll() {
        tabs.forEach { $0.session.stop() }
    }

    func sendInput(
        _ data: Data,
        from sourceTabID: UUID,
        broadcast: Bool
    ) {
        guard let source = tabs.first(where: { $0.id == sourceTabID }) else { return }
        source.session.sendInput(data)
        guard broadcast else { return }
        for tab in tabs where tab.id != sourceTabID && tab.session.isRunning {
            tab.session.sendInput(data)
        }
    }

    private func observeSessions() {
        for tab in tabs {
            observe(tab)
        }
    }

    private func observe(_ tab: TerminalWorkspaceTab) {
        sessionObservers[tab.id] = tab.session.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.objectWillChange.send()
            }
        }
        sessionPhaseObservers[tab.id] = tab.session.$phase.sink { [weak self] phase in
            guard !phase.isRunning else { return }
            Task { @MainActor [weak self] in
                self?.invalidateRemoteContext(for: tab.id)
            }
        }
        appearanceObservers[tab.id] = tab.appearance.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.objectWillChange.send()
            }
        }
    }

    private func normalizeSelectionAndPersist() {
        guard !isRestoring, !tabs.isEmpty else { return }
        if !tabs.contains(where: { $0.id == selectedTabID }) {
            selectedTabID = tabs[0].id
            return
        }
        if layout == .single {
            if secondaryTabID != nil { secondaryTabID = nil }
        } else {
            let secondaryExists = secondaryTabID.map { secondaryID in
                tabs.contains(where: { $0.id == secondaryID })
            } ?? false
            if secondaryTabID == selectedTabID || !secondaryExists {
                let replacement = tabs.first(where: { $0.id != selectedTabID })?.id
                if secondaryTabID != replacement { secondaryTabID = replacement }
            }
        }
        persist()
    }

    private func persist() {
        guard !isRestoring else { return }
        let value = StoredTerminalWorkspace(
            tabs: tabs.filter { !$0.isEphemeral }.map {
                StoredTerminalWorkspace.Tab(
                    id: $0.id,
                    title: $0.title,
                    generatedTitleNumber: $0.generatedTitleNumber,
                    isPrimary: $0.isPrimary,
                    connection: $0.connection,
                    isPinned: $0.isPinned,
                    colorIndex: $0.colorIndex
                )
            },
            selectedTabID: selectedTabID,
            secondaryTabID: secondaryTabID,
            layout: layout
        )
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: storageKey)
        }
    }

    private static func normalizedTitle(_ value: String, fallback: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        return String(trimmed.prefix(40))
    }

    private static func generatedTitle(_ number: Int, language: AppLanguage) -> String {
        if number == 0 {
            return language.usesEnglish ? "New Terminal" : "Новый терминал"
        }
        return "\(language.usesEnglish ? "Terminal" : "Терминал") \(number)"
    }

    private func refreshGeneratedTitles(for selection: AppLanguage) {
        var changed = false
        for index in tabs.indices {
            guard let number = tabs[index].generatedTitleNumber else { continue }
            let title = Self.generatedTitle(number, language: selection)
            guard tabs[index].title != title else { continue }
            tabs[index].title = title
            changed = true
        }
        if changed { persist() }
    }
}
