import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

@Suite("RDP readiness in the host connection bar")
@MainActor
struct RDPReadinessTests {
    @Test("Only a matching saved profile becomes recent after the desktop is ready")
    func savedProfile() {
        var host = ConnectionProfile()
        host.connectionType = .rdp
        host.host = "qa.invalid:3392"
        host.username = "test"
        host.gatewayHost = "gateway.invalid"
        host.gatewayUsername = "test"
        var other = host
        other.id = UUID()
        var session = RDPSessionSummary(
            id: host.id, profileName: host.friendlyName, host: host.host, username: host.username,
            gatewayHost: host.gatewayHost, windowMode: .fullScreen, windowWidth: 1024, windowHeight: 768,
            processIdentifier: 1, startedAt: .distantPast, selectedDisplayIDs: [], phase: .starting,
            logURL: URL(fileURLWithPath: "/dev/null")
        )
        func index(_ profiles: [ConnectionProfile], saved: Bool = true) -> Int? {
            session.connectedProfileIndex(in: profiles, persistsProfileState: saved, gatewayUsername: "test")
        }
        let starting = session
        #expect(index([host]) == nil)
        session.phase = .connected
        let ready = session
        #expect(index([host], saved: false) == nil)
        #expect(index([other]) == nil)
        host.friendlyName = "Renamed"
        #expect(index([other, host]) == 1)
        host.host = "qa.invalid:3391"
        #expect(index([host]) == nil)
        host.host = session.host
        host.gatewayUsername = "changed"
        #expect(index([host]) == nil)
        host.gatewayUsername = "test"
        session.phase = .disconnecting
        #expect(index([host]) == nil)
        #expect(RDPSessionSummary.connectedCount(in: [starting, session]) == 0)
        #expect(RDPSessionSummary.connectedCount(in: [starting, ready, session]) == 1)
    }

    @Test("The host bar marks only established RDP sessions green in both languages and appearances")
    func renderedStatus() throws {
        for (phase, ru, en, color) in [
            (RDPSessionPhase.starting, "Запускается", "Starting", Color.blue),
            (.connected, "Сессия активна", "Session Active", .green),
            (.disconnecting, "Отключается", "Disconnecting", .orange)
        ] {
            for english in [true, false] {
                let badge = HostConnectionStatus.rdp(phase, detail: "QA · RDP 3392", english: english)
                #expect(badge.title == (english ? en : ru))
                #expect(badge.color == color)
                for scheme in [ColorScheme.light, .dark] {
                    let view = badge.padding(.horizontal, 8)
                        .frame(width: 184, height: 54, alignment: .leading)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    host.frame = CGRect(x: 0, y: 0, width: 184, height: 54)
                    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    window.contentView = host
                    window.layoutIfNeeded()
                    host.layoutSubtreeIfNeeded()
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    var hasGreen = false
                    var hasColor = false
                    for x in 0..<(bitmap.pixelsWide / 4) {
                        for y in 0..<bitmap.pixelsHigh {
                            guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                            let (r, g, b) = (pixel.redComponent, pixel.greenComponent, pixel.blueComponent)
                            if max(r, g, b) - min(r, g, b) > 0.25 { hasColor = true }
                            if g > max(r, b) + 0.18 { hasGreen = true }
                        }
                    }
                    #expect(hasColor)
                    #expect(hasGreen == (phase == .connected))
                    if let path = ProcessInfo.processInfo.environment["SR_CAPTURE_RDP_READINESS"] {
                        let name = "\(en)-\(english ? "en" : "ru")-\(scheme).png"
                        let url = URL(fileURLWithPath: path).appending(path: name)
                        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
                    }
                }
            }
        }
    }
}
