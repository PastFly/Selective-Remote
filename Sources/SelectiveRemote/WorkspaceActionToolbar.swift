import SwiftUI

struct SelectiveRemoteWorkspaceActions: View {
    @ObservedObject var model: AppModel
    // Connection Center also observes pane changes independently of the app model.
    @ObservedObject var sftpWorkspace: SFTPWorkspaceModel
    let compact: Bool
    let openWorksets: () -> Void
    let openConnectionCenter: () -> Void

    var body: some View {
        let count = model.connectionCenterSnapshot().items.lazy.filter { $0.state == .connected }.count
        Group {
            if compact {
                actions(count: count).labelStyle(.iconOnly)
            } else {
                actions(count: count).labelStyle(.titleAndIcon)
            }
        }
        .controlSize(.small)
    }

    private func actions(count: Int) -> some View {
        let quickTitle = UpdateLocalization.text(ru: "Быстрое подключение", en: "Quick Connect")
        let sessionsTitle = UpdateLocalization.text(ru: "Активные сеансы", en: "Active Sessions")
        return HStack(spacing: 8) {
            Button {
                model.quickConnectPresented = true
            } label: {
                Label {
                    HStack(spacing: 5) {
                        Text(quickTitle)
                        Text("⌘K").foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "bolt.fill")
                }
            }
            .help("\(quickTitle) (⌘K)")
            .accessibilityLabel(quickTitle)
            .accessibilityIdentifier("workspace.toolbar.quick-connect")

            Button(action: openWorksets) {
                Label(MainArea.worksets.title, systemImage: MainArea.worksets.systemImage)
            }
            .help(MainArea.worksets.title)
            .accessibilityLabel(MainArea.worksets.title)
            .accessibilityIdentifier("workspace.toolbar.worksets")

            Button(action: openConnectionCenter) {
                Label("\(sessionsTitle) · \(count)", systemImage: "rectangle.stack")
            }
            .help(UpdateLocalization.text(
                ru: "Открыть Центр подключений · активных сеансов \(count)",
                en: "Open Connection Center · \(count) active sessions"
            ))
            .accessibilityLabel(sessionsTitle)
            .accessibilityValue(Text(count, format: .number))
            .accessibilityIdentifier("workspace.toolbar.active-sessions")
        }
    }
}
