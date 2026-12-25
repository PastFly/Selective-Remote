import SwiftUI

extension NotificationKind {
    func title(english: Bool, resolved: Bool = false) -> String {
        if resolved {
            let topic: String = switch self {
            case .deviceApproval: english ? "Device approval" : "Проверка устройства"
            case .invitation: english ? "Team invitation" : "Приглашение в команду"
            case .syncError: english ? "Sync issue" : "Сбой синхронизации"
            case .conflict: english ? "Sync conflict" : "Конфликт синхронизации"
            case .failClosed: english ? "Team Vault issue" : "Состояние командного Vault"
            case .wrapperIssue: english ? "Team key access" : "Доступ к ключу команды"
            case .hostIdentity: english ? "Host identity check" : "Проверка идентичности хоста"
            case .accessGained, .accessLost: english ? "Team access change" : "Изменение доступа команды"
            }
            return english ? "Resolved · \(topic)" : "Закрыто · \(topic)"
        }
        return switch self {
        case .deviceApproval: english ? "Device waiting for approval" : "Устройство ожидает одобрения"
        case .invitation: english ? "Team invitation" : "Приглашение в команду"
        case .syncError: english ? "Sync needs attention" : "Синхронизация требует внимания"
        case .conflict: english ? "Conflict needs review" : "Конфликт требует проверки"
        case .failClosed: english ? "Team Vault needs attention" : "Командному Vault требуется внимание"
        case .wrapperIssue: english ? "Team key access needs attention" : "Требуется доступ к ключу команды"
        case .hostIdentity: english ? "Host identity changed" : "Идентичность хоста изменилась"
        case .accessGained: english ? "Team access added" : "Добавлен доступ команды"
        case .accessLost: english ? "Team access removed" : "Доступ команды удалён"
        }
    }

    func detail(english: Bool, resolved: Bool = false, group: NotificationGroup? = nil) -> String {
        if resolved {
            return english ? "This notification no longer requires action."
                : "Это уведомление больше не требует действия."
        }
        return switch self {
        case .deviceApproval: english ? "Review its key before approving." : "Проверьте ключ перед одобрением."
        case .invitation: english ? "An invitation awaits your decision." : "Приглашение ожидает вашего решения."
        case .syncError: english ? "Changes are not confirmed on this Mac." : "Изменения не подтверждены на этом Mac."
        case .conflict where group == .syncPersonal:
            english ? "Keep a secure copy of your edits. Compare the record on this Mac with the web version."
                : "Сохраните правки в защищённом месте. Сравните запись на Mac и в браузере."
        case .conflict: english ? "Choose a version in the existing resolver." : "Выберите версию в существующем мастере."
        case .failClosed: english ? "Team Vaults remain safely hidden." : "Командные Vaults остаются безопасно скрытыми."
        case .wrapperIssue: english ? "Review device access in Team management." : "Проверьте доступ устройства в управлении командой."
        case .hostIdentity: english ? "The connection was stopped." : "Подключение остановлено."
        case .accessGained, .accessLost: english ? "Review access in the Team Vault." : "Проверьте доступ в Team Vault."
        }
    }

    func actionTitle(english: Bool) -> String {
        switch self {
        case .deviceApproval: english ? "Review Device" : "Проверить устройство"
        case .invitation: english ? "Open Invitation" : "Открыть приглашение"
        case .syncError: english ? "Open Sync Center" : "Открыть центр синхронизации"
        case .conflict: english ? "Review Conflict" : "Проверить конфликт"
        case .failClosed, .wrapperIssue: english ? "Review Team" : "Проверить команду"
        case .hostIdentity: english ? "Review Host Key" : "Проверить ключ хоста"
        case .accessGained, .accessLost: english ? "Review Team" : "Проверить команду"
        }
    }
}

struct NotificationCenterView: View {
    @ObservedObject var center: MacNotificationCenter
    @ObservedObject private var language = AppLanguageStore.shared
    @State private var filter: Filter = .all
    let onOpen: (NotificationItem) -> Void

