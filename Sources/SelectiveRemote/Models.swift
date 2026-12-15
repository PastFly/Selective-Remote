import CoreGraphics
import Foundation

enum AppBrand {
    static let name = "Selective Remote"
    static let tagline = "RDP · SSH · SFTP"
}

enum AppBuildInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Development"
    }

    static var displayText: String { "v\(version)" }
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            ?? "Development"
    }
    static var fullText: String { "\(AppBrand.name) \(displayText) · Community" }
}

struct DisplayDescriptor: Identifiable, Hashable {
    let id: String
    let systemID: UInt32
    let name: String
    let frame: CGRect
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let isBuiltIn: Bool
    let isSystemMain: Bool

    var resolutionText: String { "\(pixelWidth) × \(pixelHeight)" }
    var rdpWidthHint: Int { max(1, Int(frame.width.rounded())) }
    var rdpHeightHint: Int { max(1, Int(frame.height.rounded())) }

    var refreshText: String {
        refreshRate > 0
            ? "\(Int(refreshRate.rounded())) \(UpdateLocalization.text(ru: "Гц", en: "Hz"))"
            : UpdateLocalization.text(ru: "частота неизвестна", en: "refresh rate unknown")
    }
}

enum RDPDisplayStatus: Equatable, Sendable {
    case discovered(Int)
    case changing
    case updated(Int)
    case monitorDisconnected
    case macBookClosed
    case teamHostDisconnected
    case topologyChanged
    case topologyChangedShort
    case selectedMonitorReturned
    case reconnecting(Int, Int)
    case reconnectExhausted(Int)

    var text: String {
        switch self {
        case .discovered(let count):
            UpdateLocalization.text(ru: "Обнаружено дисплеев: \(count)", en: "Displays found: \(count)")
        case .changing:
            UpdateLocalization.text(
                ru: "Конфигурация дисплеев меняется — ожидаем стабилизацию",
                en: "Display configuration is changing — waiting for it to stabilize"
            )
        case .updated(let count):
            UpdateLocalization.text(ru: "Конфигурация дисплеев обновлена: \(count)", en: "Display configuration updated: \(count)")
        case .monitorDisconnected:
            UpdateLocalization.text(
                ru: "Монитор отключён — подключитесь повторно, чтобы использовать доступные дисплеи",
                en: "Monitor disconnected — reconnect to use the available displays"
            )
        case .macBookClosed:
            UpdateLocalization.text(
                ru: "Экран MacBook закрыт — перестраиваем RDP на внешние дисплеи",
                en: "MacBook screen closed — moving RDP to external displays"
            )
        case .teamHostDisconnected:
            UpdateLocalization.text(
                ru: "Team Host отключён после изменения конфигурации мониторов",
                en: "The Team Host disconnected after the monitor configuration changed"
            )
        case .topologyChanged:
            UpdateLocalization.text(
                ru: "Конфигурация мониторов изменилась — перестраиваем RDP на доступных дисплеях",
                en: "Monitor configuration changed — rebuilding RDP for the available displays"
            )
        case .topologyChangedShort:
            UpdateLocalization.text(ru: "Конфигурация мониторов изменилась", en: "Monitor configuration changed")
        case .selectedMonitorReturned:
            UpdateLocalization.text(
                ru: "Выбранный монитор подключён — восстанавливаем RDP-схему",
                en: "Selected monitor connected — restoring the RDP layout"
            )
        case .reconnecting(let attempt, let maximum):
            UpdateLocalization.text(
                ru: "RDP: переподключение, попытка \(attempt)/\(maximum)",
                en: "RDP: reconnecting, attempt \(attempt)/\(maximum)"
            )
        case .reconnectExhausted(let maximum):
            UpdateLocalization.text(
                ru: "RDP не восстановлен после \(maximum) попыток",
                en: "RDP did not reconnect after \(maximum) attempts"
            )
        }
    }
}

enum RDPDisplayLabels {
    static func name(for display: DisplayDescriptor?) -> String {
        display?.name ?? UpdateLocalization.text(ru: "Дисплей", en: "Display")
    }
}

enum HostScopeLabels {
    static var personal: String { UpdateLocalization.text(ru: "Личные", en: "Personal") }
    static var team: String { UpdateLocalization.text(ru: "Командные", en: "Team") }
}

enum DisplaySnapshotStability {
    /// A fullscreen transition can briefly remove or renumber screens in AppKit.
    /// Only a removal present in two snapshots separated by a quiet period is
    /// considered a physical disconnect. An empty snapshot is never destructive;
    /// sleep is handled by NSWorkspace notifications instead.
    static func confirmedRemoved(
        previous: Set<String>,
        first: Set<String>,
        second: Set<String>
    ) -> Set<String> {
        guard !second.isEmpty, first == second else { return [] }
        return previous.subtracting(second)
    }

    /// Closing a MacBook lid can invalidate the built-in SDL display before
    /// the normal 2s + 6s AppKit stability sampling finishes. Only this
    /// clamshell-shaped transition is eligible for an immediate handoff.
    static func immediateBuiltInRemoval(
        previous: [DisplayDescriptor],
        current: [DisplayDescriptor]
    ) -> Set<String> {
        guard !current.isEmpty else { return [] }
        let currentIDs = Set(current.map(\.id))
        let removed = Set(previous.map(\.id)).subtracting(currentIDs)
        guard previous.contains(where: {
            $0.isBuiltIn && removed.contains($0.id)
        }) else { return [] }
        return removed
    }

    /// External display removal can use a short confirmation window once an
    /// already-connected RDP session actually uses one of the missing IDs.
    /// Additions, rearrangements and empty snapshots remain on the conservative
    /// debounce path.
    static func shouldFastTrackRemovalCandidate(
        previous: Set<String>,
        first: Set<String>,
        activeSelectedIDs: Set<String>
    ) -> Bool {
        guard !first.isEmpty else { return false }
        let removed = previous.subtracting(first)
        guard !removed.isEmpty else { return false }
        return !activeSelectedIDs.isDisjoint(with: removed)
    }
}

struct VirtualDisplayPosition: Codable, Equatable, Hashable {
    var x: Int
    var y: Int
}

struct DisplayPlacement: Equatable {
    let id: String
    let virtualFrame: CGRect
    let isPrimary: Bool
}

enum DisplayLayoutMode: String, Codable, CaseIterable, Identifiable {
    case automatic
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: UpdateLocalization.text(ru: "Автоматически", en: "Automatic")
        case .custom: UpdateLocalization.text(ru: "Вручную", en: "Manual")
        }
    }
}

enum DisplayArrangementPreset {
    case horizontal
    case vertical
}

enum VirtualTopologyMapper {
    /// Backwards-compatible automatic layout used by existing profiles and tests.
    static func compact(
        displays: [DisplayDescriptor],
        selectedIDs: Set<String>,
        primaryID: String?
    ) -> [DisplayPlacement] {
        layout(
            displays: displays,
            selectedIDs: selectedIDs,
            primaryID: primaryID,
            mode: .automatic,
            customOrigins: [:]
        )
    }

