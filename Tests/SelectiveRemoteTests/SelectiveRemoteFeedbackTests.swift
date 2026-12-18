import Foundation
import Testing
@testable import SelectiveRemote

@Suite("GitHub feedback form handoff")
struct SelectiveRemoteFeedbackTests {
    @Test("Bug reports open the existing template with only the reviewed metadata")
    func bugDraft() throws {
        let draft = SelectiveRemoteFeedbackDraft(
            kind: .bug, version: "0.32.16 (191) + QA", macOS: "26.6.2", errorCode: nil
        )
        var opened: URL?
        #expect(draft.openForm(confirmed: true) { opened = $0 })
        let url = try #require(opened)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "github.com")
        #expect(components.path == "/PastFly/Selective-Remote/issues/new")
        #expect(components.percentEncodedQuery?.contains("%2B") == true)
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
}
