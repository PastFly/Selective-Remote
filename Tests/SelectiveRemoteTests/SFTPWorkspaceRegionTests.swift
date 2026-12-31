import AppKit
import SwiftUI
import Testing
@testable import SelectiveRemote

private struct RegionMarker: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(name)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

@MainActor
@Test("A compact SFTP pane cannot draw into the transfer heading or cover the queue")
func sftpWorkspaceTransferRegions() throws {
    // Match the compact switcher and pane minimum without loading a home
    // directory, starting a session or scheduling actual transfers.
    func pane() -> some View {
        VStack(spacing: 0) {
            // With large controls the real header and toolbar use 226 points
            // above the list and the status uses another 28 below it.
            Color.clear.frame(height: 226)
                .background(RegionMarker(name: "header"))
            List(0..<20, id: \.self) { row in Text("fixture-\(row)") }
                .frame(minHeight: 160)
                .background(RegionMarker(name: "files"))
            Color.clear.frame(height: 28)
        }
    }

    func fixture(count: Int, expanded: Bool) -> some View {
        SFTPWorkspaceRegions { compact in
            if compact {
                VStack(spacing: 8) {
                    Color.clear.frame(height: 30).background(RegionMarker(name: "picker"))
                    pane().frame(minHeight: 360)
                }
            } else {
                HSplitView {
                    pane().frame(minWidth: 420)
                    pane().frame(minWidth: 420)
                }
            }
        } transfers: { limit in
            if count > 0 {
                DisclosureGroup(isExpanded: .constant(expanded)) {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(0..<count, id: \.self) { i in Text("transfer-\(i)").frame(height: 100) }
                        }
                    }
                    .frame(maxHeight: limit)
                    .background(RegionMarker(name: "queue"))
                } label: {
                    Label("Transfers", systemImage: "arrow.up.arrow.down.circle")
                        .font(.headline)
                        .background(RegionMarker(name: "heading"))
                }
            }
        }
        .controlSize(.large)
    }

    func frames(_ view: NSView, named name: String, in root: NSView) -> [CGRect] {
        if view.identifier?.rawValue == name, !view.bounds.isEmpty {
            let rect = view.convert(view.bounds, to: root)
            if let scroll = view.enclosingScrollView {
                return [rect.intersection(scroll.convert(scroll.bounds, to: root))]
            }
            return [rect]
        }
        return view.subviews.flatMap { frames($0, named: name, in: root) }
    }

    for count in [3, 0, 1, 18] {
        for expanded in count == 0 ? [false] : [true, false] {
            let host = NSHostingView(rootView: fixture(count: count, expanded: expanded))
            host.sizingOptions = []
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 690, height: 500),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            for (width, height) in [(690, 500), (690, 440), (690, 725), (1180, 500), (690, 500)] {
                window.setContentSize(NSSize(width: width, height: height))
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                var minimumHeaderY: CGFloat = 0
                if width < 1100 {
                    let picker = try #require(frames(host, named: "picker", in: host).first)
                    #expect(picker.minY >= 0 && picker.height == 30)
                    minimumHeaderY = picker.maxY + 8
                }
                let headers = frames(host, named: "header", in: host)
                #expect(headers.count == (width < 1100 ? 1 : 2))
                for header in headers {
                    #expect(header.minY >= minimumHeaderY)
                    #expect(header.height == 226)
                }
                let files = frames(host, named: "files", in: host)
                #expect(files.count == (width < 1100 ? 1 : 2))
                let heading = frames(host, named: "heading", in: host)
                let queue = frames(host, named: "queue", in: host)
                #expect(heading.count == (count > 0 ? 1 : 0))
                #expect(queue.count == (expanded ? 1 : 0))
                for list in files {
                    #expect(list.height >= 52)
                    if let label = heading.first {
                        #expect(label.minY >= list.maxY + 8, "\(width)x\(height), \(count) transfers")
                        #expect(host.bounds.contains(label))
                    }
                    if let area = queue.first {
                        #expect(area.height >= 80 && area.height <= 220)
                        if count >= 3 && height == 725 { #expect(area.height == 220) }
                        #expect(area.minY >= list.maxY + 8)
                        #expect(host.bounds.contains(area))
                    }
                }
            }
        }
    }
}
