import CoreServices
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3 else { exit(EXIT_FAILURE) }
var candidate = URL(fileURLWithPath: arguments[1], isDirectory: true)
guard candidate.pathExtension == "app",
      Bundle(url: candidate)?.bundleIdentifier == "local.selectiveremote",
      let source = URL(string: arguments[2]), source.scheme == "https"
else { exit(EXIT_FAILURE) }
var values = try candidate.resourceValues(forKeys: [.quarantinePropertiesKey])
if values.quarantineProperties == nil {
    values.quarantineProperties = [
        kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
        kLSQuarantineDataURLKey as String: source
    ]
    try candidate.setResourceValues(values)
}
