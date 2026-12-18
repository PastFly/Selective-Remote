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
        let states: [(String, SyncLifecycle)] = [
            ("synced", .synced), ("syncing", .syncing), ("unknown", .unknown), ("setup", .setupRequired),
            ("initialImport", .initialDownloadRequired), ("error", .error), ("conflict", .conflict), ("failClosed", .security),
            ("signedOut", .signedOut), ("offline", .offline),
        ]
        var syncedPixels: [String: Set<Int>] = [:]
        for (name, lifecycle) in states {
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
                        let background = try #require(bitmap.colorAt(x: width - 12, y: 24)?.usingColorSpace(.deviceRGB))
                        var cloudPixels: Set<Int> = []
                        for x in 32..<76 {
                            for y in 12..<36 {
                                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                                    continue
                                }
                                let contrast = abs(pixel.redComponent - background.redComponent)
                                    + abs(pixel.greenComponent - background.greenComponent)
                                    + abs(pixel.blueComponent - background.blueComponent)
                                if contrast > 0.3 {
                                    cloudPixels.insert(y * width + x)
                                }
                            }
                        }
                        let variant = "\(english)-\(scheme)-\(width)"
                        #expect(cloudPixels.count > 20, "\(name), \(variant)")
                        if lifecycle == .synced {
                            syncedPixels[variant] = cloudPixels
                        } else {
                            #expect(cloudPixels != syncedPixels[variant], "\(name) matches Synced, \(variant)")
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

    @Test("Cloud menu stays icon-sized across sync states and languages")
    func stableSize() {
        let states: [SyncLifecycle] = [
            .synced, .syncing, .unknown, .setupRequired, .initialDownloadRequired,
            .error, .conflict, .security, .signedOut, .offline,
        ]
        for english in [false, true] {
            let sizes = states.map { lifecycle in
                NSHostingView(rootView: CloudSyncMenu(
                    lifecycle: lifecycle,
                    english: english,
                    cloudSessionAvailable: lifecycle != .signedOut,
                    onCloud: {},
                    onSync: {}
                )).fittingSize
            }
            #expect(sizes.allSatisfy { abs($0.width - sizes[0].width) < 0.5 })
            #expect(sizes.allSatisfy { abs($0.height - sizes[0].height) < 0.5 })
            #expect(sizes[0].width <= 36)
            #expect(sizes[0].height <= 34)
        }
    }
}
