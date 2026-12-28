import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

@MainActor
@Test("The terminal inspector localizes catalog text without changing command bytes or identities")
func terminalCatalogLanguage() throws {
    let ru = Locale(identifier: "ru_RU")
    let en = Locale(identifier: "en_US")
    let russian = TerminalWorkspaceInspector.catalogEntries(locale: ru, normalizedQuery: "")
    let english = TerminalWorkspaceInspector.catalogEntries(locale: en, normalizedQuery: "")
    #expect(russian.count == 320)
    #expect(Set(russian.map(\.id)).count == russian.count)
    #expect(english.map(\.id) == russian.map(\.id))
    #expect(english.map { Array($0.command.utf8) } == russian.map { Array($0.command.utf8) })
    #expect(english.allSatisfy { !$0.description.isEmpty && !$0.category.isEmpty })
    #expect(english.allSatisfy { ($0.category + $0.description).range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil })
    let status = TerminalWorkspaceInspector.catalogEntries(locale: en, normalizedQuery: "service status")
    #expect(status.contains { $0.command == "sudo systemctl status " && $0.category == "Services" })
    let ssh = try #require(status.first { $0.command == "systemctl status ssh --no-pager" })
    #expect(ssh.id == "SSH и безопасность::systemctl status ssh --no-pager")
    #expect(ssh.category == "SSH and security")
    #expect(ssh.description == "Show the SSH service status on Debian or Ubuntu")
    let restored = TerminalWorkspaceInspector.catalogEntries(locale: ru, normalizedQuery: "состояние ssh-службы")
    #expect(restored.contains { $0.id == ssh.id && $0.description == "Показать состояние SSH-службы Debian/Ubuntu" })
}

@MainActor
@Test("Forwarding titles use the full cell width at both grid minima in Russian and English")
func forwardingSummaryRendered() throws {
    func titles(in view: NSView) -> [NSView] {
        if view.identifier?.rawValue == "tunnels.summary.title" { return [view] }
        return view.subviews.flatMap { titles(in: $0) }
    }
    for english in [false, true] {
        let locale = Locale(identifier: english ? "en_US" : "ru_RU")
        let entries = TerminalWorkspaceInspector.catalogEntries(locale: locale, normalizedQuery: "status")
            .filter { ["systemctl status ssh --no-pager", "sudo systemctl status "].contains($0.command) }
        try #require(entries.count == 2)
        for scheme in [ColorScheme.light, .dark] {
            let view = VStack(alignment: .leading, spacing: 12) {
                ForEach([true, false], id: \.self) { compact in
                    ForwardingManagerView.summary(.init(items: []), compact: compact, english: english)
                        .frame(width: compact ? 536 : 656)
                }
                ForEach(entries) { entry in
                    TerminalWorkspaceInspector.commandLabel(
                        command: entry.command, description: entry.description, category: entry.category
                    )
                    .frame(width: 300)
                }
            }
            .frame(width: 700, height: 380)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.locale, locale)
            .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 700, height: 380)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
#if DEBUG
            let labels = titles(in: host).filter { $0.bounds.width > 0 }
            #expect(labels.count == 8)
            for label in labels {
                let rect = label.convert(label.bounds, to: host)
                #expect(rect.width >= 104 && rect.height >= 27)
                #expect(host.bounds.contains(rect))
            }
#endif
            if let folder = ProcessInfo.processInfo.environment["TERMINAL_LABELS_FIXTURE_OUTPUT"] {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let file = "\(english ? "en" : "ru")-\(scheme == .dark ? "dark" : "light").png"
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file), options: .withoutOverwriting)
            }
        }
    }
}
