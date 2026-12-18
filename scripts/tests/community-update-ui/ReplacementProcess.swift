import AppKit

func isCommunityReplacementLocation(_ runningURL: URL, installedAt installedURL: URL) -> Bool {
    let running = runningURL.resolvingSymlinksInPath()
    let installed = installedURL.resolvingSymlinksInPath()
    return running == installed ||
        (running.lastPathComponent == installed.lastPathComponent &&
         running.pathComponents.contains("AppTranslocation"))
}

@MainActor
func runningCommunityReplacement(
    installedAt installedURL: URL,
    identifier: String,
    excluding previousPID: pid_t
) -> NSRunningApplication? {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        .filter { !$0.isTerminated }
    guard running.count == 1, let candidate = running.first,
          candidate.processIdentifier != previousPID, candidate.isFinishedLaunching,
          let bundleURL = candidate.bundleURL,
          isCommunityReplacementLocation(bundleURL, installedAt: installedURL)
    else { return nil }
    return candidate
}
