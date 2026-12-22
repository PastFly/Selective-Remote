// Compiled in the same temporary source file as the private controller by test-recovery-panel.sh.
@main
private struct RecoveryPanelTest {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let app = root.appendingPathComponent("Selective Remote.app")
        let work = root.appendingPathComponent(".selective-remote-update.test")
        let identity = FileIdentity(at: app).directoryID!
        let expected = work.appendingPathComponent("Expected")
        try (identity + "\n").write(to: expected, atomically: false, encoding: .utf8)
        let requirement = CommandLine.arguments[2]
        for lang in ["ru", "en"] {
            let pending = PendingUpdate([app.path, app.path, work.path, requirement, requirement, lang, identity])!
            precondition(pending.canLaunch() && !pending.started())
            let controller = RecoveryController(update: pending)
            try controller.checkPanel(language: lang, expected: expected)
        }
    }
}

extension RecoveryController {
    @MainActor fileprivate func checkPanel(language: String, expected: URL) throws {
        let backup = expected.deletingLastPathComponent().appendingPathComponent("Previous.app")
        let before = FileIdentity(at: backup).directoryID!
        pollLaunch()
        precondition(window == nil)
        launchDeadline = .distantPast
        pollLaunch()
        let panel = window!
        defer { panel.orderOut(nil) }
        precondition(detail.stringValue == LaunchNotice.waiting.text(russian: update.russian))
        precondition(!showInstalledAppButton.isHidden && restoreButton.isEnabled)
        for failed in [false, true] {
            showLaunchNotice(failed: failed)
            let notice: LaunchNotice = failed ? .failed : .waiting
            pollLaunch()
            precondition(detail.stringValue == notice.text(russian: update.russian))
            precondition(!detail.stringValue.contains("Gatekeeper"))
            precondition(!showInstalledAppButton.isHidden)
            precondition(showInstalledAppButton.title == (language == "ru" ? "Показать в «Программах»" : "Show in Applications"))
            for width in [420, 450, 620] {
                for dark in [false, true] {
                    panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    panel.setContentSize(NSSize(width: width, height: 280))
                    panel.layoutIfNeeded()
                    let view = panel.contentView!
                    view.layoutSubtreeIfNeeded()
                    for button in [showInstalledAppButton, restoreButton, retryButton] {
                        precondition(button.isEnabled && !button.isHidden)
                        precondition(button.action != nil && !button.accessibilityIdentifier().isEmpty)
                        precondition(view.bounds.contains(button.convert(button.bounds, to: view)))
                        precondition(button.bounds.width >= button.intrinsicContentSize.width - 1)
                    }
                    precondition(detail.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: detail.bounds.width, height: 1000)).height <= detail.bounds.height + 1)
                    if let out = ProcessInfo.processInfo.environment["SR_PANEL_CAPTURE"] {
                        view.wantsLayer = true
                        view.layer?.backgroundColor = (dark ? NSColor.darkGray : NSColor.white).cgColor
                        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                        view.cacheDisplay(in: view.bounds, to: rep)
                        let image = NSImage(size: view.bounds.size)
                        image.lockFocus()
                        (dark ? NSColor.darkGray : NSColor.white).setFill()
                        view.bounds.fill()
                        rep.draw(in: view.bounds)
                        image.unlockFocus()
                        let rendered = NSBitmapImageRep(data: image.tiffRepresentation!)!
                        let name = "\(language)-\(width)-\(dark)-\(failed).png"
                        try rendered.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
                    }
                }
            }
        }
        let receipt = try Data(contentsOf: expected)
        try Data("wrong\n".utf8).write(to: expected)
        revealInstalledApp()
        precondition(showInstalledAppButton.isHidden)
        for failed in [true, false] {
            showLaunchNotice(failed: failed)
            precondition(showInstalledAppButton.isHidden && detail.stringValue == LaunchNotice.unavailable.text(russian: update.russian))
        }
        try receipt.write(to: expected)
        diskRestored = true
        restore()
        revealInstalledApp()
        precondition(FileIdentity(at: backup).directoryID == before)
        print("PASS", language, "waiting, failed, unverifiable, already restored; 3 widths × 2 appearances")
    }
}
