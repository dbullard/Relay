import Foundation

/// A dashboard has one automation graph, shared by all its tabs, and it runs whichever tab is
/// showing. Dashboards saved while tabs could keep their own automation are folded into the
/// shared graph when they open: every tab becomes shared and its own graph moves in.
///
/// A tab synced from another computer is left as it is: that computer's next sync replaces it
/// (an older Relay sends it with its own automation again), and merging each copy would
/// add the same nodes over and over.
enum GlobalAutomationMerge {

    /// Space between the position of the shared graph's lowest node and the nodes a tab
    /// brings in. Saved positions don't include a node's height, so this leaves room for a
    /// tall node (Planning Center, People) above them.
    static let mergedNodeGap: Double = 600

    static func merged(
        tabs: [DashboardTab],
        universalGraph: DashboardGraph?
    ) -> (tabs: [DashboardTab], universalGraph: DashboardGraph?) {
        func isMergeable(_ tab: DashboardTab) -> Bool {
            tab.automationMode == .perTab && (tab.syncGroupID == nil || tab.syncIsOwner)
        }
        guard tabs.contains(where: isMergeable) else { return (tabs, universalGraph) }
        var shared = universalGraph
        var mergedTabs = tabs
        for index in mergedTabs.indices where isMergeable(mergedTabs[index]) {
            if let tabGraph = mergedTabs[index].graph {
                if let base = shared {
                    let result = mergingReportingRenames(tabGraph, fromTabNamed: mergedTabs[index].name, into: base)
                    shared = result.graph
                    mergedTabs[index].tiles = rewritingVariableReferences(in: mergedTabs[index].tiles, renames: result.renames)
                } else {
                    shared = tabGraph
                }
            }
            mergedTabs[index].automationMode = .universal
            mergedTabs[index].graph = nil
        }
        return (mergedTabs, shared)
    }

    /// A graph variable renamed because the shared graph already had its name.
    struct VariableRename: Equatable {
        let from: String
        let to: String
    }

    /// `incoming` added to `base`. Graph-only nodes and links whose ids `base` already uses get
    /// new ids; tile and canvas-backed node ids are kept, since they name real tiles. Chains
    /// `base` already has an exact copy of are left out, so a duplicated tab's automation
    /// doesn't run twice.
    static func merging(_ incoming: DashboardGraph, fromTabNamed tabName: String, into base: DashboardGraph) -> DashboardGraph {
        mergingReportingRenames(incoming, fromTabNamed: tabName, into: base).graph
    }

    /// `merging`, also giving the variables it renamed, so the tab's tiles can follow them.
    static func mergingReportingRenames(
        _ incoming: DashboardGraph,
        fromTabNamed tabName: String,
        into base: DashboardGraph
    ) -> (graph: DashboardGraph, renames: [VariableRename]) {
        var incoming = GraphChainCopies.droppingChains(of: incoming, alreadyIn: base)
        incoming = renamingClashingIds(in: incoming, against: base)
        let renames = renameClashingVariables(in: &incoming, against: base, tabName: tabName)
        incoming = rewritingVariableReferences(in: incoming, renames: renames)
        moveBelow(base, &incoming)

        guard var merged = mergedSavedForms(base, incoming) else { return (base, []) }
        merged.id = base.id
        merged.name = base.name
        merged.tileLayouts = base.tileLayouts.merging(incoming.tileLayouts) { _, fromTab in fromTab }
        return (merged, renames)
    }

