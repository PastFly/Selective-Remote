import AppKit
import SwiftUI

@MainActor
struct SettingsWindowCloseGuard: NSViewRepresentable {
    let preventsClosing: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView(frame: .zero)
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: WindowView, context: Context) {
        nsView.preventsClosing = preventsClosing
    }

    static func dismantleNSView(_ nsView: WindowView, coordinator: Coordinator) {
        nsView.coordinator = nil
        coordinator.restore()
    }

    final class WindowView: NSView {
        weak var coordinator: Coordinator?
        var preventsClosing = false {
            didSet { coordinator?.update(window: window, preventsClosing: preventsClosing) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            if let window {
                enableResizing(in: window)
                center.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                   name: NSWindow.didBecomeKeyNotification, object: window)
            }
            coordinator?.update(window: window, preventsClosing: preventsClosing)
        }

        @objc private func windowBecameKey(_ notification: Notification) {
            // Settings can reapply its fixed style as SwiftUI first presents the window.
            DispatchQueue.main.async { [weak self, weak window = notification.object as? NSWindow] in
                guard let self, let window, self.window === window else { return }
                self.enableResizing(in: window)
                self.coordinator?.update(window: window, preventsClosing: self.preventsClosing)
            }
        }

        private func enableResizing(in window: NSWindow) {
            if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
        }
    }

    @MainActor
    final class Coordinator {
        private weak var blockedWindow: NSWindow?
        private var preserveDisabledButton = false

        func update(window: NSWindow?, preventsClosing: Bool) {
            if blockedWindow !== window || !preventsClosing { restore() }
            guard preventsClosing, let window, window.styleMask.contains(.closable) else { return }

            if blockedWindow == nil {
                blockedWindow = window
                // AppKit manages the parent button while a sheet is attached.
                preserveDisabledButton = window.attachedSheet == nil
                    && window.standardWindowButton(.closeButton)?.isEnabled == false
            }
            window.styleMask.remove(.closable)
        }

        func restore() {
            guard let window = blockedWindow else { return }
            blockedWindow = nil
            window.styleMask.insert(.closable)
            if preserveDisabledButton {
                window.standardWindowButton(.closeButton)?.isEnabled = false
            }
        }
    }
}
