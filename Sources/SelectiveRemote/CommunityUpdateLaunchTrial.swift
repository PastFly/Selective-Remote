import CryptoKit
import Darwin
import Foundation
import OSLog
import Security
import SwiftUI

@MainActor
enum CommunityUpdateLaunchTrial {
    static let logger = Logger(subsystem: "local.selectiveremote", category: "CommunityUpdate")
    static let directoryPrefix = ".selective-remote-community-update."
    static let argument = "--selective-remote-community-update-trial"
    static let restoredArgument = "--selective-remote-community-update-restored"

    private struct Ticket: Codable {
        let nonce: UUID
        let bundlePath: String
        let version: String
        let build: Int
        let keychainFingerprints: [String]
    }

    private static var active: (directory: URL, ticket: Ticket)?
    private static var acknowledged = false
    private static var commitObserved = false

    static var wasRequested: Bool { CommandLine.arguments.contains(argument) }
    static var permitsUserStateChanges: Bool { !wasRequested || commitObserved }

    static func writeTicket(
        to directory: URL,
        destination: URL,
        manifest: SelectiveRemoteUpdateManifest
    ) throws -> UUID {
        try validateLocalStorage()
        let nonce = UUID()
        let ticket = Ticket(
            nonce: nonce,
            bundlePath: destination.standardizedFileURL.path,
            version: manifest.version,
            build: manifest.build,
            keychainFingerprints: try keychainFingerprints(salt: nonce)
        )
        try JSONEncoder().encode(ticket).write(
            to: directory.appendingPathComponent("ticket.json"),
            options: .atomic
        )
        return nonce
    }

    // The new process calls this while holding the normal storage lease and
    // before initialization can recover journals or touch cloud state.
    static func beginIfRequested() throws {
        guard let index = CommandLine.arguments.firstIndex(of: argument) else { return }
        guard CommandLine.arguments.indices.contains(index + 1) else {
            throw UpdateInstallerError.installerLaunchFailed
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
            .standardizedFileURL
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard directory.deletingLastPathComponent().path == bundleURL.deletingLastPathComponent().path,
              directory.lastPathComponent.hasPrefix(directoryPrefix),
              isPrivateDirectory(directory),
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent("abort").path)
        else { throw UpdateInstallerError.installerLaunchFailed }

        let ticket = try readTicket(in: directory)
        let info = Bundle.main.infoDictionary
        guard ticket.bundlePath == bundleURL.path,
              info?["CFBundleShortVersionString"] as? String == ticket.version,
              info?["CFBundleVersion"] as? String == String(ticket.build)
        else { throw UpdateInstallerError.bundleReleaseMismatch }
        try writeReceipt("started", in: directory)
        logger.notice("Candidate started its storage trial")
        try validateLocalStorage()
        guard try keychainFingerprints(salt: ticket.nonce) == ticket.keychainFingerprints else {
            throw UpdateInstallerError.communityStorageChanged
        }
        active = (directory, ticket)
        logger.notice("Candidate verified the existing local storage")
    }

    static func requireNoPendingReplacement() throws {
        guard CommunityUpdateTrust.configured() != nil else { return }
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        let siblings = try FileManager.default.contentsOfDirectory(
            at: bundle.deletingLastPathComponent(), includingPropertiesForKeys: nil
        )
        for directory in siblings where directory.lastPathComponent.hasPrefix(directoryPrefix) {
            guard isPrivateDirectory(directory), let ticket = try? readTicket(in: directory),
                  ticket.bundlePath == bundle.path
            else { continue }
            let finalized = directory.appendingPathComponent("finalized")
            guard (try? String(contentsOf: finalized, encoding: .utf8)) == ticket.nonce.uuidString
            else { throw UpdateInstallerError.installerLaunchFailed }
        }
    }

    private static func isPrivateDirectory(_ directory: URL) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path)
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
            && (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
            && (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700
    }

    private static func readTicket(in directory: URL) throws -> Ticket {
        let url = directory.appendingPathComponent("ticket.json")
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...4096).contains(size)
        else { throw UpdateInstallerError.installerLaunchFailed }
        return try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: url))
    }

    static func confirmWindowReady() async -> Bool {
        guard wasRequested else { return true }
        guard let active else { return false }
        do {
            // Give the window a turn through the event loop before reporting readiness.
            try await Task.sleep(for: .milliseconds(250))
            try writeReceipt("ready", in: active.directory)
            return await awaitCommit()
        } catch { return false }
    }

    static func awaitCommit() async -> Bool {
        guard wasRequested, !commitObserved else { return true }
        guard let active else { return false }
        let prepare = active.directory.appendingPathComponent("prepare")
        let finalized = active.directory.appendingPathComponent("finalized")
        let abort = active.directory.appendingPathComponent("abort")
        for _ in 0..<150 {
            if acknowledged,
               (try? String(contentsOf: finalized, encoding: .utf8)) == active.ticket.nonce.uuidString {
                // After finalization the helper can no longer roll back.
                try? writeReceipt("settled", in: active.directory)
                commitObserved = true
                return true
            }
            if !acknowledged,
               (try? String(contentsOf: prepare, encoding: .utf8)) == active.ticket.nonce.uuidString {
                do { try writeReceipt("accepted", in: active.directory) }
                catch { return false }
                acknowledged = true
            }
            if FileManager.default.fileExists(atPath: abort.path) { return false }
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return false }
        }
        return false
    }

    private static func writeReceipt(_ name: String, in directory: URL) throws {
        let receipt = directory.appendingPathComponent(name)
        try String(ProcessInfo.processInfo.processIdentifier).write(
            to: receipt, atomically: true, encoding: .utf8
        )
    }

    private static func validateLocalStorage() throws {
        let defaults = UserDefaults.standard
        try NativeStorageMigration.validateCommunityUpdateCheckpoint(defaults)
        try NativeStorageValidation.validateCommunityUpdateCheckpoint(defaults)
    }

    private static func keychainFingerprints(salt: UUID) throws -> [String] {
        try UnifiedCredentialVault.communityUpdateFingerprints(salt: salt)
    }
}

@MainActor
struct CommunityUpdateTrialGate: ViewModifier {
    @State private var settled = !CommunityUpdateLaunchTrial.wasRequested

    @ViewBuilder
    func body(content: Content) -> some View {
        if settled {
            content
        } else {
            ProgressView(UpdateLocalization.text(ru: "Проверка запуска обновления…", en: "Checking the update on launch…"))
                .frame(width: 360, height: 140)
                .task {
                    guard await CommunityUpdateLaunchTrial.confirmWindowReady() else {
                        Darwin.exit(EXIT_FAILURE)
                    }
                    settled = true
                }
        }
    }
}
