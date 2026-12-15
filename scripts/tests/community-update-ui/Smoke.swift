import AppKit
import XCTest

private enum SmokeError: Error {
    case imageInventoryUnavailable
}

final class CommunityInstallSmoke: XCTestCase {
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
    func testInstallVerifiedUpdateRestartsApp() throws {
        continueAfterFailure = false
        let appURL = URL(fileURLWithPath: testedAppPath, isDirectory: true).resolvingSymlinksInPath()
        let dmgURL = URL(fileURLWithPath: expectedDMGPath).resolvingSymlinksInPath()
        let bundle = try XCTUnwrap(Bundle(url: appURL), "fixture app bundle unavailable")
        let identifier = try XCTUnwrap(bundle.bundleIdentifier, "fixture identifier unavailable")
        XCTAssertEqual(bundle.infoDictionary?["CFBundleVersion"] as? String, expectedBuild)
        let initial = runningAt(appURL, identifier: identifier)
        XCTAssertEqual(initial.count, 1, "fixture must already be running")
        let processID = try XCTUnwrap(initial.first?.processIdentifier)
        XCTAssertFalse(try imageIsMounted(dmgURL), "candidate image was already mounted")

        let app = XCUIApplication(url: appURL)
        XCTAssertTrue(app.state == .runningForeground || app.state == .runningBackground,
                      "XCTest did not attach to the existing fixture")
        app.activate()
        XCTAssertEqual(runningAt(appURL, identifier: identifier).first?.processIdentifier, processID)
        let modalTitle = NSPredicate(format: "label IN %@", ["Обновления Selective Remote", "Selective Remote Updates"])
        XCTAssertFalse(app.alerts.staticTexts.matching(modalTitle).firstMatch.exists,
                       "The old modal update window interrupts the fixture")

        let indicatorLabel = NSPredicate(format: "label IN %@", [
            "Update \(candidateVersion)", "Обновление \(candidateVersion)",
            "Update \(candidateVersion) is available", "Доступно обновление \(candidateVersion)"
        ])
        let indicator = app.buttons.matching(indicatorLabel).firstMatch
        XCTAssertTrue(indicator.waitForExistence(timeout: 12), "Sidebar update indicator was not available")
        XCTAssertTrue(indicator.isHittable, "Sidebar update indicator was not interactable")
        indicator.click()

        let install = app.buttons.matching(NSPredicate(format: "label == %@", expectedInstallLabel)).firstMatch
        XCTAssertTrue(install.waitForExistence(timeout: 12), "Install control was not on the sidebar update surface")
        XCTAssertTrue(install.isHittable, "Install control was not interactable")
        install.click()

        let deadline = Date().addingTimeInterval(45)
        var replacementPID: pid_t?
        repeat {
            let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
            if let replacementInfo = NSDictionary(contentsOf: infoURL),
               (replacementInfo["SelectiveRemoteReleaseVersion"] as? String ??
                replacementInfo["CFBundleShortVersionString"] as? String) == candidateVersion,
               replacementInfo["CFBundleVersion"] as? String != expectedBuild {
                let running = runningAt(appURL, identifier: identifier)
                if running.count == 1, running[0].processIdentifier != processID {
                    replacementPID = running[0].processIdentifier
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline

        if replacementPID == nil,
           runningAt(appURL, identifier: identifier).map(\.processIdentifier) == [processID],
           NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String == expectedBuild {
            let notice = app.descendants(matching: .any).matching(identifier: "update-install-error").firstMatch
            if notice.exists, notice.label.contains(expectedLaunchBlockNotice) {
                XCTAssertTrue(app.buttons["update-reveal-image"].isEnabled, "The verified DMG could not be revealed")
                XCTAssertTrue(FileManager.default.fileExists(atPath: dmgURL.path), "The original Community download was removed")
                XCTAssertFalse(try imageIsMounted(dmgURL), "The original image was left mounted")
                print("INSTALL_UI_LAUNCH_BLOCKED installed_app_preserved=true signed_download_retained=true")
                return
            }
        }

        XCTAssertNotNil(replacementPID, "The verified replacement did not relaunch under stock macOS policy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dmgURL.path), "The original Community download was removed")
        XCTAssertFalse(try imageIsMounted(dmgURL), "The original image was left mounted")
        print("INSTALL_UI_OK replacement_relaunched=true signed_download_retained=true")
    }
}
