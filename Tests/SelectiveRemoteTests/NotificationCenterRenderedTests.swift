import AppKit
import SwiftUI
import Testing
import Vision
@testable import SelectiveRemote

@Suite("Notification Center rendered matrix")
@MainActor
struct NotificationCenterRenderedTests {
    // A newly ordered window can have an ID before WindowServer supplies its first frame.
    private func firstFrame<Frame>(_ capture: (TimeInterval) -> Frame?) -> Frame? {
        for delay in [0.03, 0.05, 0.10, 0.20] {
            if let frame = capture(delay) { return frame }
        }
        return nil
    }

    @Test("Frame acquisition stops on the first image and reports persistent unavailability")
    func frameAvailability() {
        var attempts = 0
        let frame = firstFrame { _ -> Int? in
            attempts += 1
            return attempts >= 2 ? attempts : nil
        }
        #expect(frame == 2)
        #expect(attempts == 2)

        attempts = 0
        let missing = firstFrame { _ -> Int? in
            attempts += 1
            return nil
        }
        #expect(missing == nil)
        #expect(attempts == 4)
    }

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
                        defer { window.orderOut(nil) }
                        let name = "\(state)-\(locale.rawValue)-\(scheme == .dark ? "graphite" : "light")-\(width).png"
                        let frame = firstFrame { delay -> CGImage? in
                            RunLoop.main.run(until: Date().addingTimeInterval(delay))
                            window.layoutIfNeeded()
                            hosting.layoutSubtreeIfNeeded()
                            window.displayIfNeeded()
                            guard let id = CGWindowID(exactly: window.windowNumber), id > 0 else { return nil }
                            return CGWindowListCreateImage(
                                .null, .optionIncludingWindow, id, [.boundsIgnoreFraming, .bestResolution]
                            )
                        }
                        let captured = try #require(frame, "WindowServer did not supply a frame for \(name)")
                        let bitmap = NSBitmapImageRep(cgImage: captured)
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
                                #expect(text.contains(english ? "Security" : "Безопасность"), "\(name) has a clipped filter")
                                #expect(text.components(separatedBy: heading).count == 2, "\(text)")
                                #expect(text.contains(english ? "Pending requests: 2" : "Запросов на проверку: 2"), "\(text)")
                                #expect(text.contains(english ? "Clear Notifications" : "Очистить уведомления"), "\(text)")
                            } else {
                                #expect(text.contains(english ? "No items need your attention" : "Нет событий"), "\(text)")
                                #expect(!text.contains(heading), "\(text)")
                            }
                        }
                        if let output {
                            let url = URL(fileURLWithPath: output).appending(path: name)
                            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
                        }
                    }
                }
            }
        }
    }
}
