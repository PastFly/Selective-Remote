import AppKit
import Foundation
import SwiftUI

enum SelectiveRemoteFeedbackKind: Equatable {
    case bug, idea

    var template: String {
        switch self {
        case .bug: "bug_report.yml"
        case .idea: "feature_request.yml"
        }
    }

    var title: String {
        switch self {
        case .bug: UpdateLocalization.text(ru: "Сообщить об ошибке", en: "Report a Bug")
        case .idea: UpdateLocalization.text(ru: "Предложить идею", en: "Suggest an Idea")
        }
    }
}

enum SelectiveRemoteFeedbackErrorCode: String, CaseIterable {
    case cancelled = "ERRCONNECT_CONNECT_CANCELLED"
    case transport = "ERRCONNECT_CONNECT_TRANSPORT_FAILED"
    case dns = "ERRCONNECT_DNS_NAME_NOT_FOUND"
    case logon = "ERRCONNECT_LOGON_FAILURE"
}

struct SelectiveRemoteFeedbackDraft {
    struct Field: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
    }

    let kind: SelectiveRemoteFeedbackKind
    let version: String
    let macOS: String
    let errorCode: SelectiveRemoteFeedbackErrorCode?
    var ideaText = ""

    var fields: [Field] {
        guard kind == .bug else { return [] }
        var fields = [
            Field(id: "version", label: UpdateLocalization.text(ru: "Версия приложения", en: "App Version"),
                  value: version),
            Field(id: "macos", label: "macOS", value: macOS)
        ]
        if let errorCode {
            fields.append(Field(id: "diagnostic_code", label: UpdateLocalization.text(ru: "Код ошибки FreeRDP",
                                                                                       en: "FreeRDP Error Code"),
                                value: errorCode.rawValue))
        }
        return fields
    }

    var previewText: String? {
        if kind == .idea {
            return ideaText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : ideaText
        }
        return fields.map { "\($0.label) · \($0.value)" }.joined(separator: "\n")
    }

    var confirmationMessage: String {
        let details = kind == .idea
            ? UpdateLocalization.text(ru: "Вставьте скопированный текст в форму идеи.",
                                      en: "Paste your copied draft into the idea form.")
            : (previewText ?? "")
        let next = UpdateLocalization.text(
            ru: "GitHub может попросить вас войти. Публикация произойдёт только после отправки формы на GitHub.",
            en: "GitHub may ask you to sign in. Nothing is published until you submit the form on GitHub."
        )
        return details + "\n\n" + next
    }

    @discardableResult
    func openForm(confirmed: Bool, using open: (URL) -> Void) -> Bool {
        guard confirmed else { return false }
        var destination = URLComponents()
        destination.scheme = "https"
        destination.host = "github.com"
        destination.path = "/PastFly/Selective-Remote/issues/new"
        destination.queryItems = [URLQueryItem(name: "template", value: kind.template)] +
            fields.map { URLQueryItem(name: $0.id, value: $0.value) }
        destination.percentEncodedQuery = destination.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = destination.url else { return false }
        open(url)
        return true
    }
}

@MainActor
final class SelectiveRemoteFeedbackIdeaDraft: ObservableObject {
    @Published var text = ""
}

// The language switch recreates the SwiftUI subtree. Keep the opt-in alive
// for this presentation only, never for the next report.
@MainActor
final class SelectiveRemoteFeedbackReport: ObservableObject {
    @Published var errorCode: SelectiveRemoteFeedbackErrorCode?
}

struct SelectiveRemoteFeedbackView: View {
    let kind: SelectiveRemoteFeedbackKind
    @ObservedObject var ideaDraft: SelectiveRemoteFeedbackIdeaDraft
    @ObservedObject var report: SelectiveRemoteFeedbackReport
    let onClose: @MainActor () -> Void

    @Environment(\.openURL) private var openURL
    @State private var reviewedDraft: SelectiveRemoteFeedbackDraft?
    @State private var confirming = false
    @State private var couldNotOpenBrowser = false
    @State private var copyStatus: String?

    private var draft: SelectiveRemoteFeedbackDraft {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return .init(
            kind: kind,
            version: "\(AppBuildInfo.version) (\(AppBuildInfo.build))",
            macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            errorCode: report.errorCode,
            ideaText: kind == .idea ? ideaDraft.text : ""
        )
    }