    /// `value` with references to each renamed variable (`#{Song}`, `#Song`, `{graph:Song}`,
    /// any case) pointing at its new name. Works on the saved form, so it reaches text tiles
    /// and every node setting. Unchanged when nothing refers to them.
    static func rewritingVariableReferences<Value: Codable>(in value: Value, renames: [VariableRename]) -> Value {
        guard !renames.isEmpty,
              let data = try? JSONEncoder().encode(value),
              let original = String(data: data, encoding: .utf8) else { return value }
        var text = original
        for rename in renames {
            guard let from = jsonFragment(rename.from), let to = jsonFragment(rename.to) else { continue }
            let name = NSRegularExpression.escapedPattern(for: from)
            let newName = NSRegularExpression.escapedTemplate(for: to)
            var rules = [
                (#"#\{\s*"# + name + #"\s*\}"#, "#{" + newName + "}"),
                (#"\{graph:\s*"# + name + #"\s*\}"#, "{graph:" + newName + "}")
            ]
            if rename.from.range(of: #"^[A-Za-z0-9_]+$"#, options: .regularExpression) != nil {
                rules.append(("#" + name + "(?![A-Za-z0-9_])", "#{" + newName + "}"))
            }
            for (pattern, template) in rules {
                guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
                text = regex.stringByReplacingMatches(
                    in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
            }
        }
        guard text != original,
              let rewritten = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)) else { return value }
        return rewritten
    }

    /// `string` as it appears inside a saved JSON string, without the quotes.
    private static func jsonFragment(_ string: String) -> String? {
        guard let data = try? JSONEncoder().encode(string),
              let quoted = String(data: data, encoding: .utf8), quoted.count >= 2 else { return nil }
        return String(quoted.dropFirst().dropLast())
    }

    // MARK: - Steps

    private static func renamingClashingIds(in incoming: DashboardGraph, against base: DashboardGraph) -> DashboardGraph {
        guard let data = try? JSONEncoder().encode(base),
              let text = String(data: data, encoding: .utf8) else { return incoming }
        let source = text as NSString
        let usedIds = Set(uuidPattern.matches(in: text, range: NSRange(location: 0, length: source.length))
            .map { source.substring(with: $0.range).uppercased() })
        let ownIds = incoming.moduleGroupNodeInstances.map(\.id) + incoming.links.map(\.id)
        var idMap: [UUID: UUID] = [:]
        for id in ownIds where usedIds.contains(id.uuidString) {
            idMap[id] = UUID()
        }
        return incoming.replacingIds(idMap)
    }

    private static func renameClashingVariables(
        in incoming: inout DashboardGraph,
        against base: DashboardGraph,
        tabName: String
    ) -> [VariableRename] {
        let taken = Set(base.variableNodeConfigByNodeId.values.map { normalizeGraphVariableName($0.name) })
        var renames: [VariableRename] = []
        for (key, config) in incoming.variableNodeConfigByNodeId {
            let normalized = normalizeGraphVariableName(config.name)
            guard !normalized.isEmpty, taken.contains(normalized) else { continue }
            var renamed = config
            renamed.name = "\(config.name) (\(tabName))"
            incoming.variableNodeConfigByNodeId[key] = renamed
            let rename = VariableRename(from: config.name.trimmingCharacters(in: .whitespacesAndNewlines), to: renamed.name)
            if !renames.contains(rename) { renames.append(rename) }
        }
        return renames
    }

    /// Shifts the incoming layout down so it sits under the shared graph's nodes, keeping
    /// its own arrangement.
    private static func moveBelow(_ base: DashboardGraph, _ incoming: inout DashboardGraph) {
        guard let baseBottom = base.tileLayouts.values.map(\.position.y).max(),
              let incomingTop = incoming.tileLayouts.values.map(\.position.y).min() else { return }
        let shift = baseBottom + mergedNodeGap - incomingTop
        for key in incoming.tileLayouts.keys {
            incoming.tileLayouts[key]?.position.y += shift
        }
    }

    /// Both graphs' saved forms combined: per-node tables are joined (the tab's entry wins
    /// for an id both hold) and lists are concatenated without repeats. Working on the saved
    /// form covers every `…ByNodeId` table, including ones added later. `tileLayouts`,
    /// whose saved form is a flat key/value list, is joined by the caller.
    private static func mergedSavedForms(_ base: DashboardGraph, _ incoming: DashboardGraph) -> DashboardGraph? {
        guard let baseData = try? JSONEncoder().encode(base),
              let incomingData = try? JSONEncoder().encode(incoming),
              var combined = (try? JSONSerialization.jsonObject(with: baseData)) as? [String: Any],
              let added = (try? JSONSerialization.jsonObject(with: incomingData)) as? [String: Any] else { return nil }
        let joinedElsewhere: Set<String> = ["id", "name", "tileLayouts"]
        for (key, value) in added where !joinedElsewhere.contains(key) {
            switch (combined[key], value) {
            case (let existing as [String: Any], let incomingTable as [String: Any]):
                combined[key] = existing.merging(incomingTable) { _, fromTab in fromTab }
            case (let existing as [Any], let incomingList as [Any]):
                let existingObjects = existing as NSArray
                combined[key] = existing + incomingList.filter { !existingObjects.contains($0) }
            case (nil, _), (is NSNull, _):
                combined[key] = value
            default:
                break
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: combined) else { return nil }
        return try? JSONDecoder().decode(DashboardGraph.self, from: data)
    }

    private static let uuidPattern = try! NSRegularExpression(
        pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
    )
}
