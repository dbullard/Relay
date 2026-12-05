//
//  GraphNodeOverview.swift
//  Relay Dashboard
//
//  The overview panel's list of Automation-view nodes: what each node is, what it's
//  connected to and whether it needs attention. Pure value types, built from what
//  `GraphDashboardView` already knows, so the rules can be unit tested.
//

import Foundation

enum GraphNodeOverview {

    // MARK: - Inputs

    /// One node as the graph sees it.
    struct NodeInput: Equatable {
        var id: UUID
        /// The name the node's card shows (a console's device name, a tile's name, "Delay").
        var name: String
        /// What kind of node it is when that differs from its name ("Audio Console", "OSC Send").
        var kindTitle: String
        var category: GraphNodeCategory
        var role: GraphLinkNodeRole
        var isHidden: Bool
        /// Graph-only nodes can be deleted from the graph; canvas-backed ones can't.
        var isDeletable: Bool
    }

    /// A link with its ends resolved to node ids.
    struct LinkInput: Equatable {
        var id: UUID
        var fromNodeId: UUID
        var toNodeId: UUID
        var isEnabled: Bool
    }

    // MARK: - Output

    enum Status: Equatable {
        case ok
        /// A run failed, or the node can't work as set up (the text says why).
        case error(String)
        /// The node acts on what's linked into it, and nothing enabled is.
        case noInput
        /// A trigger, source or utility with no links at all.
        case notConnected

        var needsAttention: Bool {
            switch self {
            case .error, .noInput: return true
            case .ok, .notConnected: return false
            }
        }
    }

    struct Row: Identifiable, Equatable {
        var id: UUID
        var name: String
        var kindTitle: String
        var category: GraphNodeCategory
        var isHidden: Bool
        var isDeletable: Bool
        /// Names of the nodes linked into this one (enabled links), sorted.
        var inputs: [String]
        /// Names of the nodes this one links to (enabled links), sorted.
        var outputs: [String]
        /// Links into or out of this node that are switched off.
        var disabledLinkCount: Int
        var status: Status

        /// "Trigger" or "Destination · Audio Console".
        var typeLine: String {
            let type = GraphNodeOverview.typeName(for: category)
            let kind = kindTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kind.isEmpty,
                  kind.localizedCaseInsensitiveCompare(name) != .orderedSame,
                  kind.localizedCaseInsensitiveCompare(type) != .orderedSame else { return type }
            return "\(type) · \(kind)"
        }