    /// Produces the Windows monitor topology from any currently available displays.
    /// Unknown or disconnected display IDs stay in the profile but are omitted until
    /// macOS reports them again.
    static func layout(
        displays: [DisplayDescriptor],
        selectedIDs: Set<String>,
        primaryID: String?,
        mode: DisplayLayoutMode,
        customOrigins: [String: VirtualDisplayPosition]
    ) -> [DisplayPlacement] {
        let selected = displays
            .filter { selectedIDs.contains($0.id) }
            .sorted {
                if $0.frame.minX == $1.frame.minX { return $0.frame.minY > $1.frame.minY }
                return $0.frame.minX < $1.frame.minX
            }
        guard !selected.isEmpty else { return [] }

        let effectivePrimary = selected.contains(where: { $0.id == primaryID })
            ? primaryID
            : selected.first?.id
        guard let effectivePrimary else { return [] }

        let automatic = automaticOrigins(selected: selected, primaryID: effectivePrimary)
        var origins = automatic
        if mode == .custom {
            for display in selected {
                if let origin = customOrigins[display.id] {
                    origins[display.id] = origin
                }
            }
            origins = normalized(origins, primaryID: effectivePrimary)
        }

        return selected.map { display in
            let origin = origins[display.id] ?? VirtualDisplayPosition(x: 0, y: 0)
            return DisplayPlacement(
                id: display.id,
                virtualFrame: CGRect(
                    x: CGFloat(origin.x),
                    y: CGFloat(origin.y),
                    width: CGFloat(display.rdpWidthHint),
                    height: CGFloat(display.rdpHeightHint)
                ),
                isPrimary: display.id == effectivePrimary
            )
        }
    }

    static func origins(from placements: [DisplayPlacement]) -> [String: VirtualDisplayPosition] {
        Dictionary(uniqueKeysWithValues: placements.map {
            ($0.id, VirtualDisplayPosition(
                x: Int($0.virtualFrame.minX.rounded()),
                y: Int($0.virtualFrame.minY.rounded())
            ))
        })
    }

    static func arrangedOrigins(
        displays: [DisplayDescriptor],
        selectedIDs: Set<String>,
        primaryID: String?,
        preset: DisplayArrangementPreset
    ) -> [String: VirtualDisplayPosition] {
        let selected = displays
            .filter { selectedIDs.contains($0.id) }
            .sorted {
                if $0.frame.minX == $1.frame.minX { return $0.frame.minY > $1.frame.minY }
                return $0.frame.minX < $1.frame.minX
            }
        guard !selected.isEmpty else { return [:] }
        let effectivePrimary = selected.contains(where: { $0.id == primaryID })
            ? primaryID
            : selected.first?.id
        guard let effectivePrimary,
              let primaryIndex = selected.firstIndex(where: { $0.id == effectivePrimary })
        else { return [:] }

        var result: [String: VirtualDisplayPosition] = [:]
        result[effectivePrimary] = VirtualDisplayPosition(x: 0, y: 0)

        switch preset {
        case .horizontal:
            var negative = 0
            if primaryIndex > 0 {
                for index in stride(from: primaryIndex - 1, through: 0, by: -1) {
                    negative -= selected[index].rdpWidthHint
                    result[selected[index].id] = VirtualDisplayPosition(x: negative, y: 0)
                }
            }
            var positive = selected[primaryIndex].rdpWidthHint
            if primaryIndex + 1 < selected.count {
                for index in (primaryIndex + 1)..<selected.count {
                    result[selected[index].id] = VirtualDisplayPosition(x: positive, y: 0)
                    positive += selected[index].rdpWidthHint
                }
            }
        case .vertical:
            var negative = 0
            if primaryIndex > 0 {
                for index in stride(from: primaryIndex - 1, through: 0, by: -1) {
                    negative -= selected[index].rdpHeightHint
                    result[selected[index].id] = VirtualDisplayPosition(x: 0, y: negative)
                }
            }
            var positive = selected[primaryIndex].rdpHeightHint
            if primaryIndex + 1 < selected.count {
                for index in (primaryIndex + 1)..<selected.count {
                    result[selected[index].id] = VirtualDisplayPosition(x: 0, y: positive)
                    positive += selected[index].rdpHeightHint
                }
            }
        }
        return result
    }

    static func hasOverlaps(_ placements: [DisplayPlacement]) -> Bool {
        for lhsIndex in placements.indices {
            for rhsIndex in placements.indices where rhsIndex > lhsIndex {
                if placements[lhsIndex].virtualFrame.intersects(placements[rhsIndex].virtualFrame) {
                    return true
                }
            }
        }
        return false
    }

    private static func automaticOrigins(
        selected: [DisplayDescriptor],
        primaryID: String
    ) -> [String: VirtualDisplayPosition] {
        arrangedOrigins(
            displays: selected,
            selectedIDs: Set(selected.map(\.id)),
            primaryID: primaryID,
            preset: .horizontal
        )
    }

    private static func normalized(
        _ origins: [String: VirtualDisplayPosition],
        primaryID: String
    ) -> [String: VirtualDisplayPosition] {
        guard let primary = origins[primaryID] else { return origins }
        return origins.mapValues {
            VirtualDisplayPosition(x: $0.x - primary.x, y: $0.y - primary.y)
        }
    }
}

enum AudioMode: String, Codable, CaseIterable, Identifiable {
    case local
    case remote
    case muted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: UpdateLocalization.text(ru: "На этом Mac", en: "On this Mac")
        case .remote: UpdateLocalization.text(ru: "На удалённом компьютере", en: "On the remote computer")
        case .muted: UpdateLocalization.text(ru: "Выключен", en: "Muted")
        }
    }
}

enum CameraSelectionMode: String, Codable, Sendable {
    case builtIn
    case automatic
    case specific
}

enum CameraQualityPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case economy
    case balanced
    case high
    case automatic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .economy: UpdateLocalization.text(ru: "Экономия", en: "Economy")
        case .balanced: UpdateLocalization.text(ru: "Сбалансированное", en: "Balanced")
        case .high: UpdateLocalization.text(ru: "Высокое", en: "High")
        case .automatic: UpdateLocalization.text(ru: "Автоматически", en: "Automatic")
        }
    }

    var details: String {
        switch self {
        case .economy: UpdateLocalization.text(ru: "640 × 480 · 15 FPS · цель 0,7 Мбит/с", en: "640 × 480 · 15 FPS · 0.7 Mbps target")
        case .balanced: UpdateLocalization.text(ru: "1280 × 720 · 30 FPS · цель 1,25 Мбит/с", en: "1280 × 720 · 30 FPS · 1.25 Mbps target")
        case .high: UpdateLocalization.text(ru: "1920 × 1080 · 30 FPS · цель 2,7 Мбит/с", en: "1920 × 1080 · 30 FPS · 2.7 Mbps target")
        case .automatic: UpdateLocalization.text(ru: "До 1920 × 1080 · удалённая сторона выбирает формат", en: "Up to 1920 × 1080 · the remote side selects the format")
        }
    }

    var maximumWidth: Int? {
        switch self {
        case .economy: 640
        case .balanced: 1280
        case .high: 1920
        case .automatic: nil
        }
    }

    var maximumHeight: Int? {
        switch self {
        case .economy: 480
        case .balanced: 720
        case .high: 1080
        case .automatic: nil
        }
    }

    var maximumFramesPerSecond: Int? {
        switch self {
        case .economy: 15
        case .balanced, .high: 30
        case .automatic: nil
        }
    }

    /// FreeRDP passes this value to its H.264 encoder as a target bitrate.
    /// Automatic mode preserves the encoder's own height-based calculation.
    var maximumBitrate: Int? {
        switch self {
        case .economy: 700_000
        case .balanced: 1_250_000
        case .high: 2_700_000
        case .automatic: nil
        }
    }
}

enum ClipboardMode: String, Codable, CaseIterable, Identifiable {
    case bidirectional
    case macToWindows
    case windowsToMac
    case disabled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bidirectional: UpdateLocalization.text(ru: "В обе стороны", en: "Both directions")
        case .macToWindows: UpdateLocalization.text(ru: "Только Mac → Windows", en: "Mac → Windows only")
        case .windowsToMac: UpdateLocalization.text(ru: "Только Windows → Mac", en: "Windows → Mac only")
        case .disabled: UpdateLocalization.text(ru: "Отключён", en: "Disabled")
        }
    }
}

