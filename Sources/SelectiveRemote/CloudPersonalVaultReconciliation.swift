import Foundation

enum SelectiveRemotePersonalVaultReconciliation {
    static func reconcile(
        local: SelectiveRemoteVaultDocument,
        base: SelectiveRemoteVaultDocument,
        current: SelectiveRemoteVaultDocument,
        deviceID: UUID,
        editDates: [UUID: String]
    ) throws -> SelectiveRemoteVaultDocument {
        // Compare against a native projection of the base. Web-only fields and
        // standalone credentials stay in Cloud when the Mac doesn't edit them.
        let baseSnapshot = try SelectiveRemotePersonalVaultImporter.decode(base)
        let projectedBase = try SelectiveRemotePersonalVaultExporter.makeExport(
            profiles: baseSnapshot.profiles, credentials: baseSnapshot.credentials,
            snippets: baseSnapshot.snippets, forwarding: baseSnapshot.forwarding,
            sshKeys: baseSnapshot.sshKeys, deviceID: deviceID, allowEmpty: true
        ).document
        let before = Dictionary(uniqueKeysWithValues: projectedBase.records.map { ($0.id, $0) })
        let after = Dictionary(uniqueKeysWithValues: local.records.map { ($0.id, $0) })
        let baseRecords = Dictionary(uniqueKeysWithValues: base.records.map { ($0.id, $0) })
        let baseTombstones = Dictionary(uniqueKeysWithValues: base.tombstones.map { ($0.id, $0) })
        var records = Dictionary(uniqueKeysWithValues: current.records.map { ($0.id, $0) })
        var tombstones = Dictionary(uniqueKeysWithValues: current.tombstones.map { ($0.id, $0) })
        let now = SelectiveRemotePersonalVaultExporter.timestamp(Date())
        for id in Set(before.keys).union(after.keys) {
            let changed = after[id]
            if try equivalent(before[id], changed) { continue }
            let editedAt = editDates[id]
            let existing = records[id]
            let deleted = tombstones[id]
            if let changed, existing != nil, try equivalent(changed, existing) { continue }
            if changed == nil, existing == nil { continue }
            let remoteTimestamp = existing?.modifiedAt ?? deleted?.deletedAt
            let cloudChanged = try !equivalent(baseRecords[id], existing) || (baseTombstones[id] == nil) != (deleted == nil)
            var replacement = changed?.data
            if let changed, let existing, let ancestor = before[id],
               changed.type == .host, existing.type == .host, ancestor.type == .host {
                replacement = try mergeHost(base: ancestor, local: changed, current: existing, deviceID: deviceID)
                if replacement == nil { continue }
            } else if (cloudChanged || deleted != nil)
                        && (before[id]?.type == .host || changed?.type == .host || existing?.type == .host) {
                // Without three live versions a collision or deletion cannot be merged.
                throw SelectiveRemotePersonalVaultImportError.conflicts([id])
            } else if base != current, cloudChanged, let remoteTimestamp {
                // An offline snapshot with no observed edit time can't establish
                // the order of two incompatible edits to the same record.
                guard let editedAt else { throw SelectiveRemotePersonalVaultImportError.conflicts([id]) }
                if editedAt <= remoteTimestamp { continue }
            }

            let previous = existing?.version ?? deleted?.version
            let version = try previous?.incrementing(deviceID) ?? SelectiveRemoteVaultVersion([deviceID: 1])
            let timestamp = max(editedAt ?? now, remoteTimestamp ?? "")
            if let changed, let replacement {
                records[id] = try .init(
                    id: id, type: changed.type, version: version, modifiedAt: timestamp,
                    data: SelectiveRemoteVaultBrowserMetadata.preservingFavorite(in: replacement, from: existing)
                )
                tombstones.removeValue(forKey: id)
            } else {
                records.removeValue(forKey: id)
                tombstones[id] = try .init(id: id, version: version, deletedAt: timestamp)
            }
        }
        return try .init(records: Array(records.values), tombstones: Array(tombstones.values))
    }

    private typealias Fields = [String: SelectiveRemoteJSONValue]

