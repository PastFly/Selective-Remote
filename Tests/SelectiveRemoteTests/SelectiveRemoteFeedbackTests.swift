import Foundation
import Testing
@testable import SelectiveRemote

@Suite("GitHub feedback form handoff")
struct SelectiveRemoteFeedbackTests {
    @Test("Bug reports open the existing template with only the reviewed metadata")
    func bugDraft() throws {
        let draft = SelectiveRemoteFeedbackDraft(
            kind: .bug, version: "0.32.16 (187) + QA", macOS: "26.6.2", errorCode: nil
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
            .init(name: "version", value: "0.32.16 (187) + QA"),
            .init(name: "macos", value: "26.6.2")
        ])
    }

    @Test("No handoff occurs before approval and an opted-in error code matches the preview")
    func confirmationAndCode() throws {
        let draft = SelectiveRemoteFeedbackDraft(kind: .bug, version: "0.32.16", macOS: "26.6.2",
                                                errorCode: .cancelled)
        var destinations: [URL] = []
        #expect(!draft.openForm(confirmed: false) { destinations.append($0) })
        #expect(destinations.isEmpty)
        #expect(draft.openForm(confirmed: true) { destinations.append($0) })
        let request = try #require(destinations.first)
        let fields = try #require(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(destinations.count == 1)
        #expect(fields.dropFirst().map(\.name) == draft.fields.map(\.id))
        #expect(fields.dropFirst().compactMap(\.value) == draft.fields.map(\.value))
        #expect(fields.last == .init(name: "actual", value: "ERRCONNECT_CONNECT_CANCELLED"))
    }

    @Test("Ideas open the existing feature form without diagnostic fields")
    func ideaDraft() throws {
        let draft = SelectiveRemoteFeedbackDraft(kind: .idea, version: "0.32.16", macOS: "26.6.2",
                                                errorCode: .dns)
        var opened: URL?
        #expect(draft.openForm(confirmed: true) { opened = $0 })
        let url = try #require(opened)
        let fields = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(draft.fields.isEmpty)
        #expect(fields == [.init(name: "template", value: "feature_request.yml")])
    }
}
