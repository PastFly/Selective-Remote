import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

@Suite("Global Sync status rendered matrix")
@MainActor
struct SyncStatusUtilityRenderedTests {
    @Test("RU/EN, Light/Graphite, narrow/normal/wide render each attention state")
    func matrix() throws {
        let output = ProcessInfo.processInfo.environment["SR_CAPTURE_SYNC_STATUS_MATRIX"]
        let states: [(String, SyncLifecycle, Bool)] = [
            ("synced", .synced, false), ("syncing", .syncing, false), ("retry", .syncing, true),
            ("unknown", .unknown, false), ("setup", .setupRequired, false),
            ("initialImport", .initialDownloadRequired, false), ("error", .error, true),
            ("conflict", .conflict, true), ("failClosed", .security, true),
            ("signedOut", .signedOut, false), ("offline", .offline, false),
        ]
        var syncedPixels: [String: Set<Int>] = [:]
        for (name, lifecycle, expectRed) in states {
            for english in [false, true] {
                for scheme in [ColorScheme.light, .dark] {
                    for width in [220, 280, 360] {
                        let view = HStack(spacing: 6) {
                            Button {} label: {
                                Label(english ? "Settings" : "Настройки", systemImage: "gearshape")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            CloudSyncMenu(
                                lifecycle: lifecycle,
                                hasSyncFailure: expectRed,
                                english: english,
                                cloudSessionAvailable: lifecycle != .signedOut,
                                onCloud: {},
                                onSync: {}
                            )
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .frame(width: CGFloat(width), height: 48)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .preferredColorScheme(scheme)
                        let hosting = NSHostingView(rootView: view)
                        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 48)
                        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                                              backing: .buffered, defer: false)
                        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                        window.contentView = hosting
                        window.layoutIfNeeded()
                        hosting.layoutSubtreeIfNeeded()
                        let bitmap = try #require(NSBitmapImageRep(
                            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 48,
                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                        ))
                        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                        var cloudPixels: Set<Int> = []
                        var failurePixels: Set<Int> = []
                        for x in 32..<76 {
                            for y in 12..<36 {
                                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                                    continue
                                }
                                let r = pixel.redComponent, g = pixel.greenComponent, b = pixel.blueComponent
                                if g > r + 0.18 && g > b + 0.12 {
                                    cloudPixels.insert(y * width + x)
                                }
                                if r > g + 0.18 && r > b + 0.12 {
                                    failurePixels.insert(y * width + x)
                                }
                            }
                        }
                        let variant = "\(english)-\(scheme)-\(width)"
                        if expectRed {
                            #expect(failurePixels.count > 5 && cloudPixels.isEmpty, "\(name), \(variant)")
                        } else {
                            #expect(cloudPixels.count > 5 && failurePixels.isEmpty, "\(name), \(variant)")
                            if lifecycle == .synced {
                                syncedPixels[variant] = cloudPixels
                            } else {
                                #expect(cloudPixels == syncedPixels[variant], "\(name) differs from Synced, \(variant)")
                            }
                        }
                        if let output {
                            let filename = "\(name)-\(english ? "en" : "ru")-\(scheme == .dark ? "graphite" : "light")-\(width).png"
                            let url = URL(fileURLWithPath: output).appending(path: filename)
                            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
                        }
                    }
                }
            }
        }
    }

    @Test("The whole Cloud icon hits the menu, including the edges on either side of the glyph")
    func menuHitArea() throws {
        let host = NSHostingView(rootView: CloudSyncMenu(
            lifecycle: .synced, hasSyncFailure: false, english: false,
            cloudSessionAvailable: true, onCloud: {}, onSync: {}
        ))
        let rect = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        let menu = try #require(host.hitTest(NSPoint(x: rect.midX, y: rect.midY)) as? NSButton)
        #expect(menu.image?.accessibilityDescription == "Cloud")
        for x in [rect.minX + 1, rect.maxX - 1] {
            for y in [rect.minY + 1, rect.maxY - 1] {
                let hitsMenu = host.hitTest(NSPoint(x: x, y: y)) === menu
                #expect(hitsMenu, "Missed Cloud at \(x), \(y)")
            }
        }
    }

    @Test("Cloud menu stays icon-sized across sync states and languages")
    func stableSize() {
        let states: [SyncLifecycle] = [
            .synced, .syncing, .pending, .unknown, .setupRequired, .initialDownloadRequired,
            .error, .conflict, .security, .signedOut, .offline, .disabled, .locked,
        ]
        for english in [false, true] {
            let language = english ? "EN" : "RU"
            for lifecycle in states {
                let size = NSHostingView(rootView: CloudSyncMenu(
                    lifecycle: lifecycle,
                    hasSyncFailure: lifecycle.isFailure,
                    english: english,
                    cloudSessionAvailable: lifecycle != .signedOut,
                    onCloud: {},
                    onSync: {}
                )).fittingSize
                #expect(abs(size.width - 26) < 0.5 && abs(size.height - 24) < 0.5,
                        "\(lifecycle) fits at \(size) in \(language)")
            }
        }
    }
}
