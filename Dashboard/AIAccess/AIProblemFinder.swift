//
//  AIProblemFinder.swift
//  Relay
//
//  What's wrong with the open dashboard, with a suggested fix. Works only from `AIFacts`.
//

import Foundation

nonisolated struct AIProblem: Equatable, Sendable {
    enum Severity: String, Sendable, CaseIterable {
        case broken, warning, note
    }

    var code: String
    var severity: Severity
    var summary: String
    var fix: String
    var tabID: UUID?
    var tileID: UUID?
    var nodeID: UUID?
    var deviceID: UUID?
}

nonisolated enum AIProblemFinder {
    /// Worst first, then in dashboard order.
    static func problems(in facts: AIFacts) -> [AIProblem] {
        let found = app(facts) + tiles(facts) + automations(facts) + devices(facts)
        return AIProblem.Severity.allCases.flatMap { severity in found.filter { $0.severity == severity } }
    }

    // MARK: Relay itself

    private static func app(_ facts: AIFacts) -> [AIProblem] {
        guard facts.nodes.contains(where: \.needsInput) else { return [] }
        var found: [AIProblem] = []
        if facts.app.isHeld {
            found.append(.init(code: "automations_held", severity: .warning,
                               summary: "Hold Automations is on, so automations send nothing.",
                               fix: "Press Resume in Relay when automations should send again."))
        }
        if facts.app.isSandboxed {
            found.append(.init(code: "sandbox_mode", severity: .warning,
                               summary: "Sandbox Mode is on, so automations only log what they would send.",
                               fix: "Press Turn Off in Relay's sandbox bar when automations should send again."))
        }
        if facts.app.runner == .anotherComputer {
            let name = facts.app.runnerName ?? "Another computer"
            found.append(.init(code: "runs_elsewhere", severity: .note,
                               summary: "\(name) runs this dashboard's automations, so this computer sends nothing.",
                               fix: "Look at the automations on that computer."))
        }
        if !facts.app.isLive, facts.app.holdsWhenNotLive {
            found.append(.init(code: "outside_live_mode", severity: .note,
                               summary: "Live Mode is off, so automations that fire by themselves send nothing.",
                               fix: "Turn on Live Mode for the service, or change When Not Live in Settings."))
        }
        return found
    }

    // MARK: Tiles

    private static func tiles(_ facts: AIFacts) -> [AIProblem] {
        let switchedOff = switchedOffDevices(facts)
        var found: [AIProblem] = []
        for tab in facts.tabs {
            for tile in tab.tiles {
                for module in tile.modules {
                    func add(_ code: String, _ severity: AIProblem.Severity, _ summary: String, _ fix: String) {
                        found.append(.init(code: code, severity: severity, summary: "\(tile.name) on \(tab.name): \(summary)",
                                           fix: fix, tabID: tab.id, tileID: tile.id, deviceID: module.deviceID))
                    }
                    if let problem = module.problem {
                        add("tile_setup", .broken, "\(module.title), \(problem).", fix(forTileProblem: problem))
                    }
                    if let id = module.deviceID, let device = switchedOff[id] {
                        add("device_disabled", .broken, "\(module.title) uses \(device), which is switched off.",
                            "Turn it on in Settings > External Devices.")
                    }
                    guard let alerts = module.alerts else { continue }
                    if !alerts.isOn {
                        add("overview_alerts_off", .note, "its alerts are switched off.", "Turn on Alerts in the tile's settings.")
                    } else {
                        add("overview_alerts_tab", .note, "its alerts work only while this tab is showing.",
                            "Keep the tab showing, or add an automation, which works on any tab.")
                    }
                }
            }
        }
        return found
    }

    private static func fix(forTileProblem problem: String) -> String {
        if problem.contains("Planning Center") { return "Sign in to Planning Center in Settings." }
        if problem.contains("newer Relay") { return "Update Relay on this computer." }
        if problem.contains("receiver") || problem.contains("channel") { return "Pick a receiver and channel in the tile's settings." }
        return "Choose it in the tile's settings."
    }

    // MARK: Automations

    private static func automations(_ facts: AIFacts) -> [AIProblem] {
        let nodes = Dictionary(facts.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let devices = Set(facts.devices.compactMap(\.deviceID)), switchedOff = switchedOffDevices(facts)
        var found: [AIProblem] = []
        var fed = Set<UUID>(), leadsOn = Set<UUID>(), linked = Set<UUID>()

        for link in facts.links {
            guard let from = nodes[link.from], let to = nodes[link.to] else {
                let end = nodes[link.from] ?? nodes[link.to]
                found.append(.init(code: "link_dangling", severity: .note,
                                   summary: "A link\(end.map { " on \($0.name)" } ?? "") goes to a step that was deleted. Relay ignores it.",
                                   fix: "Nothing needs doing.", nodeID: end?.id))
                continue
            }
            linked.formUnion([from.id, to.id])
            if link.isOn {
                fed.insert(to.id)
                leadsOn.insert(from.id)
            } else {
                found.append(.init(code: "link_off", severity: .warning,
                                   summary: "The link from \(from.name) to \(to.name) is switched off.",
                                   fix: "Turn it on in the Automation view, if it should work.", tabID: from.tabID, nodeID: to.id))
            }
        }

        // A tile's own step is always there. Until something links to it, nobody asked it to work.
        for node in facts.nodes where !node.isAutomatic || linked.contains(node.id) {
            func add(_ code: String, _ severity: AIProblem.Severity, _ summary: String, _ fix: String) {
                found.append(.init(code: code, severity: severity, summary: summary, fix: fix,
                                   tabID: node.tabID, nodeID: node.id, deviceID: node.deviceID))
            }
            if let id = node.deviceID {
                if !devices.contains(id) {
                    add("device_removed", .broken, "\(node.name) uses a device that is no longer in Relay.", "Choose another device in its settings.")
                } else if let device = switchedOff[id] {
                    add("device_disabled", .broken, "\(node.name) uses \(device), which is switched off.", "Turn it on in Settings > External Devices.")
                }
            }
            if node.needsInput, !fed.contains(node.id) {
                add("node_no_input", .broken, "Nothing leads to \(node.name), so it never runs.", "Link a trigger to it, or delete it.")
            }
            guard node.isTrigger else { continue }
            if let missing = missingSetup(node) {
                add("trigger_not_set_up", .broken, "\(node.name) \(missing)", "Finish setting it up in the Automation view.")
            }
            if !leadsOn.contains(node.id) {
                add("trigger_not_linked", .warning, "\(node.name) doesn't lead to anything.", "Link it to what it should do.")
            }
            if let missing = missingSource(of: node, in: facts) {
                add("trigger_no_source", .broken, "\(node.name) \(missing.summary)", missing.fix)
            }
        }
        return found
    }

    /// What a trigger still needs chosen, or nil.
    static func missingSetup(_ node: AIFacts.Node) -> String? {
        switch node.key {
        case "moduleGroup.shure", "moduleGroup.sennheiser":
            guard node.deviceID != nil, let watch = node.watch else { return "has no receiver chosen." }
            return node.channel == nil && !watch.anyChannel && !watch.watchesReceiver ? "has no channel chosen." : nil
        case "moduleGroup.valueTrigger":
            return node.settings.contains { $0.name == "variable" } ? nil : "has no variable chosen."
        default:
            return nil
        }
    }

    /// Triggers that hear through a tile. A wireless trigger isn't one: in Live Mode it keeps its
    /// own receiver connected.
    static func missingSource(of node: AIFacts.Node, in facts: AIFacts) -> (summary: String, fix: String)? {
        let needs: (module: String, tile: String)
        switch node.key {
        case "moduleGroup.dbThreshold": needs = ("dbReader", "dB Reader")
        case "moduleGroup.transcription", "moduleGroup.wordTrigger": needs = ("liveTranscription", "Live Transcription")
        case "moduleGroup.proPresenterTrigger": needs = ("proPresenter", "ProPresenter")
        case dawKey: needs = ("dawTransport", "DAW Transport")
        default: return nil
        }
        // A hidden tile does nothing, and another computer runs a synced tab's tiles.
        let has = facts.tabs.contains { tab in
            !tab.isSynced && tab.tiles.contains { !$0.isHidden && $0.modules.contains { $0.kind == needs.module } }
        }
        guard !has else { return nil }
        let summary = node.key == dawKey
            ? "may have nothing to listen to: no tab has a visible DAW Transport tile."
            : "has nothing to listen to: no tab has a visible \(needs.tile) tile."
        return (summary, "Add a \(needs.tile) tile, or show the one that's hidden.")
    }

    private static let dawKey = "moduleGroup.dawTransportTrigger"

    // MARK: Devices

    private static func devices(_ facts: AIFacts) -> [AIProblem] {
        facts.devices.compactMap { device in
            guard device.health == .offline || device.health == .notHeardFrom else { return nil }
            let what = device.health == .offline ? "is offline" : "hasn't been heard from for a while"
            return AIProblem(code: "device_offline", severity: .warning,
                             summary: "\(device.name) \(what)\(device.reason.map { ": \($0)" } ?? ".")",
                             fix: "Check its power and network, then its address in Relay's settings.", deviceID: device.deviceID)
        }
    }

    private static func switchedOffDevices(_ facts: AIFacts) -> [UUID: String] {
        Dictionary(facts.devices.compactMap { device in
            device.isEnabled ? nil : device.deviceID.map { ($0, device.name) }
        }, uniquingKeysWith: { first, _ in first })
    }
}
