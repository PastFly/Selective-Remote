import SwiftUI

struct SyncStatusUtilityDescriptor {
    let title: String
    let compactTitle: String
    let symbolName: String

    init(lifecycle: SyncLifecycle, english: Bool) {
        switch lifecycle {
        case .synced:
            title = english ? "Synced" : "Синхронизировано"
            compactTitle = title
            symbolName = "checkmark.circle.fill"
        case .syncing:
            title = english ? "Syncing…" : "Синхронизация…"
            compactTitle = title
            symbolName = "arrow.triangle.2.circlepath"
        case .unknown:
            title = lifecycle.title(english: english)
            compactTitle = title
            symbolName = "clock"
        case .error:
            title = english ? "Sync failed" : "Ошибка синхронизации"
            compactTitle = english ? "Failed" : "Ошибка"
            symbolName = "exclamationmark.triangle.fill"
        case .conflict:
            title = english ? "Conflict" : "Конфликт"
            compactTitle = title
            symbolName = "exclamationmark.triangle.fill"
        case .security:
            title = english ? "Action required" : "Требуется действие"
            compactTitle = title
            symbolName = "exclamationmark.triangle.fill"
        case .offline:
            title = english ? "Offline" : "Нет сети"
            compactTitle = title
            symbolName = "wifi.slash"
        case .pending:
            title = english ? "Awaiting confirmation" : "Ожидает подтверждения"
            compactTitle = english ? "Pending" : "Ожидает проверки"
            symbolName = "clock"
        case .signedOut:
            title = english ? "Sign in required" : "Требуется вход"
            compactTitle = english ? "Sign in" : "Нужен вход"
            symbolName = "person.crop.circle.badge.xmark"
        case .locked:
            title = english ? "Unlock required" : "Требуется разблокировка"
            compactTitle = english ? "Unlock" : "Разблокировать"
            symbolName = "lock.fill"
        case .disabled:
            title = english ? "Sync disabled" : "Синхронизация выключена"
            compactTitle = english ? "Disabled" : "Выключена"
            symbolName = "pause.circle"
        case .setupRequired:
            title = lifecycle.title(english: english)
            compactTitle = english ? "Set up Vault" : "Подключить Vault"
            symbolName = "key.fill"
        case .initialDownloadRequired:
            title = lifecycle.title(english: english)
            compactTitle = english ? "Finish import" : "Завершить импорт"
            symbolName = "arrow.down.circle"
        }
    }
}

struct CloudSyncMenu: View {
    // AppKit sizes the native hit area from the menu image. A Color.clear
    // label collapses to a narrow strip even when SwiftUI reports a 26×24 frame.
    private static let menuLabel: NSImage = {
        let image = NSImage(size: NSSize(width: 26, height: 24), flipped: false) { _ in true }
        image.accessibilityDescription = "Cloud"
        return image
    }()

    let lifecycle: SyncLifecycle
    let hasSyncFailure: Bool
    let english: Bool
    let cloudSessionAvailable: Bool
    let onCloud: () -> Void
    let onSync: () -> Void

    var body: some View {
        let status = SyncStatusUtilityDescriptor(lifecycle: lifecycle, english: english)
        let recovery = hasSyncFailure && !lifecycle.isFailure
            ? (english ? " · Recovery not yet confirmed" : " · Восстановление ещё не подтверждено") : ""
        let controlSize = Self.menuLabel.size
        let sessionTitle = cloudSessionAvailable
            ? (english ? "Cloud session available" : "Сеанс Cloud доступен")
            : (english ? "Cloud sign-in required" : "Требуется вход в Cloud")

        Menu {
            Section(status.title + recovery) {
                Text(sessionTitle)
                Button(action: onSync) {
                    Label(english ? "Sync Center" : "Центр синхронизации", systemImage: status.symbolName)
                }
                Button(action: onCloud) {
                    Label(english ? "Cloud Management" : "Управление Cloud", systemImage: "cloud")
                }
            }
        } label: {
            Image(nsImage: Self.menuLabel)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: controlSize.width, height: controlSize.height)
        .overlay {
            // The borderless native Menu renders its label as a template. Draw
            // the stable status glyph separately without intercepting the button.
            Image(systemName: "cloud")
                .foregroundStyle(hasSyncFailure ? Color.red : Color.green)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .help("Cloud · \(status.compactTitle)\(recovery)")
        .accessibilityLabel("Cloud")
        .accessibilityValue("\(status.title)\(recovery). \(sessionTitle)")
        .accessibilityIdentifier("sidebar.cloud")
    }
}