enum WindowsScale: Int, Codable, CaseIterable, Identifiable {
    case percent100 = 100
    case percent140 = 140
    case percent180 = 180

    var id: Int { rawValue }
    var title: String { "\(rawValue)%" }
}

enum RDPQualityPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case high
    case balanced
    case economy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: UpdateLocalization.text(ru: "Автоматически", en: "Automatic")
        case .high: UpdateLocalization.text(ru: "Макс. качество", en: "Maximum quality")
        case .balanced: UpdateLocalization.text(ru: "Сбалансировано", en: "Balanced")
        case .economy: UpdateLocalization.text(ru: "Экономия", en: "Economy")
        }
    }

    var details: String {
        switch self {
        case .automatic:
            UpdateLocalization.text(ru: "Без принудительного сетевого профиля — поведение совместимо с предыдущими версиями.", en: "No forced network profile; behavior remains compatible with earlier versions.")
        case .high:
            UpdateLocalization.text(ru: "Профиль LAN для быстрой стабильной сети: максимум визуальных эффектов.", en: "LAN profile for a fast, stable network with maximum visual effects.")
        case .balanced:
            UpdateLocalization.text(ru: "Профиль быстрого интернета: баланс качества изображения, отклика и трафика.", en: "Fast-internet profile balancing image quality, responsiveness, and traffic.")
        case .economy:
            UpdateLocalization.text(ru: "Профиль медленного интернета: меньше визуальных эффектов и сетевого трафика.", en: "Slow-internet profile with fewer visual effects and less network traffic.")
        }
    }

    var freeRDPArgument: String? {
        switch self {
        case .automatic: nil
        case .high: "/network:lan"
        case .balanced: "/network:broadband-high"
        case .economy: "/network:broadband-low"
        }
    }
}

enum CertificatePolicy: String, Codable, CaseIterable, Identifiable {
    case trustOnFirstUse
    case strict
    case ignore

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trustOnFirstUse: UpdateLocalization.text(ru: "Доверять при первом подключении", en: "Trust on first use")
        case .strict: UpdateLocalization.text(ru: "Только доверенный сертификат", en: "Trusted certificate only")
        case .ignore: UpdateLocalization.text(ru: "Не проверять сертификат", en: "Do not verify certificate")
        }
    }
}

enum ConnectionType: String, Codable, CaseIterable, Identifiable, Sendable {
    case rdp
    case ssh
    case telnet
    case serial

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rdp: "RDP"
        case .ssh: "SSH"
        case .telnet: "Telnet"
        case .serial: "Serial"
        }
    }

    var systemImage: String {
        switch self {
        case .rdp: "desktopcomputer"
        case .ssh: "terminal"
        case .telnet: "network"
        case .serial: "cable.connector"
        }
    }
}

enum SSHTerminalProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case ssh
    case mosh

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ssh: "SSH"
        case .mosh: "Mosh"
        }
    }

    var systemImage: String {
        switch self {
        case .ssh: "terminal"
        case .mosh: "antenna.radiowaves.left.and.right"
        }
    }
}


enum SSHAuthenticationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case password
    case key
    case touchIDKey
    case agent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: UpdateLocalization.text(ru: "Автоматически", en: "Automatic")
        case .password: UpdateLocalization.text(ru: "Пароль", en: "Password")
        case .key: UpdateLocalization.text(ru: "SSH-ключ", en: "SSH key")
        case .touchIDKey: "Touch ID Key"
        case .agent: "ssh-agent / ~/.ssh/config"
        }
    }

    var systemImage: String {
        switch self {
        case .automatic: "wand.and.stars"
        case .password: "ellipsis.rectangle.fill"
        case .key: "key.horizontal.fill"
        case .touchIDKey: "touchid"
        case .agent: "terminal.fill"
        }
    }
}

enum SSHProxyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case http
    case socks5

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: UpdateLocalization.text(ru: "Без прокси", en: "No proxy")
        case .http: "HTTP CONNECT"
        case .socks5: "SOCKS5"
        }
    }
}

enum SSHHostKeyPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case acceptNew
    case strict

    var id: String { rawValue }

    var title: String {
        switch self {
        case .acceptNew: UpdateLocalization.text(ru: "Принимать только новые ключи", en: "Accept new keys only")
        case .strict: UpdateLocalization.text(ru: "Только уже известные ключи", en: "Known keys only")
        }
    }

    var openSSHValue: String {
        switch self {
        case .acceptNew: "accept-new"
        case .strict: "yes"
        }
    }
}

enum PortForwardKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case local
    case remote
    case dynamic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: UpdateLocalization.text(ru: "Локальный", en: "Local")
        case .remote: UpdateLocalization.text(ru: "Удалённый", en: "Remote")
        case .dynamic: "SOCKS"
        }
    }

    var systemImage: String {
        switch self {
        case .local: "arrow.right"
        case .remote: "arrow.left"
        case .dynamic: "point.3.connected.trianglepath.dotted"
        }
    }
}

struct PortForwardRule: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var kind: PortForwardKind
    var bindAddress: String
    var sourcePort: Int
    var destinationHost: String
    var destinationPort: Int

    var displayName: String {
        name
    }

    init(kind: PortForwardKind = .local) {
        self.kind = kind
        switch kind {
        case .local:
            name = "Локальный туннель"
            bindAddress = "127.0.0.1"
            sourcePort = 8080
            destinationHost = "127.0.0.1"
            destinationPort = 80
        case .remote:
            name = "Удалённый туннель"
            bindAddress = "127.0.0.1"
            sourcePort = 8080
            destinationHost = "127.0.0.1"
            destinationPort = 80
        case .dynamic:
            name = "SOCKS-прокси"
            bindAddress = "127.0.0.1"
            sourcePort = 1080
            destinationHost = ""
            destinationPort = 0
        }
    }
}

struct IndependentPortForward: Codable, Equatable, Identifiable {
    var id: UUID
    var connection: TerminalTabConnection
    var rule: PortForwardRule

    init(
        id: UUID = UUID(),
        connection: TerminalTabConnection,
        kind: PortForwardKind = .local
    ) {
        self.id = id
        self.connection = connection
        rule = PortForwardRule(kind: kind)
        rule.id = id
    }
}

struct SSHKeyRecord: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var privateKeyPath: String
    var publicKeyPath: String?
    var fingerprint: String
    var algorithm: String
    var createdAt = Date()
}

enum ProfileSortMode: String, CaseIterable, Identifiable {
    case manual
    case favoritesAndName
    case name
    case host
    case recent

    var id: String { rawValue }

    var title: String {
        UpdateLocalization.key("hosts.sort.\(rawValue)")
    }
}

enum ProfileCollectionDisplayMode: String, CaseIterable, Identifiable {
    case list
    case grid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .list: UpdateLocalization.text(ru: "Список", en: "List")
        case .grid: UpdateLocalization.text(ru: "Плитка", en: "Grid")
        }
    }

    var systemImage: String {
        switch self {
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        }
    }
}

struct ProfileGroupSection: Identifiable {
    enum ID: Hashable {
        case ungrouped
        case named(String)
    }

    let id: ID
    let name: String
    let profiles: [ConnectionProfile]

    init(id: ID, name: String, profiles: [ConnectionProfile]) {
        self.id = id
        self.name = name
        self.profiles = profiles
    }

