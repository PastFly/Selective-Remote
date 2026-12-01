import AppKit
import XCTest

private enum SmokeError: Error {
    case imageInventoryUnavailable
}

final class OpenDMGSmoke: XCTestCase {
    @MainActor
    private func runningAt(_ appURL: URL, identifier: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath() == appURL
        }
    }

    private func imageIsMounted(_ expected: URL) throws -> Bool {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["info", "-plist"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
            let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let images = result["images"] as? [[String: Any]]
        else { throw SmokeError.imageInventoryUnavailable }
        return images.contains { image in
            guard let path = image["image-path"] as? String,
                let entries = image["system-entities"] as? [[String: Any]]
            else { return false }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath() == expected &&
                entries.contains { $0["mount-point"] is String }
        }
    }

    @MainActor
    func testOpenVerifiedDMGPreservesRunningBuild() throws {
        continueAfterFailure = false
        let appURL = URL(fileURLWithPath: testedAppPath, isDirectory: true).resolvingSymlinksInPath()
        let dmgURL = URL(fileURLWithPath: expectedDMGPath).resolvingSymlinksInPath()
        let bundle = try XCTUnwrap(Bundle(url: appURL), "fixture app bundle unavailable")
        let identifier = try XCTUnwrap(bundle.bundleIdentifier, "fixture identifier unavailable")
        XCTAssertTrue(bundle.infoDictionary?["CFBundleVersion"] as? String == expectedBuild, "unexpected fixture build")
        let initial = runningAt(appURL, identifier: identifier)
        XCTAssertEqual(initial.count, 1, "fixture must already be running")
        XCTAssertEqual(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
            !$0.isTerminated
        }.count, 1, "a second fixture with this app identifier is running")
        let processID = try XCTUnwrap(initial.first?.processIdentifier)
        XCTAssertFalse(try imageIsMounted(dmgURL), "candidate image was already mounted")

        let app = XCUIApplication(url: appURL)
        XCTAssertTrue(app.state == .runningForeground || app.state == .runningBackground, "XCTest did not attach to the existing fixture")
        app.activate()
        XCTAssertTrue(runningAt(appURL, identifier: identifier).first?.processIdentifier == processID, "activation changed the fixture process")

        let openLabel = NSPredicate(format: "label IN %@", ["Open DMG", "Открыть DMG"])
        let updatesLabel = NSPredicate(format: "label IN %@", ["Updates", "Обновления"])
        let openDMG = app.buttons.matching(openLabel).firstMatch
        if !openDMG.exists {
            let indicatorLabel = NSPredicate(format: "label IN %@", [
                "Update \(candidateVersion)", "Обновление \(candidateVersion)",
                "Update \(candidateVersion) is available", "Доступно обновление \(candidateVersion)"
            ])
            let indicator = app.buttons.matching(indicatorLabel).firstMatch
            if indicator.waitForExistence(timeout: 4), indicator.isHittable {
                indicator.click()
                _ = openDMG.waitForExistence(timeout: 3)
            }
        }
        if !openDMG.exists {
            app.typeKey(",", modifierFlags: .command)
            let controls = app.descendants(matching: .any).matching(updatesLabel)
            let settingsDeadline = Date().addingTimeInterval(6)
            while !openDMG.exists && Date() < settingsDeadline {
                let updates = controls.allElementsBoundByIndex.first {
                    ($0.elementType == .button || $0.elementType == .radioButton || $0.elementType == .tab || $0.elementType == .menuItem) && $0.isHittable
                }
                if let updates {
                    updates.click()
                    break
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        if !openDMG.isHittable {
            let updateWindow = app.windows.matching(updatesLabel).firstMatch
            let scroll = (updateWindow.exists ? updateWindow : app.windows.firstMatch).scrollViews.firstMatch
            if scroll.exists, scroll.isHittable {
                for _ in 0..<4 where !openDMG.isHittable {
                    scroll.scroll(byDeltaX: 0, deltaY: -280)
                }
            }
        }
        XCTAssertTrue(openDMG.waitForExistence(timeout: 8), "Open DMG control was not on the active update surface")
        XCTAssertTrue(openDMG.isHittable, "Open DMG was not interactable")
        let installLabel = NSPredicate(format: "label IN %@", ["Install and Restart", "Установить и перезапустить"])
        XCTAssertFalse(app.buttons.matching(installLabel).firstMatch.exists, "Community offered in-app installation")
        openDMG.click()

        let deadline = Date().addingTimeInterval(12)
        var mounted = false
        repeat {
            mounted = try imageIsMounted(dmgURL)
            if !mounted { Thread.sleep(forTimeInterval: 0.3) }
        } while !mounted && Date() < deadline
        XCTAssertTrue(mounted, "verified candidate disk image did not mount")
        XCTAssertTrue(runningAt(appURL, identifier: identifier).first?.processIdentifier == processID, "Open DMG changed the fixture process")
        print("OPEN_DMG_UI_OK same_process=true verified_download_mounted=true")
    }
}
