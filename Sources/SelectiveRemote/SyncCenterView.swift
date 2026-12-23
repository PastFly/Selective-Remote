import SwiftUI

struct SyncCenterView: View {
    @ObservedObject private var sync = SyncPresentationStore.shared
    @ObservedObject private var language = AppLanguageStore.shared
    let onOpenCloudSettings: () -> Void
    let onOpenCloudManagement: () -> Void
    let onReviewDevices: () -> Void
    let onOpenDiagnostics: () -> Void

    private var english: Bool { language.selection.usesEnglish }

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(english ? "Sync Center" : "Центр синхронизации")
                        .font(.title2.bold())
                    Text(sync.aggregate.title(english: english))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: symbol(for: sync.aggregate))
                    .font(.title2)
                    .foregroundStyle(color(for: sync.aggregate))
                    .accessibilityHidden(true)
            }

            scopeCard(sync.personal, title: english ? "Personal Vault" : "Личный Vault")
            scopeCard(sync.team, title: english ? "Team Vaults" : "Командные Vaults")

            ViewThatFits(in: .horizontal) {
                HStack {
                    footerActions
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 8) {
                    footerActions
                }
            }
        }
        .padding(24)
        }
        .frame(minWidth: 320, idealWidth: 540, minHeight: 360)
    }

    @ViewBuilder
    private var footerActions: some View {
        Button(english ? "Cloud Settings" : "Настройки Cloud", action: onOpenCloudSettings)
        Button(english ? "Review Devices" : "Проверить устройства", action: onReviewDevices)
        Button(english ? "Diagnostics" : "Диагностика", action: onOpenDiagnostics)
    }

    private func scopeCard(_ snapshot: SyncScopeSnapshot, title: String) -> some View {
        let setupRequired = [.setupRequired, .initialDownloadRequired].contains(snapshot.lifecycle)
        let differenceCount = snapshot.scope == .personal && snapshot.lifecycle == .conflict
            ? sync.personalImportDifferences.count : 0
        let personalConflictHint: String? = snapshot.scope == .personal && snapshot.lifecycle == .conflict && differenceCount == 0
            ? (english
               ? "Keep a secure copy of your edits. Match the conflicting fields on Mac and the web, then retry sync."
               : "Сохраните правки в защищённом месте. Укажите одинаковые значения спорных полей на Mac и в браузере и повторите синхронизацию.")
            : nil
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Image(systemName: symbol(for: snapshot.lifecycle))
                    .foregroundStyle(color(for: snapshot.lifecycle))
                    .accessibilityHidden(true)
                Text(title).font(.headline)
                Spacer()
                Text(snapshot.lifecycle.title(english: english))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let message = snapshot.issue?.message(english: english) ?? personalConflictHint {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if snapshot.lifecycle == .unknown {
                Text(english
                     ? "Run a check to confirm sync on this Mac."
                     : "Запустите проверку, чтобы подтвердить синхронизацию на этом Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if setupRequired {
                Text(snapshot.lifecycle == .initialDownloadRequired
                     ? (english ? "This Mac has the Vault key. Open Cloud Settings to finish importing."
                                : "Ключ Vault есть на этом Mac. Откройте настройки Cloud, чтобы завершить импорт.")
                     : (english ? "Open Cloud Settings to finish connecting Personal Vault on this Mac."
                                : "Завершите подключение личного Vault на этом Mac в настройках Cloud."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if differenceCount > 0 {
                Text(SelectiveRemotePersonalVaultImportError.reviewMessage(count: differenceCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let date = snapshot.lastConfirmedAt {
                HStack(spacing: 5) {
                    Text(english ? "Last confirmed on this Mac:" : "Последнее подтверждение на этом Mac:")
                    Text(date, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(date.formatted(date: .complete, time: .standard))
            }
            if let revision = snapshot.appliedRevision {
                Text(english ? "Applied revision r\(revision)" : "Применённая ревизия r\(revision)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if snapshot.scope == .team {
                if let count = snapshot.checkedVaultCount {
                    Text(english ? "Vaults checked: \(count)" : "Проверено Vaults: \(count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(english
                     ? "Per-Vault confirmation is not available on this Mac yet."
                     : "Подтверждение для каждого Vault на этом Mac пока недоступно.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if snapshot.materialization == .hiddenFailClosed {
                Text(english
                     ? "This Mac has not applied one or more Team Vaults. Review access or key rotation in Cloud."
                     : "Этот Mac не применил один или несколько командных Vaults. Проверьте доступ или ротацию ключа в Cloud.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if snapshot.lifecycle == .setupRequired {
                Button(english ? "Set up Personal Vault" : "Настроить личный Vault",
                       action: onOpenCloudSettings)
            } else if snapshot.lifecycle == .initialDownloadRequired {
                Button(english ? "Finish connecting" : "Завершить подключение",
                       action: onOpenCloudSettings)
            } else if snapshot.scope == .team,
               snapshot.issue == .conflict || snapshot.issue == .keyOrWrapperMissing
                || snapshot.issue == .rotationRequired {
                Button(english ? "Open Team management" : "Открыть управление командами",
                       action: onOpenCloudManagement)
            } else if snapshot.scope == .personal, snapshot.issue == .conflict {
                Button(english ? "Open Cloud Settings" : "Открыть настройки Cloud",
                       action: onOpenCloudSettings)
            }
            if !setupRequired && differenceCount == 0 {
                Button(english ? "Retry \(snapshot.scope == .personal ? "Personal" : "Team")" :
                        "Повторить: \(snapshot.scope == .personal ? "личный Vault" : "командные Vaults")") {
                    sync.retry(snapshot.scope)
                }
                .buttonStyle(SyncCenterRetryButtonStyle())
                .disabled([.syncing, .signedOut, .locked, .disabled].contains(snapshot.lifecycle))
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private func symbol(for lifecycle: SyncLifecycle) -> String {
        switch lifecycle {
        case .security, .error, .conflict: "exclamationmark.triangle.fill"
        case .syncing: "arrow.triangle.2.circlepath"
        case .synced: "checkmark.circle.fill"
        case .offline: "wifi.slash"
        case .locked: "lock.fill"
        case .setupRequired: "key.fill"
        case .initialDownloadRequired: "arrow.down.circle"
        case .unknown: "clock"
        default: "questionmark.circle"
        }
    }

    private func color(for lifecycle: SyncLifecycle) -> Color {
        switch lifecycle {
        case .security, .error, .conflict: .orange
        case .synced: .green
        default: .secondary
        }
    }
}

// A background check can disable Retry while it has keyboard focus. Render the
// control in SwiftUI to avoid reentering AppKit's native button focus layout.
private struct SyncCenterRetryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.background, in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(.secondary.opacity(0.35), lineWidth: 0.5)
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