    init(name: String, profiles: [ConnectionProfile]) {
        self.init(id: name.isEmpty ? .ungrouped : .named(name), name: name, profiles: profiles)
    }
}

enum RDPWindowMode: String, Codable, CaseIterable, Identifiable {
    case fullScreen
    case dynamicWindow
    case fixedWindow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullScreen: UpdateLocalization.text(ru: "Полный экран", en: "Full screen")
        case .dynamicWindow: UpdateLocalization.text(ru: "Окно · менять разрешение", en: "Window · resize resolution")
        case .fixedWindow: UpdateLocalization.text(ru: "Окно · фиксированный размер", en: "Window · fixed size")
        }
    }
}

enum RDPRemappableKey: String, Codable, CaseIterable, Identifiable {
    case leftCommand
    case rightCommand
    case leftOption
    case rightOption
    case capsLock
    case escape
    case leftControl
    case rightControl
    case leftWindows
    case rightWindows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftCommand: UpdateLocalization.text(ru: "Левый Command", en: "Left Command")
        case .rightCommand: UpdateLocalization.text(ru: "Правый Command", en: "Right Command")
        case .leftOption: UpdateLocalization.text(ru: "Левый Option", en: "Left Option")
        case .rightOption: UpdateLocalization.text(ru: "Правый Option", en: "Right Option")
        case .capsLock: "Caps Lock"
        case .escape: "Escape"
        case .leftControl: UpdateLocalization.text(ru: "Левый Control", en: "Left Control")
        case .rightControl: UpdateLocalization.text(ru: "Правый Control", en: "Right Control")
        case .leftWindows: UpdateLocalization.text(ru: "Левая Windows", en: "Left Windows")
        case .rightWindows: UpdateLocalization.text(ru: "Правая Windows", en: "Right Windows")
        }
    }

    var rdpScancode: String {
        switch self {
        case .leftCommand, .leftWindows: "0x15b"
        case .rightCommand, .rightWindows: "0x15c"
        case .leftOption: "0x38"
        case .rightOption: "0x138"
        case .capsLock: "0x3a"
        case .escape: "0x01"
        case .leftControl: "0x1d"
        case .rightControl: "0x11d"
        }
    }
}

struct RDPKeyMapping: Codable, Equatable, Identifiable {
    var id = UUID()
    var source: RDPRemappableKey
    var target: RDPRemappableKey
    var isEnabled = true
}

struct ConnectionProfile: Codable, Equatable, Identifiable {
    var id: UUID
    var connectionType: ConnectionType
    var friendlyName: String
    var group: String
    var sortIndex: Int
    var folderOrderPath: [Int]
    var tags: [String]
    var profileDescription: String
    var detectedOperatingSystem: String
    var detectedOperatingSystemID: String
    var detectedOperatingSystemLike: String
    var operatingSystemDetectedAt: Date?
    var host: String
    var username: String
    var sshPort: Int
    var sshTerminalProtocol: SSHTerminalProtocol
    var moshUDPPort: Int
    var moshServerPath: String
    var serialDevicePath: String
    var serialBaudRate: Int
    var serialDataBits: Int
    var serialParity: SerialParity
    var serialStopBits: Int
    var serialFlowControl: SerialFlowControl
    var sshAuthenticationMode: SSHAuthenticationMode
    var sshIdentityID: UUID?
    var sshProxyMode: SSHProxyMode
    var sshProxyHost: String
    var sshProxyPort: Int
    var sshProxyUsername: String
    var sshJumpHostProfileID: UUID?
    var sshHostKeyPolicy: SSHHostKeyPolicy
    var sshInitialDirectory: String
    var sshCompression: Bool
    var sshKeepAliveSeconds: Int
    var sshAgentForwarding: Bool
    var sshStartupSnippetID: UUID?
    var sshStartupSnippetMode: TerminalStartupSnippetMode
    var sshStartupSnippetAfterReconnect: Bool
    var terminalVariables: [TerminalVariable]
    var sshGroupInheritance: SSHGroupInheritance
    var portForwards: [PortForwardRule]
    var gatewayHost: String
    var gatewayUsername: String
    var isFavorite: Bool
    var selectedDisplayIDs: Set<String>
    var primaryDisplayID: String?
    var displayLayoutMode: DisplayLayoutMode
    var virtualDisplayOrigins: [String: VirtualDisplayPosition]
    var windowsScale: WindowsScale
    var rdpQuality: RDPQualityPreset
    var audioMode: AudioMode
    var clipboardMode: ClipboardMode
    var mapCommandToControl: Bool
    var mapOptionToWindows: Bool
    var mapRightCommandToWindows: Bool
    var fnSwitchesWindowsLanguage: Bool
    var customKeyMappings: [RDPKeyMapping]
    var redirectMicrophone: Bool
    var redirectCamera: Bool
    var cameraSelectionMode: CameraSelectionMode
    var cameraDeviceID: String?
    var cameraDeviceName: String?
    var cameraQuality: CameraQualityPreset
    var redirectPrinters: Bool
    var redirectedFolders: [String]
    var autoReconnect: Bool
    var reconnectAfterWake: Bool
    var adminSession: Bool
    var startFullScreen: Bool
    var rdpWindowMode: RDPWindowMode
    var windowWidth: Int
    var windowHeight: Int
    var certificatePolicy: CertificatePolicy
    var createdAt: Date
    var lastConnectedAt: Date?