    private enum Filter: String, CaseIterable {
        case all, needsAction, sync, security

        func title(english: Bool) -> String {
            switch self {
            case .all: english ? "All" : "Все"
            case .needsAction: english ? "Needs Action" : "Требуют действия"
            case .sync: "Sync"
            case .security: english ? "Security" : "Безопасность"
            }
        }
    }

    private var english: Bool { language.selection.usesEnglish }

    private var deviceApprovals: [NotificationItem] {
        center.items.filter { $0.kind == .deviceApproval && $0.resolvedAt == nil }
    }

    private var visible: [NotificationItem] {
        let firstApprovalID = deviceApprovals.first?.id
        return center.items.filter { item in
            if item.kind == .deviceApproval && item.id != firstApprovalID { return false }
            return switch filter {
            case .all: true
            case .needsAction: item.resolvedAt == nil
            case .sync: [.syncError, .conflict, .failClosed, .wrapperIssue].contains(item.kind)
            case .security: [.deviceApproval, .failClosed, .wrapperIssue, .hostIdentity, .accessGained, .accessLost].contains(item.kind)
            }
        }
    }

    private func filterButton(_ option: Filter) -> some View {
        Button(option.title(english: english)) { filter = option }
            .buttonStyle(.bordered)
            .tint(filter == option ? .accentColor : .secondary)
            .accessibilityAddTraits(filter == option ? [.isSelected] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(english ? "Notifications" : "Уведомления")
                    .font(.title3.bold())
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(english ? "\(center.unreadCount) unread" : "Непрочитанных: \(center.unreadCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(english ? "Clear Notifications" : "Очистить уведомления") {
                        center.clear()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(center.items.isEmpty)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    ForEach(Filter.allCases, id: \.self) { filterButton($0) }
                }
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow { filterButton(.all); filterButton(.needsAction) }
                    GridRow { filterButton(.sync); filterButton(.security) }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if visible.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(english ? "You're all caught up." : "Всё в порядке.")
                                .font(.headline)
                            Text(english ? "No items need your attention." :
                                    "Нет событий, требующих вашего внимания.")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 20)
                    } else {
                        ForEach(visible.prefix(20)) { item in card(item) }
                    }
                }
            }
        }
        .padding(18)
        .frame(minWidth: 300, idealWidth: 370, maxWidth: 390, minHeight: 250, maxHeight: 530)
    }

    private func card(_ item: NotificationItem) -> some View {
        let approvals = item.kind == .deviceApproval ? deviceApprovals : []
        let unread = item.resolvedAt == nil && (approvals.isEmpty
            ? item.readAt == nil : approvals.contains { $0.readAt == nil })
        let ids = approvals.isEmpty ? Set([item.id]) : Set(approvals.map(\.id))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(approvals.count > 1
                    ? (english ? "Devices awaiting review" : "Устройства ожидают проверки")
                    : item.kind.title(english: english, resolved: item.resolvedAt != nil))
                    .font(.subheadline.bold())
                Spacer(minLength: 4)
                if unread {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                        .accessibilityLabel(english ? "Unread" : "Не прочитано")
                }
            }
            Text(approvals.count > 1
                ? (english ? "Pending requests: \(approvals.count)" : "Запросов на проверку: \(approvals.count)")
                : item.kind.detail(english: english, resolved: item.resolvedAt != nil, group: item.group))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.lastObservedAt, style: .relative)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if item.resolvedAt == nil {
                ViewThatFits(in: .horizontal) {
                    HStack { actions(item, unread: unread, ids: ids) }
                    VStack(alignment: .leading) { actions(item, unread: unread, ids: ids) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func actions(_ item: NotificationItem, unread: Bool, ids: Set<UUID>) -> some View {
        Button(item.kind.actionTitle(english: english)) {
            center.markRead(ids)
            onOpen(item)
        }
        if unread {
            Button(english ? "Mark read" : "Отметить прочитанным") {
                center.markRead(ids)
            }
            .buttonStyle(.borderless)
        }
    }
}
