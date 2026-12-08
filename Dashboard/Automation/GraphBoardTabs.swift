import Foundation

/// A tab whose tiles give nodes on the dashboard's automation board.
struct GraphBoardTab: Equatable {
    let id: UUID
    let name: String
    let tiles: [DashboardTileModel]
}

/// A dashboard has one automation board, shared by its tabs. Nodes that come from tiles
/// (Word Trigger, dB Threshold, Time, People, ...) appear for every tab, each labelled with
/// the tab it comes from. Tabs synced from another computer and mirrored LAN tabs aren't
/// on it: their automation belongs to the computer they come from.
enum GraphBoardTabs {

    static func isOnSharedBoard(_ tab: DashboardTab) -> Bool {
        tab.automationMode == .universal
            && tab.lanMirrorShareId == nil
            && (tab.syncGroupID == nil || tab.syncIsOwner)
    }

    /// The board's tabs other than the selected one, in tab order. Empty when the selected
    /// tab keeps automation of its own (a tab synced from another computer).
    static func others(in tabs: [DashboardTab], selectedTabId: UUID) -> [GraphBoardTab] {
        if let selected = tabs.first(where: { $0.id == selectedTabId }), !isOnSharedBoard(selected) {
            return []
        }
        return tabs
            .filter { $0.id != selectedTabId && isOnSharedBoard($0) }
            .map { GraphBoardTab(id: $0.id, name: $0.name, tiles: $0.tiles) }
    }

    /// The tab whose Word Trigger node (from its Live Transcription tile) holds the rules that
    /// standalone Word Trigger nodes share, so it's the same node whichever tab is selected:
    /// the tab pinned in the shared graph while it's still on the board, else the first board
    /// tab with a Live Transcription tile, else the selected tab.
    static func wordTriggerConfigTabId(in tabs: [DashboardTab], selectedTabId: UUID, universalGraph: DashboardGraph? = nil) -> UUID {
        guard let selected = tabs.first(where: { $0.id == selectedTabId }), isOnSharedBoard(selected) else {
            return selectedTabId
        }
        if let pinned = validPin(universalGraph?.wordTriggerConfigTabId, in: tabs) { return pinned }
        return firstTranscriptionTabId(in: tabs) ?? selectedTabId
    }

    /// The shared graph with `wordTriggerConfigTabId` set to the first board tab with a Live
    /// Transcription tile, when it's unset or its tab has left the board. A pinned tab keeps
    /// the pin after its transcription tile is removed, so its rules aren't lost. Nil when
    /// nothing needs to change.
    ///
    /// Rules saved while no tab had a transcription tile (kept on the selected tab's node), or
    /// on a pinned tab that's gone, move onto the new pin's node, so they fire from its tile
    /// straight away. Tabs with a transcription tile keep their own rules.
    static func pinningWordTriggerTab(tabs: [DashboardTab], universalGraph: DashboardGraph?) -> DashboardGraph? {
        if validPin(universalGraph?.wordTriggerConfigTabId, in: tabs) != nil { return nil }
        let pin = firstTranscriptionTabId(in: tabs)
        guard pin != universalGraph?.wordTriggerConfigTabId else { return nil }
        if pin == nil && universalGraph == nil { return nil }
        var graph = universalGraph ?? DashboardGraph()
        graph.wordTriggerConfigTabId = pin
        if let pin {
            let key = "moduleGroup.transcription"
            let listening = tabs
                .filter { isOnSharedBoard($0) && hasTranscriptionTile($0.tiles) }
                .map { ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: $0.id, groupKey: key) }
            graph.mergeOrphanedWordTriggerConfigs(
                into: ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: pin, groupKey: key),
                keeping: Set(listening))
        }
        return graph
    }

    /// What a standalone Word Trigger node says when nothing can hear its rules. They belong
    /// to the Live Transcription node of `configTabId`, so they only fire while that tab has a
    /// Live Transcription tile. Nil while it has one. `board` is every tab on the board,
    /// selected tab included.
    static func standaloneWordTriggerWarning(board: [GraphBoardTab], configTabId: UUID) -> String? {
        let configTab = board.first { $0.id == configTabId }
        if let configTab, hasTranscriptionTile(configTab.tiles) { return nil }
        guard board.count > 1, let name = configTab?.name else {
            return "This tab has no Live Transcription tile, so these rules won\u{2019}t fire. Add one to hear them."
        }
        return "\u{201C}\(name)\u{201D} has no Live Transcription tile, so these rules won\u{2019}t fire. Add one to \u{201C}\(name)\u{201D} to hear them."
    }

    private static func hasTranscriptionTile(_ tiles: [DashboardTileModel]) -> Bool {
        tiles.contains { tile in
            (tile.modules ?? []).contains { module in
                if case .liveTranscription = module.kind { return true }
                return false
            }
        }
    }

    private static func validPin(_ pin: UUID?, in tabs: [DashboardTab]) -> UUID? {
        guard let pin, tabs.contains(where: { $0.id == pin && isOnSharedBoard($0) }) else { return nil }
        return pin
    }

    private static func firstTranscriptionTabId(in tabs: [DashboardTab]) -> UUID? {
        tabs.first { isOnSharedBoard($0) && hasTranscriptionTile($0.tiles) }?.id
    }

    /// The shared graph with a Button trigger node for every canvas Button on the tabs that
    /// share it, and none for Buttons that are gone. Nil when nothing needs to change.
    static func reconciledButtonTriggers(tabs: [DashboardTab], universalGraph: DashboardGraph?) -> DashboardGraph? {
        var buttonIds: Set<UUID> = []
        for tab in tabs where tab.automationMode == .universal {
            buttonIds.formUnion(tab.currentButtonModuleIds())
        }
        if buttonIds.isEmpty && universalGraph == nil { return nil }
        var graph = universalGraph ?? DashboardGraph()
        guard graph.reconcileButtonTriggerNodes(buttonModuleIds: buttonIds) else { return nil }
        return graph
    }

}