    init(connectionType: ConnectionType = .rdp) {
        id = UUID()
        self.connectionType = connectionType
        switch connectionType {
        case .rdp:
            friendlyName = UpdateLocalization.text(ru: "Новое подключение", en: "New Connection")
        case .ssh:
            friendlyName = UpdateLocalization.text(ru: "Новое SSH-подключение", en: "New SSH Connection")
        case .telnet:
            friendlyName = UpdateLocalization.text(ru: "Новое Telnet-подключение", en: "New Telnet Connection")
        case .serial:
            friendlyName = UpdateLocalization.text(ru: "Новое Serial-подключение", en: "New Serial Connection")
        }
        group = ""
        sortIndex = 0
        folderOrderPath = []
        tags = []
        profileDescription = ""
        detectedOperatingSystem = ""
        detectedOperatingSystemID = ""
        detectedOperatingSystemLike = ""
        operatingSystemDetectedAt = nil
        host = ""
        username = ""
        sshPort = connectionType == .telnet ? 23 : 22
        sshTerminalProtocol = .ssh
        moshUDPPort = 0
        moshServerPath = ""
        serialDevicePath = ""
        serialBaudRate = 9_600
        serialDataBits = 8
        serialParity = .none
        serialStopBits = 1
        serialFlowControl = .none
        sshAuthenticationMode = .automatic
        sshIdentityID = nil
        sshProxyMode = .none
        sshProxyHost = ""
        sshProxyPort = 1080
        sshProxyUsername = ""
        sshJumpHostProfileID = nil
        sshHostKeyPolicy = .acceptNew
        sshInitialDirectory = "."
        sshCompression = false
        sshKeepAliveSeconds = 30
        sshAgentForwarding = false
        sshStartupSnippetID = nil
        sshStartupSnippetMode = .disabled
        sshStartupSnippetAfterReconnect = false
        terminalVariables = []
        sshGroupInheritance = SSHGroupInheritance()
        portForwards = []
        gatewayHost = ""
        gatewayUsername = ""
        isFavorite = false
        selectedDisplayIDs = []
        primaryDisplayID = nil
        displayLayoutMode = .automatic
        virtualDisplayOrigins = [:]
        windowsScale = .percent100
        rdpQuality = .automatic
        audioMode = .local
        clipboardMode = .bidirectional
        mapCommandToControl = true
        mapOptionToWindows = false
        mapRightCommandToWindows = true
        fnSwitchesWindowsLanguage = true
        customKeyMappings = []
        redirectMicrophone = false
        redirectCamera = false
        cameraSelectionMode = .builtIn
        cameraDeviceID = nil
        cameraDeviceName = nil
        cameraQuality = .balanced
        redirectPrinters = false
        redirectedFolders = []
        autoReconnect = true
        reconnectAfterWake = false
        adminSession = false
        startFullScreen = true
        rdpWindowMode = .fullScreen
        windowWidth = 1440
        windowHeight = 900
        certificatePolicy = .trustOnFirstUse
        createdAt = Date()
        lastConnectedAt = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, connectionType, friendlyName, group, sortIndex, folderOrderPath, tags, profileDescription
        case detectedOperatingSystem, detectedOperatingSystemID
        case detectedOperatingSystemLike, operatingSystemDetectedAt
        case host, username
        case sshPort, sshTerminalProtocol, moshUDPPort, moshServerPath
        case serialDevicePath, serialBaudRate, serialDataBits
        case serialParity, serialStopBits, serialFlowControl
        case sshAuthenticationMode, sshIdentityID, sshProxyMode, sshProxyHost, sshProxyPort, sshProxyUsername, sshJumpHostProfileID, sshHostKeyPolicy, sshInitialDirectory
        case sshCompression, sshKeepAliveSeconds, sshAgentForwarding
        case sshStartupSnippetID, sshStartupSnippetMode, sshStartupSnippetAfterReconnect
        case terminalVariables, sshGroupInheritance, portForwards
        case gatewayHost, gatewayUsername
        case isFavorite, selectedDisplayIDs, primaryDisplayID
        case displayLayoutMode, virtualDisplayOrigins, windowsScale, rdpQuality
        case audioMode, clipboardMode, redirectClipboard, mapCommandToControl
        case mapOptionToWindows, mapRightCommandToWindows
        case fnSwitchesWindowsLanguage, customKeyMappings
        case redirectMicrophone, redirectCamera
        case cameraSelectionMode, cameraDeviceID, cameraDeviceName, cameraQuality
        case redirectPrinters, redirectedFolders
        case autoReconnect, reconnectAfterWake, adminSession, startFullScreen
        case rdpWindowMode, windowWidth, windowHeight
        case certificatePolicy, createdAt, lastConnectedAt
    }