        /// "From Time · To FOH Console, Delay", or nil when the node has no enabled links.
        var connectionLine: String? {
            var parts: [String] = []
            if !inputs.isEmpty { parts.append("From " + GraphNodeOverview.list(inputs)) }
            if !outputs.isEmpty { parts.append("To " + GraphNodeOverview.list(outputs)) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        /// The row's links line: the connections, or "Not connected". Nil for a node that
        /// needs input and has no enabled links at all, because its "No input" line
        /// already says nothing is linked to it.
        var connectionSummary: String? {
            if let connectionLine { return connectionLine }
            if status == .noInput { return nil }
            return "Not connected"
        }

        /// "1 link off", or nil.
        var disabledLinksLine: String? {
            guard disabledLinkCount > 0 else { return nil }
            return disabledLinkCount == 1 ? "1 link off" : "\(disabledLinkCount) links off"
        }
    }

    enum SectionKind: Hashable {
        case needsAttention
        case category(GraphNodeCategory)
    }

    struct Section: Identifiable, Equatable {
        var kind: SectionKind
        var title: String
        var rows: [Row]
        var id: SectionKind { kind }
    }

    struct Snapshot: Equatable {
        var tabId: UUID
        var rows: [Row]
        var sections: [Section]

        static func empty(tabId: UUID) -> Snapshot {
            Snapshot(tabId: tabId, rows: [], sections: [])
        }
    }

    // MARK: - Rules

    /// Category order in the panel: where automations start, then where they end up.
    static let categoryOrder: [GraphNodeCategory] = [.triggers, .sources, .utility, .actions, .destinations, .unknown]

    /// Roles that do nothing unless something is linked into them.
    static func needsInput(_ role: GraphLinkNodeRole) -> Bool {
        switch role {
        case .action, .actionWithResults, .destinationAction, .consoleDestination, .vistaDestination,
             .repeater, .delay, .condition, .merge:
            return true
        case .trigger, .buttonTrigger, .variable, .source, .unknown:
            return false
        }
    }

    static func typeName(for category: GraphNodeCategory) -> String {
        switch category {
        case .triggers: return "Trigger"
        case .sources: return "Source"
        case .actions: return "Action"
        case .destinations: return "Destination"
        case .utility: return "Utility"
        case .unknown: return "Node"
        }
    }

    static func sectionTitle(for category: GraphNodeCategory) -> String {
        switch category {
        case .triggers: return "Triggers"
        case .sources: return "Sources"
        case .actions: return "Actions"
        case .destinations: return "Destinations"
        case .utility: return "Utility"
        case .unknown: return "Other"
        }
    }

    /// At most three names, then "+2".
    static func list(_ names: [String], limit: Int = 3) -> String {
        guard names.count > limit else { return names.joined(separator: ", ") }
        return names.prefix(limit).joined(separator: ", ") + " +\(names.count - limit)"
    }

    // MARK: - Build

    /// - Parameters:
    ///   - errors: The node's current problem in words, keyed by node id. Errors win over
    ///     every other status.
    static func build(
        tabId: UUID,
        nodes: [NodeInput],
        links: [LinkInput],
        errors: [UUID: String]
    ) -> Snapshot {
        // First occurrence wins, as on the canvas.
        var seen = Set<UUID>()
        let uniqueNodes = nodes.filter { seen.insert($0.id).inserted }
        let nameById = Dictionary(uniqueKeysWithValues: uniqueNodes.map { ($0.id, $0.name) })

        // Links to nodes that no longer exist are left over from deletions; ignore them.
        let liveLinks = links.filter { link in
            link.fromNodeId != link.toNodeId
                && nameById[link.fromNodeId] != nil
                && nameById[link.toNodeId] != nil
        }

        var inputsById: [UUID: Set<UUID>] = [:]
        var outputsById: [UUID: Set<UUID>] = [:]
        var disabledCountById: [UUID: Int] = [:]
        var anyLinkIds = Set<UUID>()
        for link in liveLinks {
            anyLinkIds.insert(link.fromNodeId)
            anyLinkIds.insert(link.toNodeId)
            if link.isEnabled {
                inputsById[link.toNodeId, default: []].insert(link.fromNodeId)
                outputsById[link.fromNodeId, default: []].insert(link.toNodeId)
            } else {
                disabledCountById[link.fromNodeId, default: 0] += 1
                disabledCountById[link.toNodeId, default: 0] += 1
            }
        }

        func names(_ ids: Set<UUID>?) -> [String] {
            (ids ?? []).compactMap { nameById[$0] }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        let rows: [Row] = uniqueNodes.map { node in
            let inputs = names(inputsById[node.id])
            let outputs = names(outputsById[node.id])
            let status: Status = {
                if let message = errors[node.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !message.isEmpty {
                    return .error(message)
                }
                if needsInput(node.role) && inputs.isEmpty { return .noInput }
                if !anyLinkIds.contains(node.id) { return .notConnected }
                return .ok
            }()
            return Row(
                id: node.id,
                name: node.name,
                kindTitle: node.kindTitle,
                category: node.category,
                isHidden: node.isHidden,
                isDeletable: node.isDeletable,
                inputs: inputs,
                outputs: outputs,
                disabledLinkCount: disabledCountById[node.id] ?? 0,
                status: status
            )
        }

        let byName: (Row, Row) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var sections: [Section] = []

        // A hidden node's problems still matter: hiding it doesn't stop it running.
        // Each node appears once: one that needs attention is listed there, not again
        // under its category.
        let attention = rows.filter { $0.status.needsAttention }.sorted(by: byName)
        if !attention.isEmpty {
            sections.append(Section(kind: .needsAttention, title: "Needs Attention", rows: attention))
        }
        for category in categoryOrder {
            let inCategory = rows
                .filter { $0.category == category && !$0.status.needsAttention }
                .sorted(by: byName)
            guard !inCategory.isEmpty else { continue }
            sections.append(Section(kind: .category(category), title: sectionTitle(for: category), rows: inCategory))
        }

        return Snapshot(tabId: tabId, rows: rows, sections: sections)
    }

    /// Sections narrowed to rows whose name, type or connected names contain the query.
    /// Section order is kept; empty sections are dropped.
    static func filter(_ sections: [Section], query: String) -> [Section] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sections }
        return sections.compactMap { section in
            let rows = section.rows.filter { row in
                let haystack = [row.name, row.typeLine] + row.inputs + row.outputs
                return haystack.contains { $0.localizedCaseInsensitiveContains(q) }
            }
            return rows.isEmpty ? nil : Section(kind: section.kind, title: section.title, rows: rows)
        }
    }
}