    // LaunchServices can deliver the browser result off the main actor.
    nonisolated static func browserCompletion(
        _ update: @escaping @MainActor (Bool) -> Void
    ) -> @Sendable (Bool) -> Void {
        { accepted in
            Task { @MainActor in
                update(accepted)
            }
        }
    }

    var body: some View {
        let currentDraft = draft
        VStack(alignment: .leading, spacing: 14) {
            if kind == .bug {
                Picker(UpdateLocalization.text(ru: "Код FreeRDP", en: "FreeRDP Code"),
                       selection: $report.errorCode) {
                    Text(UpdateLocalization.text(ru: "Без кода", en: "No Code"))
                        .tag(SelectiveRemoteFeedbackErrorCode?.none)
                    ForEach(SelectiveRemoteFeedbackErrorCode.allCases, id: \.self) { code in
                        Text(code.rawValue).tag(Optional(code))
                    }
                }
                .pickerStyle(.menu)
                GroupBox(UpdateLocalization.text(ru: "Поля формы GitHub", en: "GitHub Form Fields")) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(currentDraft.fields) { field in
                            let value = Text(field.value).textSelection(.enabled)
                            ViewThatFits(in: .horizontal) {
                                LabeledContent(field.label) { value }
                                    .fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(field.label)
                                    value.fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .padding(4)
                }
            } else {
                let label = UpdateLocalization.text(ru: "Текст идеи", en: "Idea Draft")
                GroupBox(label) {
                    TextEditor(text: $ideaDraft.text)
                        .font(.body)
                        .frame(minHeight: 90)
                        .accessibilityLabel(label)
                }
            }

            HStack(spacing: 10) {
                Button(UpdateLocalization.text(ru: "Скопировать данные", en: "Copy Details"),
                       systemImage: "doc.on.doc") {
                    guard let preview = currentDraft.previewText else { return }
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    copyStatus = pasteboard.setString(preview, forType: .string)
                        ? UpdateLocalization.text(ru: "Скопировано", en: "Copied")
                        : UpdateLocalization.text(ru: "Не удалось скопировать", en: "Could Not Copy")
                }
                .disabled(currentDraft.previewText == nil)
                .accessibilityIdentifier("feedback.preview.copy")
                if kind == .idea {
                    Button(UpdateLocalization.text(ru: "Удалить черновик", en: "Clear Draft"), role: .destructive) {
                        ideaDraft.text = ""
                    }
                    .disabled(ideaDraft.text.isEmpty)
                    .accessibilityIdentifier("feedback.idea.clear")
                }
                if let copyStatus {
                    Text(copyStatus).foregroundStyle(.secondary)
                }
            }

            Text(kind == .bug
                 ? UpdateLocalization.text(ru: "Заполните и отправьте форму на GitHub.",
                                           en: "Complete and submit the form on GitHub.")
                 : UpdateLocalization.text(ru: "Скопируйте текст и вставьте его в форму GitHub.",
                                           en: "Copy your draft and paste it into the GitHub form."))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), role: .cancel, action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button(UpdateLocalization.text(ru: "Открыть форму GitHub…", en: "Open GitHub Form…")) {
                    reviewedDraft = currentDraft
                    confirming = true
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("feedback.preview.continue")
            }
        }
        .padding(20)
        .frame(minWidth: 480, minHeight: 260)
        .onChange(of: currentDraft.previewText) { _, _ in copyStatus = nil }
        .confirmationDialog(
            UpdateLocalization.text(ru: "Открыть форму в браузере?", en: "Open the Form in Your Browser?"),
            isPresented: $confirming,
            titleVisibility: .visible,
            presenting: reviewedDraft
        ) { reviewed in
            Button(UpdateLocalization.text(ru: "Открыть в браузере", en: "Open in Browser")) {
                let prepared = reviewed.openForm(confirmed: true) { url in
                    openURL(url, completion: Self.browserCompletion { accepted in
                        if accepted {
                            onClose()
                        } else {
                            couldNotOpenBrowser = true
                        }
                    })
                }
                if !prepared { couldNotOpenBrowser = true }
            }
            Button(UpdateLocalization.text(ru: "Отмена", en: "Cancel"), role: .cancel) {}
        } message: { reviewed in
            Text(reviewed.confirmationMessage)
        }
        .alert(UpdateLocalization.text(ru: "Не удалось открыть браузер", en: "Could Not Open the Browser"),
               isPresented: $couldNotOpenBrowser) {
            Button("OK", role: .cancel) {}
        }
    }
}
