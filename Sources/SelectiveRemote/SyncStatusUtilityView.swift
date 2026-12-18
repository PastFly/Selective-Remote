import SwiftUI

struct SyncStatusUtilityDescriptor {
    let title: String
    let compactTitle: String
    let symbolName: String
    let tint: Color

    init(lifecycle: SyncLifecycle, english: Bool) {
        switch lifecycle {
        case .synced:
            title = english ? "Synced" : "Синхронизировано"
            compactTitle = title
            symbolName = "checkmark.circle.fill"
            tint = .green
        case .syncing:
            title = english ? "Syncing…" : "Синхронизация…"
            compactTitle = title
            symbolName = "arrow.triangle.2.circlepath"
            tint = .accentColor
        case .unknown:
            title = lifecycle.title(english: english)
            compactTitle = title
            symbolName = "clock"
            tint = .secondary
        case .error:
            title = english ? "Sync failed" : "Ошибка синхронизации"
            compactTitle = english ? "Failed" : "Ошибка"
            symbolName = "exclamationmark.triangle.fill"
            tint = .orange
        case .conflict:
            title = english ? "Conflict" : "Конфликт"
            compactTitle = title
            symbolName = "exclamationmark.triangle.fill"
            tint = .orange
        case .security:
            title = english ? "Action required" : "Требуется действие"
            compactTitle = title
            symbolName = "exclamationmark.triangle.fill"
            tint = .orange
        case .offline:
            title = english ? "Offline" : "Нет сети"
            compactTitle = title
            symbolName = "wifi.slash"
            tint = .secondary
        case .pending:
            title = english ? "Awaiting confirmation" : "Ожидает подтверждения"
            compactTitle = english ? "Pending" : "Ожидает проверки"
            symbolName = "clock"
            tint = .secondary
        case .signedOut:
            title = english ? "Sign in required" : "Требуется вход"
            compactTitle = english ? "Sign in" : "Нужен вход"
            symbolName = "person.crop.circle.badge.xmark"
            tint = .secondary
        case .locked:
            title = english ? "Unlock required" : "Требуется разблокировка"
            compactTitle = english ? "Unlock" : "Разблокировать"
            symbolName = "lock.fill"
            tint = .secondary
        case .disabled:
            title = english ? "Sync disabled" : "Синхронизация выключена"
            compactTitle = english ? "Disabled" : "Выключена"
            symbolName = "pause.circle"
            tint = .secondary
        case .setupRequired:
            title = lifecycle.title(english: english)
            compactTitle = english ? "Set up Vault" : "Подключить Vault"
            symbolName = "key.fill"
            tint = .secondary
        case .initialDownloadRequired:
            title = lifecycle.title(english: english)
            compactTitle = english ? "Finish import" : "Завершить импорт"
            symbolName = "arrow.down.circle"
            tint = .secondary
        }
    }
}

struct CloudSyncMenu: View {
    let lifecycle: SyncLifecycle
    let english: Bool
    let cloudSessionAvailable: Bool
    let onCloud: () -> Void
    let onSync: () -> Void

    private var cloudSymbol: String {
        switch lifecycle {
        case .synced: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .error, .conflict, .security: "exclamationmark.icloud"
        case .offline, .disabled: "icloud.slash"
        case .signedOut: "person.icloud"
        case .locked: "lock.icloud"
        case .initialDownloadRequired: "icloud.and.arrow.down"
        case .pending, .unknown, .setupRequired: "icloud"
        }
    }

    var body: some View {
        let status = SyncStatusUtilityDescriptor(lifecycle: lifecycle, english: english)
        let controlSize = CGSize(width: 26, height: 24)
        let sessionTitle = cloudSessionAvailable
            ? (english ? "Cloud session available" : "Сеанс Cloud доступен")
            : (english ? "Cloud sign-in required" : "Требуется вход в Cloud")

        Menu {
            Section(status.title) {
                Text(sessionTitle)
                Button(action: onSync) {
                    Label(english ? "Sync Center" : "Центр синхронизации", systemImage: status.symbolName)
                }
                Button(action: onCloud) {
                    Label(english ? "Cloud Management" : "Управление Cloud", systemImage: "cloud")
                }
            }
        } label: {
            Label("Cloud", systemImage: cloudSymbol)
                .labelStyle(.iconOnly)
                .foregroundStyle(status.tint)
                .frame(width: controlSize.width, height: controlSize.height)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // AppKit can give different symbols different intrinsic menu heights.
        .frame(width: controlSize.width, height: controlSize.height)
        .help("Cloud · \(status.compactTitle)")
        .accessibilityLabel("Cloud")
        .accessibilityValue("\(status.title). \(sessionTitle)")
        .accessibilityIdentifier("sidebar.cloud")
    }
}