    init(from decoder: Decoder) throws {
        let defaults = ConnectionProfile()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? defaults.id
        connectionType = try container.decodeIfPresent(ConnectionType.self, forKey: .connectionType)
            ?? defaults.connectionType
        friendlyName = try container.decodeIfPresent(String.self, forKey: .friendlyName)
            ?? defaults.friendlyName
        group = try container.decodeIfPresent(String.self, forKey: .group) ?? defaults.group
        sortIndex = try container.decodeIfPresent(Int.self, forKey: .sortIndex)
            ?? defaults.sortIndex
        folderOrderPath = try container.decodeIfPresent([Int].self, forKey: .folderOrderPath)
            ?? defaults.folderOrderPath
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? defaults.tags
        profileDescription = try container.decodeIfPresent(
            String.self,
            forKey: .profileDescription
        ) ?? defaults.profileDescription
        detectedOperatingSystem = try container.decodeIfPresent(
            String.self,
            forKey: .detectedOperatingSystem
        ) ?? defaults.detectedOperatingSystem
        detectedOperatingSystemID = try container.decodeIfPresent(
            String.self,
            forKey: .detectedOperatingSystemID
        ) ?? defaults.detectedOperatingSystemID
        detectedOperatingSystemLike = try container.decodeIfPresent(
            String.self,
            forKey: .detectedOperatingSystemLike
        ) ?? defaults.detectedOperatingSystemLike
        operatingSystemDetectedAt = try container.decodeIfPresent(
            Date.self,
            forKey: .operatingSystemDetectedAt
        )
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? defaults.host
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? defaults.username
        sshPort = try container.decodeIfPresent(Int.self, forKey: .sshPort) ?? defaults.sshPort
        sshTerminalProtocol = try container.decodeIfPresent(
            SSHTerminalProtocol.self,
            forKey: .sshTerminalProtocol
        ) ?? defaults.sshTerminalProtocol
        moshUDPPort = try container.decodeIfPresent(Int.self, forKey: .moshUDPPort)
            ?? defaults.moshUDPPort
        moshServerPath = try container.decodeIfPresent(String.self, forKey: .moshServerPath)
            ?? defaults.moshServerPath
        serialDevicePath = try container.decodeIfPresent(String.self, forKey: .serialDevicePath)
            ?? defaults.serialDevicePath
        serialBaudRate = try container.decodeIfPresent(Int.self, forKey: .serialBaudRate)
            ?? defaults.serialBaudRate
        serialDataBits = try container.decodeIfPresent(Int.self, forKey: .serialDataBits)
            ?? defaults.serialDataBits
        serialParity = try container.decodeIfPresent(SerialParity.self, forKey: .serialParity)
            ?? defaults.serialParity
        serialStopBits = try container.decodeIfPresent(Int.self, forKey: .serialStopBits)
            ?? defaults.serialStopBits
        serialFlowControl = try container.decodeIfPresent(SerialFlowControl.self, forKey: .serialFlowControl)
            ?? defaults.serialFlowControl
        sshAuthenticationMode = try container.decodeIfPresent(SSHAuthenticationMode.self, forKey: .sshAuthenticationMode) ?? defaults.sshAuthenticationMode
        sshIdentityID = try container.decodeIfPresent(UUID.self, forKey: .sshIdentityID)
        sshProxyMode = try container.decodeIfPresent(SSHProxyMode.self, forKey: .sshProxyMode) ?? defaults.sshProxyMode
        sshProxyHost = try container.decodeIfPresent(String.self, forKey: .sshProxyHost) ?? defaults.sshProxyHost
        sshProxyPort = try container.decodeIfPresent(Int.self, forKey: .sshProxyPort) ?? defaults.sshProxyPort
        sshProxyUsername = try container.decodeIfPresent(String.self, forKey: .sshProxyUsername) ?? defaults.sshProxyUsername
        sshJumpHostProfileID = try container.decodeIfPresent(UUID.self, forKey: .sshJumpHostProfileID)
        sshHostKeyPolicy = try container.decodeIfPresent(
            SSHHostKeyPolicy.self,
            forKey: .sshHostKeyPolicy
        ) ?? defaults.sshHostKeyPolicy
        sshInitialDirectory = try container.decodeIfPresent(
            String.self,
            forKey: .sshInitialDirectory
        ) ?? defaults.sshInitialDirectory
        sshCompression = try container.decodeIfPresent(Bool.self, forKey: .sshCompression)
            ?? defaults.sshCompression
        sshKeepAliveSeconds = try container.decodeIfPresent(
            Int.self,
            forKey: .sshKeepAliveSeconds
        ) ?? defaults.sshKeepAliveSeconds
        sshAgentForwarding = try container.decodeIfPresent(
            Bool.self,
            forKey: .sshAgentForwarding
        ) ?? defaults.sshAgentForwarding
        sshStartupSnippetID = try container.decodeIfPresent(UUID.self, forKey: .sshStartupSnippetID)
        sshStartupSnippetMode = try container.decodeIfPresent(
            TerminalStartupSnippetMode.self,
            forKey: .sshStartupSnippetMode
        ) ?? defaults.sshStartupSnippetMode
        sshStartupSnippetAfterReconnect = try container.decodeIfPresent(
            Bool.self,
            forKey: .sshStartupSnippetAfterReconnect
        ) ?? defaults.sshStartupSnippetAfterReconnect
        terminalVariables = try container.decodeIfPresent(
            [TerminalVariable].self,
            forKey: .terminalVariables
        ) ?? defaults.terminalVariables
        sshGroupInheritance = try container.decodeIfPresent(
            SSHGroupInheritance.self,
            forKey: .sshGroupInheritance
        ) ?? defaults.sshGroupInheritance
        portForwards = try container.decodeIfPresent(
            [PortForwardRule].self,
            forKey: .portForwards
        ) ?? defaults.portForwards
        gatewayHost = try container.decodeIfPresent(String.self, forKey: .gatewayHost)
            ?? defaults.gatewayHost
        gatewayUsername = try container.decodeIfPresent(String.self, forKey: .gatewayUsername)
            ?? defaults.gatewayUsername
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite)
            ?? defaults.isFavorite
        selectedDisplayIDs = try container.decodeIfPresent(Set<String>.self, forKey: .selectedDisplayIDs)
            ?? defaults.selectedDisplayIDs
        primaryDisplayID = try container.decodeIfPresent(String.self, forKey: .primaryDisplayID)
        displayLayoutMode = try container.decodeIfPresent(DisplayLayoutMode.self, forKey: .displayLayoutMode)
            ?? defaults.displayLayoutMode
        virtualDisplayOrigins = try container.decodeIfPresent(
            [String: VirtualDisplayPosition].self,
            forKey: .virtualDisplayOrigins
        ) ?? defaults.virtualDisplayOrigins
        windowsScale = try container.decodeIfPresent(WindowsScale.self, forKey: .windowsScale)
            ?? defaults.windowsScale
        rdpQuality = try container.decodeIfPresent(RDPQualityPreset.self, forKey: .rdpQuality)
            ?? defaults.rdpQuality
        audioMode = try container.decodeIfPresent(AudioMode.self, forKey: .audioMode)
            ?? defaults.audioMode
        if let clipboard = try container.decodeIfPresent(ClipboardMode.self, forKey: .clipboardMode) {
            clipboardMode = clipboard
        } else if let legacy = try container.decodeIfPresent(Bool.self, forKey: .redirectClipboard) {
            clipboardMode = legacy ? .bidirectional : .disabled
        } else {
            clipboardMode = defaults.clipboardMode
        }
        mapCommandToControl = try container.decodeIfPresent(
            Bool.self,
            forKey: .mapCommandToControl
        ) ?? defaults.mapCommandToControl
        mapOptionToWindows = try container.decodeIfPresent(
            Bool.self,
            forKey: .mapOptionToWindows
        ) ?? defaults.mapOptionToWindows
        mapRightCommandToWindows = try container.decodeIfPresent(
            Bool.self,
            forKey: .mapRightCommandToWindows
        ) ?? defaults.mapRightCommandToWindows
        fnSwitchesWindowsLanguage = try container.decodeIfPresent(
            Bool.self,
            forKey: .fnSwitchesWindowsLanguage
        ) ?? defaults.fnSwitchesWindowsLanguage
        customKeyMappings = try container.decodeIfPresent(
            [RDPKeyMapping].self,
            forKey: .customKeyMappings
        ) ?? defaults.customKeyMappings
        redirectMicrophone = try container.decodeIfPresent(Bool.self, forKey: .redirectMicrophone)
            ?? defaults.redirectMicrophone
        redirectCamera = try container.decodeIfPresent(Bool.self, forKey: .redirectCamera)
            ?? defaults.redirectCamera
        cameraSelectionMode = try container.decodeIfPresent(
            CameraSelectionMode.self,
            forKey: .cameraSelectionMode
        ) ?? defaults.cameraSelectionMode
        cameraDeviceID = try container.decodeIfPresent(String.self, forKey: .cameraDeviceID)
        cameraDeviceName = try container.decodeIfPresent(String.self, forKey: .cameraDeviceName)
        cameraQuality = try container.decodeIfPresent(
            CameraQualityPreset.self,
            forKey: .cameraQuality
        ) ?? defaults.cameraQuality
        redirectPrinters = try container.decodeIfPresent(Bool.self, forKey: .redirectPrinters)
            ?? defaults.redirectPrinters
        redirectedFolders = try container.decodeIfPresent([String].self, forKey: .redirectedFolders)
            ?? defaults.redirectedFolders
        autoReconnect = try container.decodeIfPresent(Bool.self, forKey: .autoReconnect)
            ?? defaults.autoReconnect
        reconnectAfterWake = try container.decodeIfPresent(Bool.self, forKey: .reconnectAfterWake)
            ?? defaults.reconnectAfterWake
        adminSession = try container.decodeIfPresent(Bool.self, forKey: .adminSession)
            ?? defaults.adminSession
        startFullScreen = try container.decodeIfPresent(Bool.self, forKey: .startFullScreen)
            ?? defaults.startFullScreen
        rdpWindowMode = try container.decodeIfPresent(RDPWindowMode.self, forKey: .rdpWindowMode)
            ?? (startFullScreen ? .fullScreen : .fixedWindow)
        windowWidth = max(640, try container.decodeIfPresent(Int.self, forKey: .windowWidth)
            ?? defaults.windowWidth)
        windowHeight = max(480, try container.decodeIfPresent(Int.self, forKey: .windowHeight)
            ?? defaults.windowHeight)
        certificatePolicy = try container.decodeIfPresent(CertificatePolicy.self, forKey: .certificatePolicy)
            ?? defaults.certificatePolicy
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? defaults.createdAt
        lastConnectedAt = try container.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(connectionType, forKey: .connectionType)
        try container.encode(friendlyName, forKey: .friendlyName)
        try container.encode(group, forKey: .group)
        try container.encode(sortIndex, forKey: .sortIndex)
        try container.encode(folderOrderPath, forKey: .folderOrderPath)
        try container.encode(tags, forKey: .tags)
        try container.encode(profileDescription, forKey: .profileDescription)
        try container.encode(detectedOperatingSystem, forKey: .detectedOperatingSystem)
        try container.encode(detectedOperatingSystemID, forKey: .detectedOperatingSystemID)
        try container.encode(detectedOperatingSystemLike, forKey: .detectedOperatingSystemLike)
        try container.encodeIfPresent(operatingSystemDetectedAt, forKey: .operatingSystemDetectedAt)
        try container.encode(host, forKey: .host)
        try container.encode(username, forKey: .username)
        try container.encode(sshPort, forKey: .sshPort)
        try container.encode(sshTerminalProtocol, forKey: .sshTerminalProtocol)
        try container.encode(moshUDPPort, forKey: .moshUDPPort)
        try container.encode(moshServerPath, forKey: .moshServerPath)
        try container.encode(serialDevicePath, forKey: .serialDevicePath)
        try container.encode(serialBaudRate, forKey: .serialBaudRate)
        try container.encode(serialDataBits, forKey: .serialDataBits)
        try container.encode(serialParity, forKey: .serialParity)
        try container.encode(serialStopBits, forKey: .serialStopBits)
        try container.encode(serialFlowControl, forKey: .serialFlowControl)
        try container.encode(sshAuthenticationMode, forKey: .sshAuthenticationMode)
        try container.encodeIfPresent(sshIdentityID, forKey: .sshIdentityID)
        try container.encode(sshProxyMode, forKey: .sshProxyMode)
        try container.encode(sshProxyHost, forKey: .sshProxyHost)
        try container.encode(sshProxyPort, forKey: .sshProxyPort)
        try container.encode(sshProxyUsername, forKey: .sshProxyUsername)
        try container.encodeIfPresent(sshJumpHostProfileID, forKey: .sshJumpHostProfileID)
        try container.encode(sshHostKeyPolicy, forKey: .sshHostKeyPolicy)
        try container.encode(sshInitialDirectory, forKey: .sshInitialDirectory)
        try container.encode(sshCompression, forKey: .sshCompression)
        try container.encode(sshKeepAliveSeconds, forKey: .sshKeepAliveSeconds)
        try container.encode(sshAgentForwarding, forKey: .sshAgentForwarding)
        try container.encodeIfPresent(sshStartupSnippetID, forKey: .sshStartupSnippetID)
        try container.encode(sshStartupSnippetMode, forKey: .sshStartupSnippetMode)
        try container.encode(sshStartupSnippetAfterReconnect, forKey: .sshStartupSnippetAfterReconnect)
        try container.encode(terminalVariables, forKey: .terminalVariables)
        try container.encode(sshGroupInheritance, forKey: .sshGroupInheritance)
        try container.encode(portForwards, forKey: .portForwards)
        try container.encode(gatewayHost, forKey: .gatewayHost)
        try container.encode(gatewayUsername, forKey: .gatewayUsername)
        try container.encode(isFavorite, forKey: .isFavorite)
        try container.encode(selectedDisplayIDs, forKey: .selectedDisplayIDs)
        try container.encodeIfPresent(primaryDisplayID, forKey: .primaryDisplayID)
        try container.encode(displayLayoutMode, forKey: .displayLayoutMode)
        try container.encode(virtualDisplayOrigins, forKey: .virtualDisplayOrigins)
        try container.encode(windowsScale, forKey: .windowsScale)
        try container.encode(rdpQuality, forKey: .rdpQuality)
        try container.encode(audioMode, forKey: .audioMode)
        try container.encode(clipboardMode, forKey: .clipboardMode)
        try container.encode(mapCommandToControl, forKey: .mapCommandToControl)
        try container.encode(mapOptionToWindows, forKey: .mapOptionToWindows)
        try container.encode(mapRightCommandToWindows, forKey: .mapRightCommandToWindows)
        try container.encode(fnSwitchesWindowsLanguage, forKey: .fnSwitchesWindowsLanguage)
        try container.encode(customKeyMappings, forKey: .customKeyMappings)
        try container.encode(redirectMicrophone, forKey: .redirectMicrophone)
        try container.encode(redirectCamera, forKey: .redirectCamera)
        try container.encode(cameraSelectionMode, forKey: .cameraSelectionMode)
        try container.encodeIfPresent(cameraDeviceID, forKey: .cameraDeviceID)
        try container.encodeIfPresent(cameraDeviceName, forKey: .cameraDeviceName)
        try container.encode(cameraQuality, forKey: .cameraQuality)
        try container.encode(redirectPrinters, forKey: .redirectPrinters)
        try container.encode(redirectedFolders, forKey: .redirectedFolders)
        try container.encode(autoReconnect, forKey: .autoReconnect)
        try container.encode(reconnectAfterWake, forKey: .reconnectAfterWake)
        try container.encode(adminSession, forKey: .adminSession)
        try container.encode(startFullScreen, forKey: .startFullScreen)
        try container.encode(rdpWindowMode, forKey: .rdpWindowMode)
        try container.encode(windowWidth, forKey: .windowWidth)
        try container.encode(windowHeight, forKey: .windowHeight)
        try container.encode(certificatePolicy, forKey: .certificatePolicy)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(lastConnectedAt, forKey: .lastConnectedAt)
    }
}

