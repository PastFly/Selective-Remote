import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Personal Vault RDP addresses")
struct PersonalVaultRDPTests {
    @Test("A separate non-default port survives import, launch arguments and full export", arguments: [
        ("desktop.example", "desktop.example:3391"),
        ("192.0.2.1", "192.0.2.1:3391"),
        ("2001:db8::1", "[2001:db8::1]:3391"),
        ("[2001:db8::1]", "[2001:db8::1]:3391"),
        ("fe80::1%en0", "[fe80::1%en0]:3391")
    ])
    func separatePort(address: String, destination: String) throws {
        for embedded in [false, true] {
            let profile = try imported(address, port: 3391, embedded: embedded)
            #expect(profile.host == destination)
            #expect(profile.sshPort == 22)
            let args = try FreeRDPService(cameraRedirectionAvailable: false)
                .connectionArguments(profile: profile, monitorIDs: nil)
            #expect(args.first == "/v:\(destination)")
            let exported = try export(profile)
            #expect(exported["address"] == .string(destination))
            #expect(exported["port"] == .number(3391))
            let again = try decode(exported, id: profile.id)
            #expect(again.id == profile.id)
            #expect(again.host == destination)
            #expect(again.friendlyName == "Edited")
        }
    }

    @Test("An explicit address port wins", arguments: [
        ("desktop.example:3389", 3389), ("[2001:db8::1]:65535", 65535), ("192.0.2.1:1", 1)
    ])
    func explicitPort(address: String, port: Int) throws {
        let profile = try imported(address, port: 3391, embedded: true)
        #expect(profile.host == address)
        #expect(try export(profile)["port"] == .number(Double(port)))
    }

    @Test("Default and invalid separate ports leave the address unchanged", arguments: [
        3389.0, 0.0, 65536.0, -1.0, 23.5, Double.greatestFiniteMagnitude
    ])
    func unchanged(_ port: Double) throws {
        let profile = try imported("2001:db8::3391", port: port, embedded: false)
        #expect(profile.host == "2001:db8::3391")
        #expect(try export(profile)["port"] == nil)
    }

    @Test("Never append a second port to an invalid suffix", arguments: [
        "desktop.example:", "desktop.example:bad", "[::1]:0", "host:65536", "host:12:34", "fe80::1%en0:3391", "[::1"
    ])
    func malformed(_ address: String) throws {
        #expect(try imported(address, port: 3391, embedded: true).host == address)
    }

    @Test("The dormant SSH port does not become an exported RDP port")
    func defaultPort() throws {
        var profile = ConnectionProfile(connectionType: .rdp)
        profile.host = "desktop.example"
        profile.sshPort = 2222
        let fields = try export(profile)
        #expect(fields["port"] == nil)
        let decoded = try decode(fields, id: profile.id)
        #expect(decoded.host == profile.host)
        #expect(decoded.sshPort == profile.sshPort)
    }

    private func imported(_ address: String, port: Double, embedded: Bool) throws -> ConnectionProfile {
        var source = ConnectionProfile(connectionType: .rdp)
        source.host = address
        source.friendlyName = "Edited"
        var fields = try export(source)
        if !embedded { fields.removeValue(forKey: "profile") }
        fields["port"] = .number(port)
        return try decode(fields, id: source.id)
    }

    private func export(_ profile: ConnectionProfile) throws -> [String: SelectiveRemoteJSONValue] {
        let result = try SelectiveRemotePersonalVaultExporter.makeExport(
            profiles: [profile], credentials: [], snippets: [], forwarding: [], deviceID: UUID()
        )
        guard case let .object(fields) = result.document.records[0].data else {
            throw SelectiveRemotePersonalVaultImportError.invalidRecord(profile.id)
        }
        return fields
    }

    private func decode(_ fields: [String: SelectiveRemoteJSONValue], id: UUID) throws -> ConnectionProfile {
        let record = try SelectiveRemoteVaultRecord(
            id: id, type: .host, version: .init([UUID(): 1]),
            modifiedAt: "2026-10-28T00:00:00.000Z", data: .object(fields)
        )
        let document = try SelectiveRemoteVaultDocument(records: [record])
        let decoded = try SelectiveRemoteVaultDocument.decode(document.encoded())
        return try #require(SelectiveRemotePersonalVaultImporter.decode(decoded).profiles.first)
    }
}