    private static func mergeHost(
        base: SelectiveRemoteVaultRecord, local: SelectiveRemoteVaultRecord,
        current: SelectiveRemoteVaultRecord, deviceID: UUID
    ) throws -> SelectiveRemoteJSONValue? {
        let conflict = SelectiveRemotePersonalVaultImportError.conflicts([local.id])
        // Compare native projections, including for browser Hosts with no embedded profile.
        let snapshot = try SelectiveRemotePersonalVaultImporter.decode(.init(records: [current]))
        let projected = try SelectiveRemotePersonalVaultExporter.makeExport(
            profiles: snapshot.profiles, credentials: [], snippets: [], forwarding: [], deviceID: deviceID, allowEmpty: true
        ).document
        guard let latest = projected.records.first,
              case let .object(localData) = local.data, case var .object(data) = current.data
        else { throw conflict }
        func profile(_ record: SelectiveRemoteVaultRecord) throws -> Fields {
            guard case let .object(fields) = try comparableData(record),
                  case let .object(values)? = fields["profile"] else { throw conflict }
            return values
        }
        let before = try profile(base)
        let draft = try profile(local)
        var remote = try profile(latest)
        if data["profile"] == nil {
            // Browser-only Hosts describe just the active endpoint. Defaults from
            // importing inactive fields are not edits made by the other device.
            let type = remote["connectionType"]
            if type != .string("ssh") && type != .string("telnet") { remote["sshPort"] = before["sshPort"] }
            if type == .string("serial") { remote["host"] = before["host"] }
            else { remote["serialDevicePath"] = before["serialDevicePath"] }
        }
        let localKeys = Set(before.keys).union(draft.keys).filter { before[$0] != draft[$0] }
        let remoteKeys = Set(before.keys).union(remote.keys).filter { before[$0] != remote[$0] }
        // Never combine a protocol from one device with a destination from the other.
        let endpoint: Set<String> = ["connectionType", "host", "serialDevicePath", "sshPort"]
        var overlap = localKeys.intersection(remoteKeys)
        if !localKeys.isDisjoint(with: endpoint), !remoteKeys.isDisjoint(with: endpoint) {
            overlap.formUnion(endpoint)
        }
        guard overlap.allSatisfy({ draft[$0] == remote[$0] }) else { throw conflict }
        let edits = localKeys.subtracting(overlap)
        guard !edits.isEmpty else { return nil }

        // Patch the original JSON so unknown fields survive in both representations.
        // For a browser-only Host keep local creation metadata and apply remote edits.
        guard case let .string(text)? = data["profile"] ?? localData["profile"],
              let bytes = Data(selectiveRemoteBase64URL: text)
        else { throw conflict }
        var merged = try JSONDecoder().decode(Fields.self, from: bytes)
        if data["profile"] == nil {
            for key in remoteKeys { merged[key] = remote[key] }
        }
        for key in edits { merged[key] = draft[key] }
        // Older clients read the embedded host verbatim. Persist the imported RDP
        // destination on a real edit, without overwriting an explicit endpoint edit.
        if edits.isDisjoint(with: endpoint), remote["connectionType"] == .string("rdp"),
           case let .string(host)? = remote["host"],
           let port = PersonalVaultRDPAddress.explicitPort(in: host), port != 3389,
           data["port"] == .number(Double(port)) {
            merged["host"] = .string(host)
            if case let .string(address)? = data["address"],
               PersonalVaultRDPAddress.applying(port: port, to: address) == host {
                data["address"] = .string(host)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        data["profile"] = .string(try encoder.encode(merged).selectiveRemoteBase64URL)
        let aliases = ["friendlyName": "title", "group": "folder", "tags": "tags",
                       "profileDescription": "description", "username": "username"]
        for (key, field) in aliases where edits.contains(key) { data[field] = localData[field] }
        if !edits.isDisjoint(with: endpoint) {
            data["connectionType"] = localData["connectionType"]
            data["address"] = localData["address"]
            let usesSSHPort = draft["connectionType"] == .string("ssh") || draft["connectionType"] == .string("telnet")
            data["port"] = usesSSHPort ? draft["sshPort"] : localData["port"]
        }
        return .object(data)
    }

    private static func equivalent(
        _ left: SelectiveRemoteVaultRecord?, _ right: SelectiveRemoteVaultRecord?
    ) throws -> Bool {
        guard let left, let right else { return left == nil && right == nil }
        guard left.type == right.type else { return false }
        return try comparableData(left) == comparableData(right)
    }

    private static func comparableData(_ record: SelectiveRemoteVaultRecord) throws -> SelectiveRemoteJSONValue {
        guard case var .object(data) = record.data else { return record.data }
        data.removeValue(forKey: "favorite")
        switch record.type {
        case .host:
            // Importing a browser Host without a native profile assigns a local creation date.
            try normalize(&data, field: "profile", dropping: ["createdAt", "lastConnectedAt"])
        case .sshKey:
            try normalize(&data, field: "record", dropping: ["privateKeyPath", "publicKeyPath"])
        case .credential:
            data.removeValue(forKey: "title")
            data.removeValue(forKey: "username")
        case .snippet, .forwarding:
            break
        }
        return .object(data)
    }

    private static func normalize(
        _ data: inout [String: SelectiveRemoteJSONValue], field: String, dropping keys: [String]
    ) throws {
        guard case let .string(text)? = data[field],
              let bytes = Data(selectiveRemoteBase64URL: text),
              let value = try JSONDecoder().decode(SelectiveRemoteJSONValue?.self, from: bytes),
              case var .object(object) = value
        else { return }
        for key in keys { object.removeValue(forKey: key) }
        if case let .array(displays)? = object["selectedDisplayIDs"] {
            let names = displays.compactMap { display -> String? in
                guard case let .string(name) = display else { return nil }
                return name
            }
            if names.count == displays.count {
                object["selectedDisplayIDs"] = .array(names.sorted().map(SelectiveRemoteJSONValue.string))
            }
        }
        data[field] = .object(object)
    }
}