extension GraphBoardTabs {
    /// The shared graph with a duplicated tab's nodes wired like the original's: each of the
    /// original tab's tile, Button and canvas nodes gets a copy for the new tab, with its
    /// settings, layout and links. Links go to the same action nodes, so the copy fires the
    /// same automation from its own tiles; actions and other graph-only nodes aren't copied.
    /// The copies sit below the board, in the original's arrangement. Nil when the original
    /// tab has nothing on the board.
    ///
    /// - `tileIdMap`, `moduleIdMap`: as for `DashboardGraph.duplicatedForTab`.
    static func copyingTabAutomation(
        from oldTabId: UUID, to newTabId: UUID,
        tileIdMap: [UUID: UUID], moduleIdMap: [UUID: UUID],
        in graph: DashboardGraph
    ) -> DashboardGraph? {
        var idMap = tileIdMap.merging(moduleIdMap) { tileId, _ in tileId }
        for key in ModuleGraphNodeCatalog.automatedNodeKeys.union(ModuleGraphNodeCatalog.keptForPlannedAutomationNodeKeys) {
            idMap[ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: oldTabId, groupKey: key)] =
                ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: newTabId, groupKey: key)
        }
        let replacements = Dictionary(idMap.map { ($0.key.uuidString, $0.value.uuidString) },
                                      uniquingKeysWith: { first, _ in first })
        let pattern = uuidPattern

        func mentionsTab(_ text: String) -> Bool {
            let source = text as NSString
            return pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
                .contains { replacements[source.substring(with: $0.range).uppercased()] != nil }
        }
        func remappedText(_ text: String) -> String {
            let source = text as NSString
            var output = ""
            var copiedUpTo = 0
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                guard let replacement = replacements[source.substring(with: match.range).uppercased()] else { continue }
                output += source.substring(with: NSRange(location: copiedUpTo, length: match.range.location - copiedUpTo))
                output += replacement
                copiedUpTo = match.range.location + match.range.length
            }
            return output + source.substring(from: copiedUpTo)
        }
        func remappedValue(_ value: Any) -> Any? {
            if let string = value as? String { return remappedText(string) }
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(remappedText(text).utf8), options: [.fragmentsAllowed])
        }
        func text(_ value: Any) -> String {
            if let string = value as? String { return string }
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }

        guard let data = try? JSONEncoder().encode(graph),
              var form = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var changed = false
        let notNodeData: Set<String> = ["id", "name", "tileLayouts", "wordTriggerConfigTabId"]
        for (table, value) in form where !notNodeData.contains(table) {
            if var dictionary = value as? [String: Any] {
                for (key, entry) in dictionary where mentionsTab(key) {
                    let newKey = remappedText(key)
                    guard dictionary[newKey] == nil, let newEntry = remappedValue(entry) else { continue }
                    dictionary[newKey] = newEntry
                    changed = true
                }
                form[table] = dictionary
            } else if var list = value as? [Any] {
                let existing = Set(list.map(text))
                for element in list {
                    let elementText = text(element)
                    guard mentionsTab(elementText) else { continue }
                    if table == "links", var link = remappedValue(element) as? [String: Any] {
                        link["id"] = UUID().uuidString
                        list.append(link)
                        changed = true
                    } else if table == "moduleGroupNodeInstances" || element is String,
                              let copy = remappedValue(element), !existing.contains(text(copy)) {
                        list.append(copy)
                        changed = true
                    }
                }
                form[table] = list
            }
        }

        var copiedLayouts: [UUID: TileGraphLayout] = [:]
        for (oldId, layout) in graph.tileLayouts {
            guard let newId = idMap[oldId], graph.tileLayouts[newId] == nil else { continue }
            copiedLayouts[newId] = layout
        }
        guard changed || !copiedLayouts.isEmpty else { return nil }
        if let boardBottom = graph.tileLayouts.values.map(\.position.y).max(),
           let copiesTop = copiedLayouts.values.map(\.position.y).min() {
            let shift = boardBottom + GlobalAutomationMerge.mergedNodeGap - copiesTop
            for id in copiedLayouts.keys { copiedLayouts[id]?.position.y += shift }
        }

        guard let output = try? JSONSerialization.data(withJSONObject: form),
              var result = try? JSONDecoder().decode(DashboardGraph.self, from: output) else { return nil }
        result.tileLayouts = graph.tileLayouts.merging(copiedLayouts) { original, _ in original }
        return result
    }

    private static let uuidPattern = try! NSRegularExpression(
        pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
    )
}

