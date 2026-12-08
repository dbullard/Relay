import Foundation

/// Finds chains of graph-only nodes in one graph that another graph already has an exact copy
/// of. Merging a duplicated tab's automation into the shared graph would otherwise bring every
/// chain in twice, and both copies would fire.
///
/// A chain is a set of graph-only nodes joined by links, linked to no tile or canvas node
/// (those differ per tab, and each tab's copy reacts to its own tile). Two chains are copies
/// when their saved forms match once their own node and link ids are set aside: same kinds of
/// node, same settings, same links. A duplicated tab gives nodes new ids but keeps the ids
/// inside settings, so its chains match the originals exactly.
enum GraphChainCopies {

    /// `incoming` without the chains `base` already has a copy of (one dropped per copy in
    /// `base`). Chains that other nodes' settings refer to are kept.
    static func droppingChains(of incoming: DashboardGraph, alreadyIn base: DashboardGraph) -> DashboardGraph {
        guard !incoming.moduleGroupNodeInstances.isEmpty, !base.moduleGroupNodeInstances.isEmpty,
              let incomingForm = savedForm(incoming), let baseForm = savedForm(base) else { return incoming }
        let incomingChains = chains(in: incoming)
        guard !incomingChains.isEmpty else { return incoming }

        var copiesInBase: [String: Int] = [:]
        for chain in chains(in: base) {
            guard let signature = signature(of: chain, graph: base, form: baseForm) else { continue }
            copiesInBase[signature, default: 0] += 1
        }

        var dropped = Set<UUID>()
        for chain in incomingChains {
            guard let signature = signature(of: chain, graph: incoming, form: incomingForm),
                  let count = copiesInBase[signature], count > 0 else { continue }
            copiesInBase[signature] = count - 1
            dropped.formUnion(chain)
        }
        guard !dropped.isEmpty else { return incoming }
        return removing(dropped, from: incoming, form: incomingForm) ?? incoming
    }

    // MARK: - Chains

    /// Each chain's node ids. Button trigger nodes name a canvas Button, so they count as tile
    /// nodes.
    private static func chains(in graph: DashboardGraph) -> [Set<UUID>] {
        let graphOnly = Set(graph.moduleGroupNodeInstances
            .filter { $0.groupKey != DashboardGraph.buttonTriggerGroupKey }
            .map(\.id))
        var parent: [UUID: UUID] = [:]
        func root(_ id: UUID) -> UUID {
            var current = id
            while let next = parent[current], next != current { current = next }
            return current
        }
        for id in graphOnly { parent[id] = id }

        var linkedToTile = Set<UUID>()
        for link in graph.links {
            let from = graph.nodeIdByPortId[link.fromPortId] ?? link.fromTileId
            let to = graph.nodeIdByPortId[link.toPortId] ?? link.toTileId
            switch (graphOnly.contains(from), graphOnly.contains(to)) {
            case (true, true): parent[root(from)] = root(to)
            case (true, false): linkedToTile.insert(from)
            case (false, true): linkedToTile.insert(to)
            case (false, false): break
            }
        }

        var byRoot: [UUID: Set<UUID>] = [:]
        for id in graphOnly { byRoot[root(id), default: []].insert(id) }
        return byRoot.values.filter { $0.isDisjoint(with: linkedToTile) }
    }

    // MARK: - Saved form

    /// Keys of the saved form that don't describe nodes: the graph's own id and name, layout
    /// (positions don't make a chain different), and the shared graph's settings.
    private static let ignoredKeys: Set<String> = ["id", "name", "tileLayouts", "wordTriggerConfigTabId"]
    /// Lists whose entries each describe one node or link.
    private static let nodeLists: Set<String> = ["links", "moduleGroupNodeInstances"]

    private static func savedForm(_ graph: DashboardGraph) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(graph) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func text(_ value: Any) -> String {
        if let string = value as? String { return string }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return "\(value)"
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// What the saved form holds about `chain`, as (table, key, value) text, or nil when
    /// something outside the chain refers to one of its nodes.
    private static func entries(of chain: Set<UUID>, form: [String: Any]) -> [(table: String, key: String, value: String)]? {
        let ids = chain.map(\.uuidString)
        func mentionsChain(_ string: String) -> Bool { ids.contains { string.contains($0) } }

        var result: [(String, String, String)] = []
        for (table, value) in form where !ignoredKeys.contains(table) {
            if let dictionary = value as? [String: Any] {
                for (key, entry) in dictionary {
                    let entryText = text(entry)
                    if mentionsChain(key) {
                        result.append((table, key, entryText))
                    } else if mentionsChain(entryText) {
                        return nil
                    }
                }
            } else if let list = value as? [Any] {
                for element in list {
                    let elementText = text(element)
                    guard mentionsChain(elementText) else { continue }
                    guard element is String || nodeLists.contains(table) else { return nil }
                    result.append((table, "", elementText))
                }
            }
        }
        return result
    }

    /// The chain's saved form with its own node ids replaced by their place in a canonical
    /// order and its link ids set aside. Nil when the chain can't be dropped.
    private static func signature(of chain: Set<UUID>, graph: DashboardGraph, form: [String: Any]) -> String? {
        guard let entries = entries(of: chain, form: form) else { return nil }
        let linkIds = graph.links
            .filter { link in
                chain.contains(graph.nodeIdByPortId[link.fromPortId] ?? link.fromTileId)
                    || chain.contains(graph.nodeIdByPortId[link.toPortId] ?? link.toTileId)
            }
            .map(\.id.uuidString)
        let ids = chain.map(\.uuidString)

        func masking(_ string: String, as token: (String) -> String) -> String {
            var masked = string
            for id in linkIds { masked = masked.replacingOccurrences(of: id, with: "link") }
            for id in ids { masked = masked.replacingOccurrences(of: id, with: token(id)) }
            return masked
        }

        // Order nodes by kind and settings (ids hidden), so copies number them alike.
        let kindById = Dictionary(graph.moduleGroupNodeInstances.map { ($0.id.uuidString, $0.groupKey) },
                                  uniquingKeysWith: { first, _ in first })
        func description(of id: String) -> String {
            let own = entries
                .filter { $0.key.contains(id) }
                .map { "\($0.table)|\(masking($0.key) { _ in "node" })|\(masking($0.value) { _ in "node" })" }
                .sorted()
            return (kindById[id] ?? "") + "\n" + own.joined(separator: "\n")
        }
        let ordered = ids
            .map { (id: $0, description: description(of: $0)) }
            .sorted { $0.description < $1.description }
        let place = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.id, "node\($0.offset)") })

        return entries
            .map { "\($0.table)|\(masking($0.key) { place[$0] ?? "node" })|\(masking($0.value) { place[$0] ?? "node" })" }
            .sorted()
            .joined(separator: "\n")
    }

    /// `graph` without anything about the `dropped` nodes.
    private static func removing(_ dropped: Set<UUID>, from graph: DashboardGraph, form: [String: Any]) -> DashboardGraph? {
        let ids = dropped.map(\.uuidString)
        func mentionsDropped(_ string: String) -> Bool { ids.contains { string.contains($0) } }

        var kept = form
        for (table, value) in form where !ignoredKeys.contains(table) {
            if let dictionary = value as? [String: Any] {
                kept[table] = dictionary.filter { !mentionsDropped($0.key) }
            } else if let list = value as? [Any] {
                kept[table] = list.filter { !mentionsDropped(text($0)) }
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: kept),
              var result = try? JSONDecoder().decode(DashboardGraph.self, from: data) else { return nil }
        result.tileLayouts = graph.tileLayouts.filter { !dropped.contains($0.key) }
        return result
    }
}
