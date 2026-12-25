import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Personal Vault concurrent Host edits")
struct PersonalVaultHostReconciliationTests {
    private typealias Document = SelectiveRemoteVaultDocument
    private typealias Fields = [String: SelectiveRemoteJSONValue]
    private let mac = UUID()
    private let web = UUID()
    private let id = UUID()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func host(_ name: String = "b", _ address: String = "desktop.invalid:3392") -> ConnectionProfile {
        var profile = ConnectionProfile(connectionType: .rdp)
        profile.id = id
        profile.friendlyName = name
        profile.host = address
        profile.createdAt = now
        return profile
    }

    private func export(_ profile: ConnectionProfile) throws -> Document {
        try SelectiveRemotePersonalVaultExporter.makeExport(
            profiles: [profile], credentials: [], snippets: [], forwarding: [], deviceID: mac, now: now
        ).document
    }

    private func fields(_ document: Document) throws -> Fields {
        guard case let .object(data)? = document.records.first?.data else {
            throw SelectiveRemotePersonalVaultImportError.invalidRecord(id)
        }
        return data
    }

    private func profileFields(_ data: Fields) throws -> Fields {
        guard case let .string(text)? = data["profile"], let bytes = Data(selectiveRemoteBase64URL: text) else {
            throw SelectiveRemotePersonalVaultImportError.invalidRecord(id)
        }
        return try JSONDecoder().decode(Fields.self, from: bytes)
    }

    private func remote(_ profile: ConnectionProfile, browserOnly: Bool = false) throws -> Document {
        var data = try fields(export(profile))
        if browserOnly {
            data.removeValue(forKey: "profile")
        } else {
            var nested = try profileFields(data)
            nested["futureOption"] = .string("keep")
            data["profile"] = .string(try JSONEncoder().encode(nested).selectiveRemoteBase64URL)
        }
        data["favorite"] = .boolean(true)
        data["webOption"] = .string("keep")
        let record = try SelectiveRemoteVaultRecord(
            id: id, type: .host, version: .init([mac: 1, web: 1]),
            modifiedAt: SelectiveRemotePersonalVaultExporter.timestamp(now), data: .object(data)
        )
        return try Document(records: [record])
    }

    private func reconcile(_ local: ConnectionProfile, current: Document, base: Document? = nil,
                           seconds: Double = 10) throws -> Document {
        try SelectiveRemotePersonalVaultReconciliation.reconcile(
            local: export(local), base: base ?? export(host()), current: current, deviceID: mac,
            editDates: [id: SelectiveRemotePersonalVaultExporter.timestamp(now.addingTimeInterval(seconds))]
        )
    }

    @Test("A native rename keeps a newer browser port and unrelated profile settings", arguments: [-10.0, 10.0])
    func rename(seconds: Double) throws {
        var latest = host("b", "desktop.invalid:3393")
        latest.gatewayHost = "gateway.invalid"
        let current = try remote(latest)
        let merged = try reconcile(host("c"), current: current, seconds: seconds)
        let record = try #require(merged.records.first)
        #expect(record.id == id)
        #expect(record.version.counters == [mac: 2, web: 1])
        let data = try fields(merged)
        #expect(data["title"] == .string("c"))
        #expect(data["address"] == .string(latest.host))
        #expect(data["port"] == .number(3393))
        #expect(data["favorite"] == .boolean(true))
        #expect(data["webOption"] == .string("keep"))
        #expect(try profileFields(data)["futureOption"] == .string("keep"))
        latest.friendlyName = "c"
        #expect(try SelectiveRemotePersonalVaultImporter.decode(merged).profiles == [latest])
        #expect(try reconcile(host("c"), current: merged, seconds: seconds) == merged)
    }

    @Test("A local port update keeps the latest cloud profile and unrelated settings")
    func port() throws {
        var latest = host("c")
        latest.selectedDisplayIDs = ["one", "two"]
        latest.primaryDisplayID = "two"
        let local = host("b", "desktop.invalid:3393")
        let merged = try reconcile(local, current: remote(latest), seconds: -10)
        let data = try fields(merged)
        #expect(data["address"] == .string(local.host))
        #expect(data["port"] == .number(3393))
        #expect(try profileFields(data)["futureOption"] == .string("keep"))
        latest.host = local.host
        #expect(try SelectiveRemotePersonalVaultImporter.decode(merged).profiles == [latest])
    }

    @Test("A Host with no common ancestor can be added under a new ID")
    func newHost() throws {
        let empty = try Document()
        let merged = try reconcile(host("c"), current: empty, base: empty)
        #expect(try SelectiveRemotePersonalVaultImporter.decode(merged).profiles == [host("c")])
    }

    @Test("A local endpoint edit keeps a browser rename and can clear an old port", arguments: [true, false])
    func endpoint(browserOnly: Bool) throws {
        let current = try remote(host("c"), browserOnly: browserOnly)
        let merged = try reconcile(host("b", "desktop.invalid"), current: current)
        let data = try fields(merged)
        #expect(data["title"] == .string("c"))
        #expect(data["address"] == .string("desktop.invalid"))
        #expect(data["port"] == nil)
        #expect(data["webOption"] == .string("keep"))
        let profile = try #require(SelectiveRemotePersonalVaultImporter.decode(merged).profiles.first)
        #expect(profile.friendlyName == "c")
        #expect(profile.host == "desktop.invalid")
    }