/// Builds a temporary profile containing only displays that can actually be
/// used for the current launch. Disconnected display UUIDs remain stored in
/// the original profile so that a multi-monitor layout can be restored later.
///
/// When macOS currently exposes exactly one display, that display is used as a
/// safe fallback even if the saved profile only contains UUIDs of monitors that
/// are presently disconnected. With a single physical display there is no
/// ambiguity about the intended launch target.
enum DisplaySelectionResolver {
    static func runtimeProfile(
        from profile: ConnectionProfile,
        displays: [DisplayDescriptor]
    ) -> ConnectionProfile? {
        guard !displays.isEmpty else { return nil }

        let availableIDs = Set(displays.map(\.id))
        var selectedIDs = profile.selectedDisplayIDs.intersection(availableIDs)
        if selectedIDs.isEmpty, displays.count == 1, let onlyDisplay = displays.first {
            selectedIDs = [onlyDisplay.id]
        }
        guard !selectedIDs.isEmpty else { return nil }

        var resolved = profile
        resolved.selectedDisplayIDs = selectedIDs
        resolved.virtualDisplayOrigins = profile.virtualDisplayOrigins.filter {
            selectedIDs.contains($0.key)
        }

        if let primary = profile.primaryDisplayID, selectedIDs.contains(primary) {
            resolved.primaryDisplayID = primary
        } else {
            resolved.primaryDisplayID = displays.first(where: {
                selectedIDs.contains($0.id) && $0.isSystemMain
            })?.id ?? displays.first(where: { selectedIDs.contains($0.id) })?.id
        }

        // A custom topology cannot add value for one display and stale custom
        // coordinates have caused avoidable startup failures in older profiles.
        if selectedIDs.count == 1 {
            resolved.displayLayoutMode = .automatic
            resolved.virtualDisplayOrigins = [:]
        }
        return resolved
    }
}

/// During an app-managed reconnect, preserve the virtual order that existed
/// before macOS renumbered/repositioned physical displays. The saved profile
/// remains automatic; only the temporary runtime profile becomes custom.
enum RDPMonitorReconnectTopology {
    static func applyingStableAutomaticOrigins(
        to runtimeProfile: ConnectionProfile,
        savedProfile: ConnectionProfile,
        stableOrigins: [String: VirtualDisplayPosition]?
    ) -> ConnectionProfile {
        guard savedProfile.displayLayoutMode == .automatic,
              runtimeProfile.selectedDisplayIDs.count > 1,
              let stableOrigins,
              !stableOrigins.isEmpty
        else { return runtimeProfile }

        let filtered = stableOrigins.filter {
            runtimeProfile.selectedDisplayIDs.contains($0.key)
        }
        guard filtered.count == runtimeProfile.selectedDisplayIDs.count else {
            return runtimeProfile
        }

        var resolved = runtimeProfile
        resolved.displayLayoutMode = .custom
        resolved.virtualDisplayOrigins = filtered
        return resolved
    }
}

struct LegacyConnectionProfile: Codable {
    var host = ""
    var username = ""
    var selectedDisplayIDs: Set<String> = []
    var primaryDisplayID: String?
}

struct SDLMonitor: Equatable {
    let id: Int
    let name: String
    let width: Int
    let height: Int
    let x: Int
    let y: Int
    let isSystemPrimary: Bool
}

struct SDLDisplayMapping: Equatable {
    let displayID: String
    let monitor: SDLMonitor
}

struct SDLMonitorPlacement: Equatable {
    let monitorID: Int
    let x: Int
    let y: Int
    let isPrimary: Bool

    var environmentEntry: String {
        "\(monitorID):\(x):\(y):\(isPrimary ? 1 : 0)"
    }
}

enum SDLTopologyMapper {
    static func compact(
        mappings: [SDLDisplayMapping],
        primaryDisplayID: String?
    ) -> [SDLMonitorPlacement] {
        arrange(
            mappings: mappings,
            primaryDisplayID: primaryDisplayID,
            mode: .automatic,
            customOrigins: [:]
        )
    }

