import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

@Suite("Worksets preview")
@MainActor
struct WorksetsRenderedTests {
    @Test("Switching, resizing and repairing a workset never dispatch a connection")
    func previewWithoutSideEffects() throws {
        _ = NSApplication.shared
        let domain = "SelectiveRemoteTests.Worksets.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = WorksetStore(defaults: defaults)
        var ssh = ConnectionProfile(connectionType: .ssh)
        ssh.friendlyName = "Build"
        ssh.host = "build.example.invalid"
        let first = try store.save(
            id: nil, name: "Build", entries: [.init(profileID: ssh.id, kind: .ssh), .init(profileID: ssh.id, kind: .sftp)]
        )
        let second = try store.save(
            id: nil, name: "Archive", entries: [.init(profileID: UUID(), kind: .rdp)]
        )
        var opened: [WorksetEntry] = []
        var openedHosts = false
        let host = NSHostingView(rootView: WorksetsView(
            store: store, profiles: [ssh], openHosts: { openedHosts = true }, openEntry: { opened.append($0) }
        ))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 880, height: 520),
                            styleMask: [.titled, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        defer { panel.close() }

        func tables(in view: NSView) -> [NSTableView] {
            if let table = view as? NSTableView { return [table] }
            return view.subviews.flatMap { tables(in: $0) }
        }
        func render(width: CGFloat) -> [Int] {
            panel.setContentSize(NSSize(width: width, height: 440))
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            #expect(abs(host.bounds.width - width) < 1)
            return tables(in: host).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.numberOfRows).sorted()
        }

        #expect(render(width: 880) == [1, 2])
        store.select(first)
        #expect(render(width: 452) == [2])
        #expect(store.selectedID == first)
        store.sortOrder = .name
        #expect(render(width: 880) == [2, 2])
        #expect(store.ordered.first?.id == second)
        #expect(store.selectedID == first)
        store.toggleFavorite(first)
        store.sortOrder = .favorites
        #expect(render(width: 452) == [2])
        #expect(store.ordered.first?.id == first)
        #expect(store.selectedID == first)
        store.select(second)
        try store.save(id: second, name: "Archive", entries: [.init(profileID: ssh.id, kind: .sftp)])
        #expect(render(width: 880) == [1, 2])
        #expect(store.selectedID == second)
        #expect(opened.isEmpty)
        #expect(!openedHosts)
    }
}
