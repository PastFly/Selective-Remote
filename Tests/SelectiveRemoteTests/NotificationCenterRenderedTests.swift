import AppKit
import SwiftUI
import Testing
import Vision
@testable import SelectiveRemote

@Suite("Notification Center rendered matrix")
@MainActor
struct NotificationCenterRenderedTests {
    @Test("RU and EN, Light and Graphite, narrow and regular popovers render every v1 state")
    // WindowServer captures the composited SwiftUI layers; view cache/PDF omit text.
    @available(macOS, deprecated: 14)
    func renderedMatrix() throws {
        let suite = "SelectiveRemoteTests.Notifications.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let language = AppLanguageStore.shared
        let originalLanguage = language.selection
        defer { language.selection = originalLanguage }
        let local = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
        let account = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
        let host = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
        let invitation = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
        let team = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!
        let output = ProcessInfo.processInfo.environment["SR_CAPTURE_NOTIFICATION_MATRIX"]

        for state in ["empty", "device", "invitation", "syncError", "conflict",
                      "failClosed", "hostIdentity", "mixed", "read", "resolved", "grouped", "cleared"] {
            defaults.removePersistentDomain(forName: suite)
            let center = MacNotificationCenter(defaults: defaults, installationID: local)
            if ["device", "invitation", "syncError", "conflict", "failClosed",
                "mixed", "read", "resolved", "grouped", "cleared"].contains(state) {
                center.setAccount(account)
            }
            if ["hostIdentity", "mixed"].contains(state) {
                center.observeHostIdentity(profileID: host)
            }
            if ["device", "mixed", "read", "resolved"].contains(state) {
                center.reconcileDevices([host])
            }
            if ["grouped", "cleared"].contains(state) {
                center.reconcileDevices([host, invitation])
            }
            if state == "cleared" {
                center.clear()
            }
            if ["invitation", "mixed"].contains(state) {
                center.reconcileInvitations([(id: invitation, teamID: team)])
            }
            if ["syncError", "conflict", "failClosed", "mixed"].contains(state) {
                let sync = SyncPresentationStore()
                if state == "failClosed" {
                    sync.recordTeamReport(.init(scannedVaults: 1, rotations: 1))
                    center.applySyncSnapshot(sync.team)
                } else {
                    sync.recordPersonalFailure(state == "syncError" ? .unknownFailure : .conflict)
                    center.applySyncSnapshot(sync.personal)
                }
            }
            if state == "read", let id = center.items.first?.id {
                center.markRead(id)
            }
            if state == "resolved" {
                center.reconcileDevices([])
            }
            for locale in [AppLanguage.russian, .english] {
                language.selection = locale
                for scheme in [ColorScheme.light, .dark] {
                    for width in [320, 390] {
                        let view = NotificationCenterView(center: center, onOpen: { _ in })
                            .preferredColorScheme(scheme)
                        let hosting = NSHostingView(rootView: view)
                        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 530)
                        let window = NSWindow(contentRect: hosting.frame,
                                              styleMask: [.borderless], backing: .buffered, defer: false)
                        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                        window.contentView = hosting
                        window.makeKeyAndOrderFront(nil)
                        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                        window.layoutIfNeeded()
                        hosting.layoutSubtreeIfNeeded()
                        let captured = try #require(CGWindowListCreateImage(
                            .null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                            [.boundsIgnoreFraming, .bestResolution]
                        ))
                        let bitmap = NSBitmapImageRep(cgImage: captured)
                        window.orderOut(nil)
                        #expect(bitmap.colorAt(x: width / 2, y: 35) != nil)
                        if ["grouped", "cleared"].contains(state) {
                            let english = locale.usesEnglish
                            let recognition = VNRecognizeTextRequest()
                            recognition.recognitionLevel = .accurate
                            recognition.recognitionLanguages = [english ? "en-US" : "ru-RU"]
                            try VNImageRequestHandler(cgImage: captured).perform([recognition])
                            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                                .joined(separator: " ")
                            let heading = english ? "Devices awaiting review" : "Устройства ожидают проверки"
                            if state == "grouped" {
                                #expect(text.components(separatedBy: heading).count == 2, "\(text)")
                                #expect(text.contains(english ? "Pending requests: 2" : "Запросов на проверку: 2"), "\(text)")
                                #expect(text.contains(english ? "Clear Notifications" : "Очистить уведомления"), "\(text)")
                            } else {
                                #expect(text.contains(english ? "No items need your attention" : "Нет событий"), "\(text)")
                                #expect(!text.contains(heading), "\(text)")
                            }
                        }
                        if let output {
                            let name = "\(state)-\(locale.rawValue)-\(scheme == .dark ? "graphite" : "light")-\(width).png"
                            let url = URL(fileURLWithPath: output).appending(path: name)
                            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
                        }
                    }
                }
            }
        }
    }
}