    static func arrange(
        mappings: [SDLDisplayMapping],
        primaryDisplayID: String?,
        mode: DisplayLayoutMode,
        customOrigins: [String: VirtualDisplayPosition]
    ) -> [SDLMonitorPlacement] {
        let sorted = mappings.sorted {
            if $0.monitor.x == $1.monitor.x { return $0.monitor.y < $1.monitor.y }
            return $0.monitor.x < $1.monitor.x
        }
        guard !sorted.isEmpty else { return [] }

        let effectivePrimary = sorted.contains(where: { $0.displayID == primaryDisplayID })
            ? primaryDisplayID
            : sorted.first?.displayID
        guard let effectivePrimary,
              let primaryIndex = sorted.firstIndex(where: { $0.displayID == effectivePrimary })
        else { return [] }

        var origins: [String: VirtualDisplayPosition] = [:]
        var leftX = 0
        if primaryIndex > 0 {
            for index in stride(from: primaryIndex - 1, through: 0, by: -1) {
                leftX -= sorted[index].monitor.width
                origins[sorted[index].displayID] = VirtualDisplayPosition(x: leftX, y: 0)
            }
        }
        origins[effectivePrimary] = VirtualDisplayPosition(x: 0, y: 0)
        var rightX = sorted[primaryIndex].monitor.width
        if primaryIndex + 1 < sorted.count {
            for index in (primaryIndex + 1)..<sorted.count {
                origins[sorted[index].displayID] = VirtualDisplayPosition(x: rightX, y: 0)
                rightX += sorted[index].monitor.width
            }
        }

        if mode == .custom {
            for mapping in sorted {
                if let custom = customOrigins[mapping.displayID] {
                    origins[mapping.displayID] = custom
                }
            }
            if let primary = origins[effectivePrimary] {
                origins = origins.mapValues {
                    VirtualDisplayPosition(x: $0.x - primary.x, y: $0.y - primary.y)
                }
            }

            // FreeRDP rejects a multimon topology when selected monitors have
            // even a tiny gap. The editor historically snapped coordinates to
            // a 20-point grid, so a 2056-wide Retina display could be stored at
            // x=-2060 and leave a four-pixel hole before the primary at x=0.
            // Preserve the user's perpendicular offset, but snap the nearest
            // monitor edge so every custom layout is connected at runtime.
            origins = connectedCustomOrigins(
                origins,
                mappings: sorted,
                primaryDisplayID: effectivePrimary
            )
        }

        let physicalOrder = sorted.map { mapping in
            let origin = origins[mapping.displayID] ?? VirtualDisplayPosition(x: 0, y: 0)
            return SDLMonitorPlacement(
                monitorID: mapping.monitor.id,
                x: origin.x,
                y: origin.y,
                isPrimary: mapping.displayID == effectivePrimary
            )
        }
        let primary = physicalOrder.first(where: { $0.isPrimary }) ?? physicalOrder[0]
        let remaining = physicalOrder.filter { !$0.isPrimary }.sorted {
            if $0.y == $1.y { return $0.x < $1.x }
            return $0.y < $1.y
        }
        return [primary] + remaining
    }

    private static func connectedCustomOrigins(
        _ origins: [String: VirtualDisplayPosition],
        mappings: [SDLDisplayMapping],
        primaryDisplayID: String
    ) -> [String: VirtualDisplayPosition] {
        guard mappings.count > 1 else { return origins }

        let mappingByID = Dictionary(
            uniqueKeysWithValues: mappings.map { ($0.displayID, $0) }
        )
        guard mappingByID[primaryDisplayID] != nil else { return origins }

        var result = origins
        var connected: Set<String> = [primaryDisplayID]
        var pending = mappings
            .map(\.displayID)
            .filter { $0 != primaryDisplayID }

        func overlapsConnected(_ position: VirtualDisplayPosition, width: Int, height: Int) -> Bool {
            connected.contains { id in
                guard let anchor = result[id], let monitor = mappingByID[id]?.monitor else { return false }
                return position.x < anchor.x + monitor.width && anchor.x < position.x + width &&
                    position.y < anchor.y + monitor.height && anchor.y < position.y + height
            }
        }

        while !pending.isEmpty {
            var bestIndex: Int?
            var bestPosition: VirtualDisplayPosition?
            var bestDistance = Int.max

            for (pendingIndex, displayID) in pending.enumerated() {
                guard
                    let mapping = mappingByID[displayID],
                    let position = result[displayID]
                else { continue }

                let width = mapping.monitor.width
                let height = mapping.monitor.height

                for anchorID in connected.sorted() {
                    guard
                        let anchorMapping = mappingByID[anchorID],
                        let anchor = result[anchorID]
                    else { continue }

                    let anchorWidth = anchorMapping.monitor.width
                    let anchorHeight = anchorMapping.monitor.height

                    let verticalOverlap =
                        min(position.y + height, anchor.y + anchorHeight)
                        - max(position.y, anchor.y)
                    if verticalOverlap > 0 {
                        for candidateX in [
                            anchor.x - width,
                            anchor.x + anchorWidth
                        ] {
                            let distance = abs(position.x - candidateX)
                            let candidate = VirtualDisplayPosition(x: candidateX, y: position.y)
                            if distance < bestDistance && !overlapsConnected(candidate, width: width, height: height) {
                                bestDistance = distance
                                bestIndex = pendingIndex
                                bestPosition = candidate
                            }
                        }
                    }

                    let horizontalOverlap =
                        min(position.x + width, anchor.x + anchorWidth)
                        - max(position.x, anchor.x)
                    if horizontalOverlap > 0 {
                        for candidateY in [
                            anchor.y - height,
                            anchor.y + anchorHeight
                        ] {
                            let distance = abs(position.y - candidateY)
                            let candidate = VirtualDisplayPosition(x: position.x, y: candidateY)
                            if distance < bestDistance && !overlapsConnected(candidate, width: width, height: height) {
                                bestDistance = distance
                                bestIndex = pendingIndex
                                bestPosition = candidate
                            }
                        }
                    }
                }
            }

            if let bestIndex, let bestPosition {
                let displayID = pending.remove(at: bestIndex)
                result[displayID] = bestPosition
                connected.insert(displayID)
                continue
            }

            let displayID = pending.removeFirst()
            guard
                let mapping = mappingByID[displayID],
                let requested = result[displayID],
                let primary = result[primaryDisplayID]
            else { continue }

            let height = mapping.monitor.height
            let attachLeft = requested.x < primary.x

            // The outside edge of the connected layout always has room. Using
            // the primary's edge again can stack several fallback displays.
            let outer = connected.sorted().compactMap { id -> (VirtualDisplayPosition, SDLMonitor)? in
                guard let position = result[id], let monitor = mappingByID[id]?.monitor else { return nil }
                return (position, monitor)
            }.min { lhs, rhs in
                if attachLeft { return lhs.0.x < rhs.0.x }
                return lhs.0.x + lhs.1.width > rhs.0.x + rhs.1.width
            }
            guard let (anchor, monitor) = outer else { continue }
            let x = attachLeft ? anchor.x - mapping.monitor.width : anchor.x + monitor.width
            let minimumY = anchor.y - height + 1
            let maximumY = anchor.y + monitor.height - 1
            let y = min(max(requested.y, minimumY), maximumY)
            result[displayID] = VirtualDisplayPosition(x: x, y: y)
            connected.insert(displayID)
        }

        return result
    }

    static func environmentValue(_ placements: [SDLMonitorPlacement]) -> String {
        placements.map(\.environmentEntry).joined(separator: ";")
    }
}
