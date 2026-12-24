import AppKit
import Dispatch
import Foundation
import SwiftUI
import Testing
@testable import SelectiveRemote

@Suite("GitHub feedback form handoff")
struct SelectiveRemoteFeedbackTests {
    @Test("Settings Help routes both actions to the shared feedback window")
    func settingsHelpRoutesToFeedback() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let settings = try String(contentsOf: repo.appending(path: "Sources/SelectiveRemote/UpdateExperienceView.swift"),
                                  encoding: .utf8)
        let app = try String(contentsOf: repo.appending(path: "Sources/SelectiveRemote/SelectiveRemoteApp.swift"),
                             encoding: .utf8)
        #expect(settings.contains(#".tag("help")"#))
        #expect(settings.contains(#"UpdateLocalization.text(ru: "Помощь", en: "Help")"#))
        #expect(settings.contains("showFeedback(.bug)"))
        #expect(settings.contains("showFeedback(.idea)"))
        #expect(app.contains("showFeedback: appDelegate.showFeedbackWindow"))
    }

    @Test("Bug reports open the existing template with only the reviewed metadata")
    func bugDraft() throws {
        let draft = SelectiveRemoteFeedbackDraft(
            kind: .bug, version: "0.32.16 (191) + QA", macOS: "26.6.2", errorCode: nil,
            ideaText: "Synthetic: host.invalid qa-login qa-password qa-vault /qa/local/path raw-log"
        )
        var opened: URL?
        #expect(draft.openForm(confirmed: true) { opened = $0 })
        let url = try #require(opened)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "github.com")
        #expect(components.path == "/PastFly/Selective-Remote/issues/new")
        #expect(components.percentEncodedQuery?.contains("%2B") == true)
        #expect(draft.previewText?.contains(draft.ideaText) == false)
        #expect(components.queryItems == [
            .init(name: "template", value: "bug_report.yml"),
            .init(name: "version", value: "0.32.16 (191) + QA"),
            .init(name: "macos", value: "26.6.2")
        ])
    }

    @Test("Opted-in code fills the diagnostic input and leaves the behavior field for the reporter")
    func diagnosticCode() throws {
        let draft = SelectiveRemoteFeedbackDraft(kind: .bug, version: "0.32.16", macOS: "26.6.2",
                                                errorCode: .cancelled)
        var opened: URL?
        #expect(draft.openForm(confirmed: true) { opened = $0 })
        let request = try #require(opened)
        let fields = try #require(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(fields.map(\.name) == ["template", "version", "macos", "diagnostic_code"])
        #expect(fields.dropFirst().map(\.name) == draft.fields.map(\.id))
        #expect(fields.dropFirst().compactMap(\.value) == draft.fields.map(\.value))
        #expect(fields.last == .init(name: "diagnostic_code", value: "ERRCONNECT_CONNECT_CANCELLED"))
    }

    @Test("The clipboard payload contains only the displayed values in preview order")
    func copyText() {
        let version = UpdateLocalization.text(ru: "Версия приложения", en: "App Version")
        let code = UpdateLocalization.text(ru: "Код ошибки FreeRDP", en: "FreeRDP Error Code")
        let basic = "\(version) · 0.32.16 (191)\nmacOS · 26.6.2"
        let withoutCode = SelectiveRemoteFeedbackDraft(kind: .bug, version: "0.32.16 (191)", macOS: "26.6.2",
                                                      errorCode: nil)
        let withCode = SelectiveRemoteFeedbackDraft(kind: .bug, version: withoutCode.version, macOS: withoutCode.macOS,
                                                   errorCode: .dns)
        #expect(withoutCode.previewText == basic)
        #expect(withCode.previewText == basic + "\n\(code) · ERRCONNECT_DNS_NAME_NOT_FOUND")
    }

    @Test("Cancelling confirmation does not open a browser")
    func cancelledHandoff() {
        let draft = SelectiveRemoteFeedbackDraft(kind: .bug, version: "0.32.16", macOS: "26.6.2",
                                                errorCode: .cancelled)
        var opened: URL?
        #expect(!draft.openForm(confirmed: false) { opened = $0 })
        #expect(opened == nil)
    }

    @Test("Ideas open the existing feature form without diagnostic fields")
    func ideaDraft() throws {
        var draft = SelectiveRemoteFeedbackDraft(kind: .idea, version: "0.32.16", macOS: "26.6.2",
                                                errorCode: .dns, ideaText: " \n")
        #expect(draft.previewText == nil)
        let idea = "Keep the selected folder.\nPreserve selection on relaunch. "
        draft.ideaText = idea
        #expect(draft.previewText == idea)
        var opened: URL?
        #expect(draft.openForm(confirmed: true) { opened = $0 })
        let url = try #require(opened)
        let fields = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(draft.fields.isEmpty)
        #expect(fields == [.init(name: "template", value: "feature_request.yml")])
    }

    @Test("Browser completion returns from a background queue to the main actor",
          .timeLimit(.minutes(1)), arguments: [true, false])
    @MainActor
    func browserCompletionFromBackground(accepted: Bool) async {
        let received: Bool = await withCheckedContinuation { continuation in
            let completion = SelectiveRemoteFeedbackView.browserCompletion { result in
                MainActor.preconditionIsolated()
                continuation.resume(returning: result)
            }

            DispatchQueue.global().async {
                #expect(!Thread.isMainThread)
                completion(accepted)
            }
        }
        #expect(received == accepted)
    }

    @Test("Reopening the idea window preserves an unsent multiline draft")
    @MainActor
    func reopeningIdeaWindow() async throws {
        let application = NSApplication.shared
        let delegate = SelectiveRemoteApplicationDelegate()
        delegate.showFeedbackWindow(.idea)
        let window = try #require(application.windows.first { $0.title == SelectiveRemoteFeedbackKind.idea.title })
        defer { window.close() }

        let idea = "Keep the selected folder.\nPreserve selection after a test refresh. "
        let editor = try ideaEditor(in: window)
        editor.insertText(idea, replacementRange: NSRange(location: 0, length: 0))
        #expect(editor.string == idea)
        await Task.yield()

        window.close()
        delegate.showFeedbackWindow(.idea)
        let reopenedEditor = try ideaEditor(in: window)
        #expect(reopenedEditor.string == idea)
    }

    @Test("Refreshing the window title keeps the reviewed code only for the open bug report")
    @MainActor
    func refreshBugReport() throws {
        let delegate = SelectiveRemoteApplicationDelegate()
        delegate.showFeedbackWindow(.bug)
        let window = try #require(NSApplication.shared.windows.first {
            $0.isVisible && $0.title == SelectiveRemoteFeedbackKind.bug.title
        })
        defer { window.close() }
        typealias Controller = NSHostingController<AppAuxiliaryWindowRoot<SelectiveRemoteFeedbackView>>
        let controller = try #require(window.contentViewController as? Controller)
        controller.rootView.content.report.errorCode = .transport
        window.title = "Previous language"
        delegate.refreshAuxiliaryTitles()
        #expect(window.title == SelectiveRemoteFeedbackKind.bug.title)
        #expect(controller.rootView.content.report.errorCode == .transport)
        window.close()
        delegate.showFeedbackWindow(.bug)
        let fresh = try #require(window.contentViewController as? Controller)
        #expect(fresh.rootView.content.report.errorCode == nil)
    }

    @MainActor
    private func ideaEditor(in window: NSWindow) throws -> NSTextView {
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        return try #require(editableTextView(in: root))
    }

    @MainActor
    private func editableTextView(in view: NSView) -> NSTextView? {
        if let editor = view as? NSTextView, editor.isEditable {
            return editor
        }
        return view.subviews.lazy.compactMap { editableTextView(in: $0) }.first
    }
}
