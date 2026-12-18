import AppKit
import Darwin
import XCTest

final class CommunityInstallSmoke: XCTestCase {
    @MainActor
    private func runningAt(_ appURL: URL, identifier: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath() == appURL
        }
    }

    private func hasCandidateVersion(at appURL: URL) -> Bool {
        guard let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist"))
        else { return false }
        let version = info["SelectiveRemoteReleaseVersion"] as? String
            ?? info["CFBundleShortVersionString"] as? String
        return version == candidateVersion && info["CFBundleVersion"] as? String == candidateBuild
    }

    private func processExited(_ pid: pid_t) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    @MainActor
    private func attachToPreviousApp() throws -> (XCUIApplication, URL, String, pid_t) {
        let appURL = URL(fileURLWithPath: testedAppPath, isDirectory: true).resolvingSymlinksInPath()
        let bundle = try XCTUnwrap(Bundle(url: appURL), "fixture app bundle unavailable")
        let identifier = try XCTUnwrap(bundle.bundleIdentifier, "fixture identifier unavailable")
        XCTAssertEqual(bundle.infoDictionary?["CFBundleVersion"] as? String, expectedBuild)
        let initial = runningAt(appURL, identifier: identifier)
        XCTAssertEqual(initial.count, 1, "fixture must already be running")
        let processID = try XCTUnwrap(initial.first?.processIdentifier)

        let app = XCUIApplication(url: appURL)
        XCTAssertTrue(app.state == .runningForeground || app.state == .runningBackground,
                      "XCTest did not attach to the existing fixture")
        app.activate()
        XCTAssertEqual(runningAt(appURL, identifier: identifier).first?.processIdentifier, processID,
                       "activation changed the fixture process")
        return (app, appURL, identifier, processID)
    }

    @MainActor
    private func assertNoUpdateModal(_ app: XCUIApplication) {
        let modalTitle = NSPredicate(format: "label IN %@", ["Обновления Selective Remote", "Selective Remote Updates"])
        XCTAssertFalse(app.alerts.staticTexts.matching(modalTitle).firstMatch.exists,
                       "The old modal update window interrupts the fixture")
    }

    func testReplacementLocationMatchesInstalledOrTranslocatedCopy() {
        let filename = "Selective Remote.app"
        let installed = URL(fileURLWithPath: "/Applications/" + filename, isDirectory: true)
        let relocated = URL(fileURLWithPath: "/private/var/folders/qa/T/AppTranslocation/mount/d", isDirectory: true)
        let downloads = URL(fileURLWithPath: "/private/tmp/QA Downloads", isDirectory: true)

        XCTAssertTrue(isCommunityReplacementLocation(installed, installedAt: installed))
        XCTAssertTrue(isCommunityReplacementLocation(relocated.appendingPathComponent(filename), installedAt: installed))
        XCTAssertFalse(isCommunityReplacementLocation(downloads.appendingPathComponent(filename), installedAt: installed))
        XCTAssertFalse(isCommunityReplacementLocation(relocated.appendingPathComponent("Previous.app"), installedAt: installed))
    }

    @MainActor
    func testSidebarShowsDownloadWithoutModal() throws {
        continueAfterFailure = false
        let (app, _, _, _) = try attachToPreviousApp()
        let downloading = NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@",
                                      "Загрузка DMG…", "Downloading DMG…")
        let indicator = app.buttons.matching(downloading).firstMatch
        XCTAssertTrue(indicator.waitForExistence(timeout: 12), "Sidebar update indicator was not showing the download")
        assertNoUpdateModal(app)
        XCTAssertTrue(indicator.isHittable, "Sidebar update indicator was not interactable during the download")
        print("SIDEBAR_DOWNLOAD_WITHOUT_MODAL")
    }

    @MainActor
    func testInstallVerifiedUpdateRestartsApp() throws {
        continueAfterFailure = false
        let (app, appURL, identifier, processID) = try attachToPreviousApp()
        assertNoUpdateModal(app)

        let indicatorLabel = NSPredicate(format: "label IN %@", [
            "Update \(candidateVersion)", "Обновление \(candidateVersion)",
            "Update \(candidateVersion) is available", "Доступно обновление \(candidateVersion)"
        ])
        let indicator = app.buttons.matching(indicatorLabel).firstMatch
        XCTAssertTrue(indicator.waitForExistence(timeout: 12), "Sidebar update indicator was not available")
        XCTAssertTrue(indicator.isHittable, "Sidebar update indicator was not interactable")
        indicator.click()

        let usesRussian = fixtureLanguage == "russian"
        let notes = app.buttons[usesRussian ? "Что нового" : "What's New"]
        XCTAssertTrue(notes.waitForExistence(timeout: 12), "The sidebar release notes did not use the selected language")
        let image = app.buttons["update-reveal-image"]
        XCTAssertTrue(image.exists, "The sidebar did not offer to show the verified disk image")
        XCTAssertEqual(image.label, usesRussian ? "Показать DMG" : "Show DMG")
        let toggleLabel = usesRussian ? "Автоматически загружать обновления" : "Automatically download updates"
        let autoDownload = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", toggleLabel)).firstMatch
        XCTAssertTrue(autoDownload.exists, "The sidebar automatic download control did not use the selected language")

        let install = app.buttons[usesRussian ? "Установить" : "Install"]
        XCTAssertTrue(install.waitForExistence(timeout: 12), "Install control was not on the sidebar update surface")
        XCTAssertTrue(install.isHittable, "Install control was not interactable")
        install.click()

        let deadline = Date().addingTimeInterval(45)
        repeat {
            if processExited(processID), hasCandidateVersion(at: appURL),
               let running = runningCommunityReplacement(installedAt: appURL, identifier: identifier, excluding: processID),
               let bundleURL = running.bundleURL, hasCandidateVersion(at: bundleURL) {
                let replacement = XCUIApplication(url: bundleURL)
                if (replacement.state == .runningForeground || replacement.state == .runningBackground),
                   replacement.windows.firstMatch.exists {
                    print("INSTALL_UI_CANDIDATE_WINDOW_READY pid=\(running.processIdentifier)")
                    return
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        } while Date() < deadline

        XCTAssertTrue(processExited(processID) && hasCandidateVersion(at: appURL),
                      "The verified replacement was not installed after the previous process exited")
        // The VM harness verifies the exact candidate, backup, transaction identity and writer state.
        print("INSTALL_UI_CANDIDATE_NOT_READY")
    }
}