    @Test("Matching protocol edits ignore only implicit inactive browser fields", arguments: ["ssh", "telnet"])
    func browserRDPSwitch(source: String) throws {
        func browser(_ type: String, port: Int? = nil, address: String = "desktop.invalid", revision: Int = 2) throws -> Document {
            var data: Fields = [
                "title": .string("b"), "connectionType": .string(type), "address": .string(address),
                "webOption": .string("keep")
            ]
            if let port { data["port"] = .number(Double(port)) }
            let record = try SelectiveRemoteVaultRecord(
                id: id, type: .host, version: .init([web: revision]),
                modifiedAt: SelectiveRemotePersonalVaultExporter.timestamp(now), data: .object(data)
            )
            return try Document(records: [record])
        }
        let base = try browser(source, port: 2222, revision: 1)
        var local = try #require(SelectiveRemotePersonalVaultImporter.decode(base).profiles.first)
        local.createdAt = now
        local.connectionType = .rdp
        #expect(local.sshPort == 2222)
        let conflict = SelectiveRemotePersonalVaultImportError.conflicts([id])
        for different in try [
            browser("rdp", port: 3393), browser("rdp", address: "other.invalid"), browser("ssh", port: 2223),
            remote(host("b", "desktop.invalid")) // A real embedded profile explicitly carries a different SSH port.
        ] {
            #expect(throws: conflict) { try reconcile(local, current: different, base: base) }
        }
        let current = try browser("rdp", port: 3389)
        #expect(try SelectiveRemotePersonalVaultImporter.decode(current).profiles.first?.sshPort == 22)
        #expect(try reconcile(local, current: current, base: base) == current)
        var serial = local
        serial.connectionType = .serial
        serial.serialDevicePath = "/dev/qa-serial"
        let serialDocument = try browser("serial", address: serial.serialDevicePath)
        #expect(try reconcile(serial, current: serialDocument, base: base) == serialDocument)
        #expect(throws: conflict) {
            try reconcile(serial, current: browser("serial", address: "/dev/qa-other"), base: base)
        }
        local.friendlyName = "c"
        local.gatewayHost = "gateway.invalid"
        let merged = try reconcile(local, current: browser("rdp"), base: base)
        #expect(try fields(merged)["webOption"] == .string("keep"))
        #expect(try SelectiveRemotePersonalVaultImporter.decode(merged).profiles == [local])
    }

    @Test("Conflicting fields, missing bases and concurrent deletion never use clock order")
    func conflicts() throws {
        let conflict = SelectiveRemotePersonalVaultImportError.conflicts([id])
        let current = try remote(host("remote", "desktop.invalid:3393"))
        #expect(throws: conflict) { try reconcile(host("local"), current: current) }
        #expect(throws: conflict) { try reconcile(host("b", "desktop.invalid:3394"), current: current, seconds: -10) }
        #expect(throws: conflict) { try reconcile(host("c"), current: current, base: Document()) }
        let deletion = try SelectiveRemoteVaultTombstone(
            id: id, version: .init([mac: 1, web: 1]), deletedAt: SelectiveRemotePersonalVaultExporter.timestamp(now)
        )
        let deleted = try Document(tombstones: [deletion])
        #expect(throws: conflict) { try reconcile(host("c"), current: deleted) }
        #expect(throws: conflict) { try reconcile(host("c"), current: deleted, base: deleted) }
        #expect(throws: conflict) {
            try SelectiveRemotePersonalVaultReconciliation.reconcile(
                local: Document(), base: export(host()), current: current, deviceID: mac,
                editDates: [id: SelectiveRemotePersonalVaultExporter.timestamp(now.addingTimeInterval(10))]
            )
        }
    }

    @Test("Renaming a Host keeps the imported RDP port visible to older clients", arguments: [true, false])
    func renameWithSeparatePort(embedded: Bool) throws {
        var original = host("b", "desktop.invalid")
        original.sshPort = 2222
        var data = try fields(remote(original, browserOnly: !embedded))
        data["port"] = .number(3391)
        let record = try SelectiveRemoteVaultRecord(
            id: id, type: .host, version: .init([mac: 1, web: 1]),
            modifiedAt: SelectiveRemotePersonalVaultExporter.timestamp(now), data: .object(data)
        )
        let current = try Document(records: [record])
        var local = try #require(SelectiveRemotePersonalVaultImporter.decode(current).profiles.first)
        #expect(local.host == "desktop.invalid:3391")
        #expect(try reconcile(local, current: current, base: current) == current)

        local.friendlyName = "c"
        let saved = try reconcile(local, current: current, base: current)
        let result = try fields(saved)
        let profile = try profileFields(result)
        #expect(result["title"] == .string("c"))
        #expect(result["port"] == .number(3391))
        #expect(result["address"] == .string(local.host))
        #expect(profile["host"] == .string(local.host))
        #expect(result["webOption"] == .string("keep"))
        if embedded {
            #expect(profile["sshPort"] == .number(2222))
            #expect(profile["futureOption"] == .string("keep"))
        }
        #expect(saved.records.first?.version.counters == [mac: 2, web: 1])
        #expect(try reconcile(local, current: saved, base: current) == saved)
    }
}
