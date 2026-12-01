import SwiftUI

struct AppSettingsView: View {
    @EnvironmentObject private var language: AppLanguageStore
    @ObservedObject var model: AppModel
    @ObservedObject var appearance: AppAppearanceStore
    @ObservedObject var appLock: AppLockStore
    @AppStorage("SelectiveRemote.settings.selected-tab.v1") private var selectedTab = "appearance"
    @AppStorage("SelectiveRemote.sidebar-host-quick-access-visible.v1")
    private var showsHostShelf = true

    var body: some View {
        TabView(selection: $selectedTab) {
            Form {
                AppAppearanceSettingsSection(store: appearance)
                Section(UpdateLocalization.text(ru: "Рабочая область", en: "Workspace")) {
                    Toggle(
                        UpdateLocalization.text(ru: "Показывать Host Shelf в боковой панели", en: "Show Host Shelf in Sidebar"),
                        isOn: $showsHostShelf
                    )
                    Text(UpdateLocalization.text(
                        ru: "Host Shelf доступен во всех разделах. Отключите его, чтобы полностью скрыть список хостов в боковой панели.",
                        en: "Host Shelf stays available in every workspace. Turn it off to hide the host list from the sidebar."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Section {
                    Button(language.localized("settings.reset_appearance")) { appearance.reset() }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(language.localized("settings.tab.appearance"), systemImage: "paintpalette") }
            .tag("appearance")

            UpdateSettingsView(model: model)
                .tabItem { Label(language.localized("settings.tab.updates"), systemImage: "arrow.down.circle") }
                .tag("updates")

            AppLockSettingsView(store: appLock)
                .tabItem { Label(language.localized("settings.tab.security"), systemImage: "lock.shield") }
                .tag("security")

            CloudSettingsView(model: model)
                .tabItem { Label(language.localized("settings.tab.cloud"), systemImage: "cloud") }
                .tag("cloud")

            BackupSettingsView(model: model)
                .tabItem { Label(language.localized("settings.tab.backup"), systemImage: "externaldrive.badge.timemachine") }
                .tag("backup")
        }
        .id(language.selection)
        .frame(minWidth: 760, idealWidth: 820, minHeight: 600, idealHeight: 680)
        .background(AppRuntimeLanguageObserver())
        .background {
            AppWindowBackdrop(appearance: appearance.snapshot)
                .ignoresSafeArea()
        }
        .preferredColorScheme(appearance.theme.colorScheme)
        .appTextSize(appearance.textSize)
        .controlSize(appearance.density.controlSize)
    }
}

private struct UpdateSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section("Версия приложения") {
                LabeledContent("Установлено") {
                    Text(installedVersionText).monospacedDigit()
                }
                Picker(
                    UpdateLocalization.text(ru: "Канал обновлений", en: "Update Channel"),
                    selection: Binding(
                        get: { model.updateChannel },
                        set: { model.selectUpdateChannel($0) }
                    )
                ) {
                    Text(UpdateLocalization.text(ru: "Стабильный", en: "Stable"))
                        .tag(UpdateChannel.stable)
                    Text(UpdateLocalization.text(ru: "Предрелизный", en: "Pre-release"))
                        .tag(UpdateChannel.prerelease)
                }
                .pickerStyle(.menu)
                .disabled(model.updateDownloadStage == .installing)
                if let version = model.availableUpdateVersion {
                    LabeledContent("Доступно") {
                        Text(version)
                            .monospacedDigit()
                            .foregroundStyle(Color.accentColor)
                    }
                } else {
                    LabeledContent("Состояние") {
                        updateStatus
                    }
                }
                LabeledContent("Последняя проверка") {
                    Text(lastCheckText).foregroundStyle(.secondary)
                }
            }

            Section("Автоматизация") {
                Toggle("Проверять обновления при запуске и каждые 5 часов", isOn: $model.automaticallyCheckForUpdates)
                Toggle("Автоматически загружать найденные обновления", isOn: $model.automaticallyDownloadUpdates)
                    .disabled(!model.automaticallyCheckForUpdates)
                if model.supportsOfficialUpdateInstallation {
                    Toggle(UpdateLocalization.text(
                        ru: "Автоматически устанавливать обновления и перезапускать приложение",
                        en: "Automatically install updates and restart the app"
                    ), isOn: $model.automaticallyInstallUpdates)
                    .disabled(!model.automaticallyCheckForUpdates || !model.automaticallyDownloadUpdates)
                    Text(UpdateLocalization.text(
                        ru: "Установка начнётся, когда нет активных сеансов и передач.",
                        en: "Installation starts when there are no active sessions or transfers."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if model.supportsCommunityUpdateInstallation {
                    Toggle(UpdateLocalization.text(
                        ru: "Автоматически устанавливать подписанные обновления Community",
                        en: "Automatically install signed Community updates"
                    ), isOn: $model.automaticallyInstallCommunityUpdates)
                    .disabled(!model.automaticallyCheckForUpdates || !model.automaticallyDownloadUpdates)
                    Text(UpdateLocalization.text(
                        ru: "Обновление перезапустит приложение, когда завершатся активные сеансы и передачи. macOS может запросить подтверждение запуска.",
                        en: "The update restarts the app when there are no active sessions or transfers. macOS may ask you to approve the launch."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(UpdateLocalization.text(
                        ru: "В Community для установки откройте скачанный DMG. Установка с перезапуском из приложения доступна сборкам с Developer ID.",
                        en: "In Community, open the downloaded DMG to install the update. In-app installation and restart are available in Developer ID builds."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                LabeledContent("Место автоматической загрузки") {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(automaticDownloadModeTitle)
                            .font(.caption.weight(.semibold))
                        Text(model.automaticUpdateDownloadDirectoryDisplayPath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                HStack {
                    Button("Выбрать пользовательский каталог…", systemImage: "folder") {
                        model.chooseAutomaticUpdateDownloadDirectory()
                    }
                    Spacer()
                    Button("Использовать системный каталог") {
                        model.resetAutomaticUpdateDownloadDirectory()
                    }
                    .disabled(model.automaticUpdateDownloadDirectoryPath == nil)
                }
                Text(automaticDownloadRetentionDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Действия") {
                HStack {
                    Button("Проверить сейчас", systemImage: "arrow.clockwise") {
                        model.checkForUpdatesFromSettings()
                    }
                    .disabled(model.isCheckingForUpdates)
                    Spacer()
                    if model.availableUpdateManifest != nil {
                        Button("Что нового") { model.openAvailableReleaseNotes() }
                    } else {
                        Button("История версий") { model.openInstalledReleaseNotes() }
                    }
                }
                if model.availableUpdateVersion != nil {
                    UpdateExperiencePopover(model: model)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var installedVersionText: String {
        let version = UpdateService.configuredReleaseVersion() ?? AppBuildInfo.version
        return "\(AppBrand.name) v\(version) (\(AppBuildInfo.build))"
    }

    @ViewBuilder
    private var updateStatus: some View {
        if model.isCheckingForUpdates {
            Label(UpdateLocalization.key("updates.status.checking"), systemImage: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
        } else if model.updateCheckFailed {
            Label(
                UpdateLocalization.text(ru: "Проверка не удалась", en: "Update check failed"),
                systemImage: "exclamationmark.circle"
            )
            .foregroundStyle(.secondary)
        } else if let minimum = model.incompatibleUpdate?.minimumMacOS {
            Label(
                UpdateLocalization.text(ru: "Требуется macOS \(minimum) или новее", en: "Requires macOS \(minimum) or later"),
                systemImage: "info.circle"
            )
            .foregroundStyle(.secondary)
        } else if model.lastSuccessfulUpdateCheckDate == nil {
            Text(UpdateLocalization.key("updates.last_check.never"))
                .foregroundStyle(.secondary)
        } else {
            Label(UpdateLocalization.key("updates.status.current"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
    }

    private var lastCheckText: String {
        guard let date = model.lastSuccessfulUpdateCheckDate else {
            return UpdateLocalization.key("updates.last_check.never")
        }
        return UpdateLocalization.dateTimeShort(date)
    }

    private var automaticDownloadModeTitle: String {
        model.automaticUpdateDownloadDirectoryPath == nil
            ? UpdateLocalization.text(ru: "Системный каталог", en: "System folder")
            : UpdateLocalization.text(ru: "Пользовательский каталог", en: "Custom folder")
    }

    private var automaticDownloadRetentionDescription: String {
        if model.automaticUpdateDownloadDirectoryPath == nil {
            return UpdateLocalization.text(
                ru: "Системный каталог используется по умолчанию. После установки из приложения загруженный DMG удаляется автоматически.",
                en: "The system folder is used by default. The downloaded DMG is removed after successful in-app installation."
            )
        }
        return UpdateLocalization.text(
            ru: "В пользовательском каталоге DMG сохраняется после установки. Чтобы вернуться к автоматическому удалению, выберите «Использовать системный каталог».",
            en: "A DMG in a custom folder is kept after installation. To restore automatic removal, choose “Use System Folder”."
        )
    }
}

struct UpdateExperiencePopover: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let version = model.availableUpdateVersion, model.availableUpdateDownloadURL != nil {
                updateHeader(version: version)
                updateProgress(version: version)

                if let error = model.updateInstallError, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                }
                if let notice = model.communityManualInstallationNotice {
                    Label(notice, systemImage: "hand.raised")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        "Автоматически загружать обновления",
                        isOn: $model.automaticallyDownloadUpdates
                    )
                    .disabled(model.isDownloadingUpdate || model.updateDownloadStage == .installing)
                    Label(automaticDownloadModeSummary, systemImage: "folder")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()

                HStack(spacing: 8) {
                    if model.availableUpdateManifest != nil {
                        Button("Что нового") { model.openAvailableReleaseNotes() }
                    }
                    Spacer()
                    if model.downloadedUpdateDMGURL != nil {
                        Button("Показать DMG") {
                            model.revealDownloadedUpdate()
                        }
                        .disabled(model.updateDownloadStage == .installing)
                    } else if !model.isDownloadingUpdate {
                        Button("Сохранить DMG…") {
                            model.downloadAvailableUpdateChoosingDestination()
                        }
                    }
                    if model.canInstallAvailableUpdateAndRestart {
                        Button(UpdateLocalization.text(ru: "Установить и перезапустить", en: "Install and Restart")) {
                            model.requestAvailableUpdateInstallation()
                        }
                        .buttonStyle(.borderedProminent)
                    } else if model.canOpenDownloadedCommunityUpdate {
                        Button(UpdateLocalization.text(ru: "Открыть DMG", en: "Open DMG")) {
                            model.openDownloadedCommunityUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                if model.downloadedUpdateUsesCustomDestination,
                   let url = model.downloadedUpdateDMGURL {
                    Label(
                        UpdateLocalization.text(
                            ru: "DMG сохранён в выбранной папке и не будет удалён автоматически: \(url.deletingLastPathComponent().path)",
                            en: "The DMG is saved in your selected folder and will not be removed automatically: \(url.deletingLastPathComponent().path)"
                        ),
                        systemImage: "externaldrive.fill.badge.checkmark"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Image(systemName: "clock")
                    Text(lastCheckText)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                if model.availableCommunityUpdate != nil {
                    Text(UpdateLocalization.text(
                        ru: "macOS может запросить подтверждение запуска новой версии.",
                        en: "macOS may ask you to approve launching the new version."
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else if model.availableUpdateManifest != nil {
                    Text(UpdateLocalization.text(
                        ru: "Если папка приложения недоступна для записи, Finder откроет образ для ручной замены.",
                        en: "If the application folder is not writable, Finder will open the disk image for a manual replacement."
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else if let release = model.availableGitHubRelease {
                updateHeader(version: release.version)
                Text(UpdateLocalization.text(
                    ru: "Скачайте DMG со страницы релиза и установите обновление вручную.",
                    en: "Download the DMG from the release page and install the update manually."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Button(UpdateLocalization.text(ru: "Открыть релиз на GitHub", en: "Open GitHub Release")) {
                    model.openGitHubUpdateRelease()
                }
                .buttonStyle(.borderedProminent)
            } else if model.isCheckingForUpdates {
                ProgressView("Проверяем обновления…")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Новых обновлений нет", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(lastCheckText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Что нового") {
                            model.openInstalledReleaseNotes()
                        }
                        Spacer()
                        Button("Проверить сейчас", systemImage: "arrow.clockwise") {
                            model.checkForUpdates()
                        }
                        .disabled(model.isCheckingForUpdates)
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 430)
        .onAppear {
            model.markAvailableUpdateSeen()
        }
    }

    private func updateHeader(version: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.accentColor.opacity(0.13))
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 6) {
                Text(UpdateLocalization.text(
                    ru: "Доступно обновление \(version)",
                    en: "Update \(version) is available"
                ))
                .font(.headline)

                HStack(spacing: 8) {
                    versionPill(
                        UpdateLocalization.text(ru: "Установлено", en: "Installed"),
                        AppBuildInfo.version,
                        emphasized: false
                    )
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    versionPill(
                        UpdateLocalization.text(ru: "Доступно", en: "Available"),
                        version,
                        emphasized: true
                    )
                }
            }
            Spacer()
        }
    }

    private func versionPill(
        _ title: String,
        _ version: String,
        emphasized: Bool
    ) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Text(version).monospacedDigit().fontWeight(.semibold)
        }
        .font(.caption2)
        .foregroundStyle(emphasized ? Color.accentColor : Color.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            emphasized ? Color.accentColor.opacity(0.11) : Color.secondary.opacity(0.09),
            in: Capsule()
        )
    }

    private func updateProgress(version: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            updateStep(
                title: UpdateLocalization.text(ru: "Доступно", en: "Available"),
                detail: version,
                state: .complete
            )
            updateStep(
                title: UpdateLocalization.text(ru: "Загрузка", en: "Download"),
                detail: model.updateDownloadStage == .downloading
                    ? "\(Int(model.updateDownloadProgress * 100))%"
                    : nil,
                state: downloadStepState
            )
            updateStep(
                title: UpdateLocalization.text(ru: "Проверка", en: "Verification"),
                detail: model.updateDownloadStage == .verifying
                    ? "SHA-256"
                    : nil,
                state: verificationStepState
            )
            updateStep(
                title: model.availableUpdateManifest != nil && !model.communityUpdateRequiresManualInstallation
                    ? UpdateLocalization.text(ru: "Готово к установке", en: "Ready to install")
                    : UpdateLocalization.text(ru: "DMG скачан", en: "DMG downloaded"),
                detail: model.downloadedUpdateDMGURL?.lastPathComponent,
                state: readyStepState
            )
            if model.availableUpdateManifest != nil && !model.communityUpdateRequiresManualInstallation {
                updateStep(
                    title: UpdateLocalization.text(ru: "Установка", en: "Installation"),
                    detail: installationStepDetail,
                    state: model.updateDownloadStage == .installing ? .active : .pending
                )
            }

            if model.updateDownloadStage == .downloading {
                ProgressView(value: model.updateDownloadProgress)
                    .padding(.top, 2)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.06))
        }
    }

    private var installationStepDetail: String? {
        if model.updateDownloadStage == .installing {
            return UpdateLocalization.text(ru: "Перезапуск приложения…", en: "Restarting application…")
        }
        if model.updateDownloadStage == .ready, model.isUpdateInstallationQueued {
            return UpdateLocalization.text(
                ru: "Ожидает завершения активной работы",
                en: "Waiting for current activity to finish"
            )
        }
        return nil
    }

    private enum StepState {
        case pending
        case active
        case complete
    }

    private func updateStep(
        title: String,
        detail: String?,
        state: StepState
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: stepIcon(state))
                .foregroundStyle(stepColor(state))
                .frame(width: 18)
            Text(title)
                .font(.caption.weight(state == .active ? .semibold : .regular))
            Spacer()
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func stepIcon(_ state: StepState) -> String {
        switch state {
        case .pending: "circle"
        case .active: "arrow.triangle.2.circlepath.circle.fill"
        case .complete: "checkmark.circle.fill"
        }
    }

    private func stepColor(_ state: StepState) -> Color {
        switch state {
        case .pending: .secondary
        case .active: .orange
        case .complete: .green
        }
    }

    private var downloadStepState: StepState {
        switch model.updateDownloadStage {
        case .idle:
            .pending
        case .downloading:
            .active
        case .verifying, .ready, .installing:
            .complete
        }
    }

    private var verificationStepState: StepState {
        switch model.updateDownloadStage {
        case .idle, .downloading:
            .pending
        case .verifying:
            .active
        case .ready, .installing:
            .complete
        }
    }

    private var readyStepState: StepState {
        switch model.updateDownloadStage {
        case .ready, .installing:
            .complete
        case .idle, .downloading, .verifying:
            .pending
        }
    }

    private var lastCheckText: String {
        guard let date = model.lastSuccessfulUpdateCheckDate else {
            return UpdateLocalization.text(
                ru: "Последняя проверка: ещё не выполнялась",
                en: "Last checked: not yet"
            )
        }
        let formatted: String
        if Calendar.current.isDateInToday(date) {
            formatted = UpdateLocalization.timeShort(date)
        } else {
            formatted = UpdateLocalization.dateTimeShort(date)
        }
        return UpdateLocalization.text(
            ru: "Последняя проверка: \(formatted)",
            en: "Last checked: \(formatted)"
        )
    }

    private var automaticDownloadModeSummary: String {
        if model.automaticUpdateDownloadDirectoryPath == nil {
            if model.availableUpdateManifest == nil {
                return UpdateLocalization.text(ru: "Системный каталог", en: "System folder")
            }
            return UpdateLocalization.text(
                ru: "Системный каталог · DMG удаляется после успешной установки",
                en: "System folder · the DMG is removed after a successful installation"
            )
        }
        return UpdateLocalization.text(
            ru: "Пользовательский каталог · DMG сохраняется после установки",
            en: "Custom folder · the DMG is kept after installation"
        )
    }
}
