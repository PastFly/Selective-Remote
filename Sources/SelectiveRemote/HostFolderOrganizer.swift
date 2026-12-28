import Foundation

enum SelectiveRemoteHostOrder {
    static func move(
        profiles: [ConnectionProfile], profileID: UUID,
        toFolder rawFolder: String, before targetID: UUID? = nil
    ) -> [ConnectionProfile]? {
        guard let source = profiles.first(where: { $0.id == profileID }) else { return nil }
        let oldFolder = SelectiveRemoteHostFolderPath.normalize(source.group)
        let folder = SelectiveRemoteHostFolderPath.normalize(rawFolder)
        if targetID == profileID && oldFolder == folder { return nil }
        if let targetID,
           !profiles.contains(where: {
               $0.id == targetID && SelectiveRemoteHostFolderPath.normalize($0.group) == folder
           }) { return nil }
        var result = profiles
        guard let sourceIndex = result.firstIndex(where: { $0.id == profileID }) else { return nil }
        result[sourceIndex].group = folder
        if oldFolder != folder {
            let depth = SelectiveRemoteHostFolderPath.components(folder).count
            result[sourceIndex].folderOrderPath = Array(
                (profiles.first {
                    $0.id != profileID && ($0.group == folder || $0.group.hasPrefix(folder + "/"))
                }?.folderOrderPath ?? []).prefix(depth)
            )
        }
        var destination = result.filter {
            $0.id != profileID && SelectiveRemoteHostFolderPath.normalize($0.group) == folder
        }.sorted { lhs, rhs in
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.friendlyName.localizedCaseInsensitiveCompare(rhs.friendlyName)
                == .orderedAscending
        }.map(\.id)
        let insertion = targetID.flatMap { destination.firstIndex(of: $0) }
            ?? destination.endIndex
        destination.insert(profileID, at: insertion)
        for (order, id) in destination.enumerated() {
            if let index = result.firstIndex(where: { $0.id == id }) {
                result[index].sortIndex = order
            }
        }
        if oldFolder != folder {
            let oldIDs = result.filter {
                SelectiveRemoteHostFolderPath.normalize($0.group) == oldFolder
            }.sorted { $0.sortIndex < $1.sortIndex }.map(\.id)
            for (order, id) in oldIDs.enumerated() {
                if let index = result.firstIndex(where: { $0.id == id }) {
                    result[index].sortIndex = order
                }
            }
        }
        return result == profiles ? nil : result
    }
}

enum SelectiveRemoteHostFolderOrganizer {
    enum Error: Swift.Error {
        case missingFolder
        case invalidDestination
        case duplicateFolder
    }

    // Use one rank snapshot per sort. A new folder can coexist with manually
    // ordered ones, so the absence of a rank must itself have a fixed position.
    struct Order {
        private var pathRanks: [String: [Int]] = [:]
        private var siblingRanks: [String: Int] = [:]

        init(profiles: [ConnectionProfile]) {
            for profile in profiles where !profile.folderOrderPath.isEmpty {
                let rank = profile.folderOrderPath
                for (depth, path) in folderPrefixes(profile.group).enumerated() {
                    if pathRanks[path].map({ rank.lexicographicallyPrecedes($0) }) ?? true {
                        pathRanks[path] = rank
                    }
                    if rank.indices.contains(depth) {
                        siblingRanks[path] = min(siblingRanks[path] ?? rank[depth], rank[depth])
                    }
                }
            }
        }

        func precedes(_ lhs: String, _ rhs: String) -> Bool {
            if lhs.isEmpty || rhs.isEmpty { return lhs.isEmpty && !rhs.isEmpty }
            return rankedBefore(lhs, rhs, ranks: pathRanks) { $0.lexicographicallyPrecedes($1) }
        }

        func siblingPrecedes(_ lhs: String, _ rhs: String) -> Bool {
            rankedBefore(lhs, rhs, ranks: siblingRanks, by: <)
        }
    }

