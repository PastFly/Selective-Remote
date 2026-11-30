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
        ]
        for (name, lifecycle) in states {
            for english in [false, true] {
                for scheme in [ColorScheme.light, .dark] {
                    for width in [220, 280, 360] {
                        let view = VStack(alignment: .leading, spacing: 11) {
                            HStack {
                                Text("Selective Remote").font(.headline)
                                Spacer()
                                Image(systemName: "bell")
                                Image(systemName: "paintpalette")
                            }
                            CloudSyncServiceBlockView(
                                lifecycle: lifecycle,
                                english: english,
                                cloudSessionAvailable: true,
                                onCloud: {},
                                onSync: {}
                            )
                            .frame(width: CGFloat(width - 24))
                        }
                        .padding(12)
                        .frame(width: CGFloat(width), height: 115)
                        .environment(\.colorScheme, scheme)
                        let hosting = NSHostingView(rootView: view)
                        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 115)
                        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                                              backing: .buffered, defer: false)
                        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                        window.contentView = hosting
                        window.layoutIfNeeded()
                        hosting.layoutSubtreeIfNeeded()
                        let bitmap = try #require(NSBitmapImageRep(
                            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 115,
                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                            isPlanar: false, colorSpaceName: .deviceRGB,
                            bytesPerRow: 0, bitsPerPixel: 0
                        ))
                        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                        let panelPixel = try #require(bitmap.colorAt(x: width / 2, y: 57))
                        #expect(panelPixel.alphaComponent > 0, "\(name), \(english), \(scheme), \(width)")
                        if let output {
                            let filename = "\(name)-\(english ? "en" : "ru")-\(scheme == .dark ? "graphite" : "light")-\(width).png"
                            let url = URL(fileURLWithPath: output).appending(path: filename)
                            let png = try #require(bitmap.representation(using: .png, properties: [:]))
                            try png.write(to: url)
                        }
                    }
                }
            }
        }
    }

    @Test("Service block height is stable across sync states")
    func stableHeight() {
        let states: [SyncLifecycle] = [.synced, .syncing, .unknown, .setupRequired, .initialDownloadRequired, .error, .conflict, .security]
        let heights = states.map { lifecycle in
            NSHostingView(rootView: CloudSyncServiceBlockView(
                lifecycle: lifecycle,
                english: false,
                cloudSessionAvailable: true,
                onCloud: {},
                onSync: {}
            ).frame(width: 220)).fittingSize.height
        }
        #expect(heights.allSatisfy { abs($0 - heights[0]) < 0.5 })
    }
}