extension DashboardGraph {
    /// Moves Word Trigger rules that no node uses any more onto `canonicalNodeId`, merging by
    /// phrase, and repoints links from their rule ports to the matching rule there. Rules are
    /// left in place for standalone Word Trigger nodes and for every id in `kept` (each
    /// board tab's Live Transcription node, and the node standalone nodes share).
    mutating func mergeOrphanedWordTriggerConfigs(into canonicalNodeId: UUID, keeping kept: Set<UUID>) {
        let canonicalKey = canonicalNodeId.uuidString
        var keptKeys = Set(kept.map(\.uuidString))
        keptKeys.insert(canonicalKey)
        for instance in moduleGroupNodeInstances where instance.groupKey == "moduleGroup.wordTrigger" {
            keptKeys.insert(instance.id.uuidString)
        }
        let orphanedKeys = wordTriggerConfigByNodeId.keys.filter { !keptKeys.contains($0) }
        guard !orphanedKeys.isEmpty else { return }

        var canonicalConfig = wordTriggerConfigByNodeId[canonicalKey] ?? WordTriggerConfig(rules: [])
        var canonicalRuleIdByPhrase: [String: UUID] = [:]
        for rule in canonicalConfig.rules {
            let phraseKey = rule.phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !phraseKey.isEmpty else { continue }
            canonicalRuleIdByPhrase[phraseKey] = rule.id
        }

        for orphanKey in orphanedKeys {
            defer { wordTriggerConfigByNodeId.removeValue(forKey: orphanKey) }
            guard let orphanNodeId = UUID(uuidString: orphanKey) else { continue }
            for orphanRule in wordTriggerConfigByNodeId[orphanKey]?.rules ?? [] {
                let phraseKey = orphanRule.phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !phraseKey.isEmpty else { continue }

                let canonicalRuleId: UUID
                if let existingId = canonicalRuleIdByPhrase[phraseKey] {
                    canonicalRuleId = existingId
                } else {
                    canonicalConfig.rules.append(orphanRule)
                    canonicalRuleIdByPhrase[phraseKey] = orphanRule.id
                    canonicalRuleId = orphanRule.id
                }

                let oldPortId = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: orphanNodeId, ruleId: orphanRule.id)
                let newPortId = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: canonicalNodeId, ruleId: canonicalRuleId)
                for index in links.indices where links[index].fromPortId == oldPortId {
                    links[index].fromPortId = newPortId
                }
                nodeIdByPortId.removeValue(forKey: oldPortId)
                nodeIdByPortId[newPortId] = canonicalNodeId
            }
        }

        wordTriggerConfigByNodeId[canonicalKey] = canonicalConfig
    }
}