    static func rankedBefore<Rank: Equatable>(
        _ lhs: String, _ rhs: String, ranks: [String: Rank], by less: (Rank, Rank) -> Bool
    ) -> Bool {
        switch (ranks[lhs], ranks[rhs]) {
        case let (left?, right?) where left != right: return less(left, right)
        case (_?, nil): return true
        case (nil, _?): return false
        default: return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    static func folderComesBefore(
        _ lhs: String, _ rhs: String, profiles: [ConnectionProfile]
    ) -> Bool {
        Order(profiles: profiles).precedes(lhs, rhs)
    }

    static func visibleFolderPaths(profiles: [ConnectionProfile]) -> [String] {
        var paths = Set(profiles.flatMap { folderPrefixes($0.group) })
        if profiles.contains(where: { $0.group.isEmpty }) { paths.insert("") }
        return paths.sorted(by: Order(profiles: profiles).precedes)
    }

    static func move(
        profiles: [ConnectionProfile],
        folder rawFolder: String,
        toParent rawParent: String,
        before rawTarget: String? = nil
    ) throws -> [ConnectionProfile] {
        let folder = SelectiveRemoteHostFolderPath.normalize(rawFolder)
        let parent = SelectiveRemoteHostFolderPath.normalize(rawParent)
        let target = rawTarget.map(SelectiveRemoteHostFolderPath.normalize)
        let allPaths = Set(profiles.flatMap { folderPrefixes($0.group) })
        guard !folder.isEmpty, allPaths.contains(folder) else { throw Error.missingFolder }
        guard parent.isEmpty || allPaths.contains(parent),
              parent != folder, !parent.hasPrefix(folder + "/")
        else { throw Error.invalidDestination }
        let name = SelectiveRemoteHostFolderPath.displayName(folder)
        let destination = parent.isEmpty ? name : parent + "/" + name
        guard destination == folder || !allPaths.contains(destination) else {
            throw Error.duplicateFolder
        }
        guard SelectiveRemoteHostFolderPath.normalize(destination) == destination else {
            throw Error.invalidDestination
        }

        let oldParent = String(folder.dropLast(name.count)).dropLast().description
        if destination == folder && target == folder { return profiles }
        let ordered = orderedChildren(profiles: profiles, paths: allPaths)
        var nextOrders: [String: [String]] = [:]
        for (path, children) in ordered {
            let newPath = replacingPrefix(path, from: folder, to: destination)
            nextOrders[newPath] = children.map {
                replacingPrefix($0, from: folder, to: destination)
            }
        }
        nextOrders[oldParent]?.removeAll { $0 == folder }
        var siblings = nextOrders[parent] ?? []
        siblings.removeAll { $0 == destination }
        let index = target.flatMap { siblings.firstIndex(of: $0) } ?? siblings.endIndex
        siblings.insert(destination, at: index)
        nextOrders[parent] = siblings

        return profiles.map { input in
            var result = input
            result.group = replacingPrefix(
                SelectiveRemoteHostFolderPath.normalize(input.group),
                from: folder, to: destination
            )
            let prefixes = folderPrefixes(result.group)
            result.folderOrderPath = prefixes.map { path in
                let parent = path.split(separator: "/").dropLast().joined(separator: "/")
                return nextOrders[parent]?.firstIndex(of: path) ?? 0
            }
            return result
        }
    }

    private static func folderPrefixes(_ rawPath: String) -> [String] {
        let components = SelectiveRemoteHostFolderPath.components(rawPath)
        return components.indices.map { components[0 ... $0].joined(separator: "/") }
    }

    private static func replacingPrefix(
        _ path: String, from source: String, to destination: String
    ) -> String {
        if path == source { return destination }
        if path.hasPrefix(source + "/") { return destination + path.dropFirst(source.count) }
        return path
    }

    private static func orderedChildren(
        profiles: [ConnectionProfile], paths: Set<String>
    ) -> [String: [String]] {
        var children: [String: [String]] = [:]
        for path in paths {
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            children[parent, default: []].append(path)
        }
        let order = Order(profiles: profiles)
        for (parent, values) in children {
            children[parent] = values.sorted(by: order.siblingPrecedes)
        }
        return children
    }
}
