//
//  AIToolResponder.swift
//  Relay
//
//  Answers one question from an AI app, from facts that were already copied. Works off the main
//  thread and changes nothing.
//

import Foundation

nonisolated enum AIToolResponder {
    static let maxBytes = 24_000
    static let historyDays = 14

    /// What has to be copied from the dashboard to answer. Copying is the part on the main thread.
    static func parts(for tool: String) -> Set<AIFactsPart> {
        switch tool {
        case "get_tab": return [.tabs, .devices]
        case "search_variables": return [.variables]
        case "get_history": return [.automations]
        default: return [.app, .tabs, .automations, .devices]
        }
    }

    /// `history` gives what was recorded between two moments, oldest first.
    static func respond(
        tool: String, argumentsJSON: Data, facts: AIFacts, history: @escaping (Date, Date) -> [AutomationHistoryRecord],
        now: Date, timeZone: TimeZone = .current
    ) -> Result<Data, AIToolError> {
        do throws(AIToolError) {
            guard let definition = AIToolCatalog.tools.first(where: { $0.name == tool }) else {
                throw AIToolError(code: "unknown_tool", message: "Relay has no tool called \(AIFacts.clean(tool)).")
            }
            let question = Question(
                inputs: try inputs(argumentsJSON, for: definition), facts: facts, history: history, now: now, timeZone: timeZone
            )
            let reply = try question.answer(tool).data
            guard reply.count <= maxBytes else {
                throw AIToolError(code: "too_long", message: "The answer is too long to send. Ask for something narrower.")
            }
            return .success(reply)
        } catch {
            return .failure(error)
        }
    }

    private static func inputs(_ json: Data, for tool: AIToolDefinition) throws(AIToolError) -> [String: String] {
        let object = json.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        guard let object else { throw AIToolError(code: "bad_input", message: "The inputs aren't valid JSON.") }
        let known = tool.inputs.map(\.name)
        var inputs: [String: String] = [:]
        for (name, value) in object.sorted(by: { $0.key < $1.key }) {
            guard known.contains(name) else {
                let takes = known.isEmpty ? "It takes none." : "It takes \(known.joined(separator: ", "))."
                throw AIToolError(code: "bad_input", message: "\(tool.name) has no input called \(AIFacts.clean(name)). \(takes)")
            }
            if value is NSNull { continue }
            guard let text = value as? String else {
                throw AIToolError(code: "bad_input", message: "\(name) has to be text.")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { inputs[name] = trimmed }
        }
        for input in tool.inputs where input.isRequired && inputs[input.name] == nil {
            throw AIToolError(code: "bad_input", message: "\(tool.name) needs \(input.name). \(input.summary)")
        }
        return inputs
    }
}

// MARK: - One question

private nonisolated struct Question {
    let inputs: [String: String]
    let facts: AIFacts
    let history: (Date, Date) -> [AutomationHistoryRecord]
    let now: Date
    let timeZone: TimeZone

    func answer(_ tool: String) throws(AIToolError) -> AIToolReply {
        switch tool {
        case "relay_status": return status()
        case "list_tabs": return try listTabs()
        case "get_tab": return try tab()
        case "list_automations": return try listAutomations()
        case "get_automation": return try automation()
        case "find_problems": return try findProblems()
        case "list_devices": return try listDevices()
        case "search_variables": return try searchVariables()
        case "explain_trigger": return try explain()
        case "get_history": return try readHistory()
        default: throw AIToolError(code: "unknown_tool", message: "Relay can't answer that.")
        }
    }

    // MARK: Status

    private func status() -> AIToolReply {
        let app = facts.app, problems = AIProblemFinder.problems(in: facts)
        return AIToolReply(fields: [
            "relay_version": .text(app.version),
            "time": .text(stamp(now)),
            "live_mode": .flag(app.isLive),
            "when_not_live": .text(app.holdsWhenNotLive ? "automations that fire by themselves send nothing" : "automations send as usual"),
            "hold_automations": .flag(app.isHeld),
            "sandbox_mode": .flag(app.isSandboxed),
            "automations_run_on": .text(runner),
            "counts": .fields([
                "tabs": .count(facts.tabs.count), "tiles": .count(facts.tabs.reduce(0) { $0 + $1.tiles.count }),
                "triggers": .count(triggers.count), "devices": .count(facts.devices.count),
                "problems": .object(Dictionary(grouping: problems, by: \.severity.rawValue).mapValues { .count($0.count) })
            ]),
            "shared": .fields([
                "people": .flag(facts.policy.showsPeople), "addresses": .flag(facts.policy.showsAddresses), "text": .flag(facts.policy.showsText)
            ]),
            "history_begins": app.historyBegan.map { .text(stamp($0)) } ?? .text("nothing recorded yet")
        ])
    }

    private var runner: String {
        switch facts.app.runner {
        case .thisComputer: return "this computer"
        case .anotherComputer: return facts.app.runnerName ?? "another computer (its name isn't shared)"
        case .findingOut: return "still finding out whether another computer runs them"
        }
    }

    // MARK: Tabs

    private func listTabs() throws(AIToolError) -> AIToolReply {
        let problems = Dictionary(grouping: AIProblemFinder.problems(in: facts).filter { $0.tabID != nil }, by: \.tabID)
        var reply = AIToolReply()
        try reply.add("tabs", facts.tabs, key: \.id.uuidString, limit: 100, cursor: nil) { tab in
            .fields([
                "id": .id(tab.id), "name": .text(tab.name), "position": .count(tab.position), "tiles": .count(tab.tiles.count),
                "problems": .count(problems[tab.id]?.count ?? 0), "synced_from": syncedFrom(tab)
            ])
        }
        // There is no cursor input: a hundred tabs is far more than anyone has.
        reply.fields["next_cursor"] = nil
        return reply
    }

    private func syncedFrom(_ tab: AIFacts.Tab) -> AIJSON? {
        tab.isSynced ? .text(tab.syncedFrom ?? "another computer") : nil
    }

    private func tab() throws(AIToolError) -> AIToolReply {
        guard let id = uuid("tab_id"), let tab = facts.tabs.first(where: { $0.id == id }) else { throw noTab }
        var reply = AIToolReply(fields: ["id": .id(tab.id), "name": .text(tab.name), "synced_from": syncedFrom(tab)])
        try reply.add("tiles", tab.tiles, key: \.id.uuidString, limit: 50, cursor: inputs["cursor"]) { tile in
            .fields([
                "id": .id(tile.id), "name": .text(tile.name), "hidden": tile.isHidden ? .flag(true) : nil,
                "modules": .list(tile.modules.prefix(20).map(module))
            ])
        }
        return reply
    }

    private var noTab: AIToolError { .init(code: "not_found", message: "No tab has that ID. Use list_tabs to find it.") }

    private func module(_ module: AIFacts.Module) -> AIJSON {
        .fields([
            "kind": .text(module.title), "device": module.deviceID.map { .text(deviceName($0)) }, "device_id": module.deviceID.map(AIJSON.id),
            "channel": module.channel.map(AIJSON.count), "text": module.text.map(AIJSON.text),
            "problem": module.problem.map(AIJSON.text), "alerts": module.alerts.map(alerts)
        ])
    }

    private func alerts(_ alerts: AIFacts.OverviewAlerts) -> AIJSON {
        .fields([
            "on": .flag(alerts.isOn), "kinds": .list(alerts.kinds.map(AIJSON.text)),
            "low_battery_percent": .count(alerts.lowBatteryPercent), "critical_battery_percent": .count(alerts.criticalBatteryPercent),
            "receivers": alerts.deviceIDs.map { .list($0.prefix(20).map { .text(deviceName($0)) }) } ?? .text("all")
        ])
    }

    private func deviceName(_ id: UUID) -> String {
        facts.devices.first { $0.deviceID == id }?.name ?? "a device that was removed"
    }

    // MARK: Automations

    /// A tile's own step counts once something is linked to it. Until then nobody made it one.
    private var triggers: [AIFacts.Node] {
        let linked = Set(facts.links.map(\.from))
        return facts.nodes.filter { $0.isTrigger && (!$0.isAutomatic || linked.contains($0.id)) }
    }

    private enum Entry {
        case trigger(AIFacts.Node, about: String, leadsTo: [String])
        case overview(AIFacts.Tab, AIFacts.Tile, AIFacts.OverviewAlerts)

        var id: String {
            switch self {
            case .trigger(let node, _, _): return node.id.uuidString
            case .overview(_, let tile, _): return tile.id.uuidString
            }
        }
    }

    private func listAutomations() throws(AIToolError) -> AIToolReply {
        let names = Dictionary(facts.nodes.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let leads = Dictionary(grouping: facts.links.filter(\.isOn), by: \.from)
        let overviews = facts.tabs.flatMap { tab in
            tab.tiles.compactMap { tile in tile.modules.compactMap(\.alerts).first.map { Entry.overview(tab, tile, $0) } }
        }
        let entries = triggers.map { node in
            Entry.trigger(node, about: about(node), leadsTo: (leads[node.id] ?? []).compactMap { names[$0.to] })
        } + overviews
        let found = entries.filter { entry in
            switch entry {
            case .trigger(let node, let about, let leadsTo): return matches([node.name, node.kind, about, tabName(node.tabID) ?? ""] + leadsTo)
            case .overview(let tab, let tile, let alerts): return matches([tile.name, tab.name, "Wireless Overview alerts"] + alerts.kinds)
            }
        }

        var lastFired: [UUID: Date] = [:]
        for record in history(now.addingTimeInterval(-Double(AIToolResponder.historyDays) * 86_400), now) {
            guard record.kind == .fired || record.kind == .firedNothingLinked, let id = record.nodeID else { continue }
            lastFired[id] = record.until ?? record.at
        }
        var reply = AIToolReply(fields: ["last_fired_goes_back_to": facts.app.historyBegan.map { .text(stamp($0)) }])
        try reply.add("automations", found, key: \.id, limit: 50, cursor: inputs["cursor"]) { entry in
            switch entry {
            case .trigger(let node, let about, let leadsTo):
                return .fields([
                    "id": .id(node.id), "type": .text("trigger"), "name": .text(node.name), "kind": .text(node.kind),
                    "watches": about.isEmpty ? nil : .text(about), "tab": tabName(node.tabID).map(AIJSON.text),
                    "leads_to": .list(leadsTo.prefix(10).map(AIJSON.text)), "leads_to_count": leadsTo.count > 10 ? .count(leadsTo.count) : nil,
                    "last_fired": lastFired[node.id].map { .text(stamp($0)) }
                ])
            case .overview(let tab, let tile, let alerts):
                return .fields([
                    "id": .id(tile.id), "type": .text("wireless_overview_alerts"), "name": .text(tile.name), "tab": .text(tab.name),
                    "alerts": self.alerts(alerts)
                ])
            }
        }
        return reply
    }

    /// "Battery below 25% on Rack A, channel 2".
    private func about(_ node: AIFacts.Node) -> String {
        guard let watch = node.watch else {
            return AIFacts.clean(node.settings.filter { $0.name != "cooldown" }.map { "\($0.name): \($0.value)" }.joined(separator: ", "))
        }
        let what: String
        switch watch.kind {
        case "batteryBelow": what = "Battery below \(plain(watch.limit))%"
        case "rfBelow": what = "RF below \(plain(watch.limit))" + (node.key == "moduleGroup.shure" ? " bars" : "")
        case "audioClip": what = "Audio above \(plain(watch.limit))"
        default: what = watch.kind.reduce(into: "") { $0 += $1.isUppercase ? " \($1.lowercased())" : String($1) }
        }
        let device = node.deviceID.map(deviceName) ?? "no receiver"
        let channel = watch.watchesReceiver ? "" : watch.anyChannel ? ", any channel" : node.channel.map { ", channel \($0)" } ?? ", no channel"
        return "\(what.prefix(1).uppercased())\(what.dropFirst()) on \(device)\(channel)"
    }

    private func plain(_ value: Double?) -> String { value.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? "its limit" }

    private func tabName(_ id: UUID?) -> String? { id.flatMap { id in facts.tabs.first { $0.id == id }?.name } }

    private func automation() throws(AIToolError) -> AIToolReply {
        let trigger = try self.trigger(uuid("trigger_id"))
        let nodes = Dictionary(facts.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let out = Dictionary(grouping: facts.links, by: \.from), into = Dictionary(grouping: facts.links, by: \.to)
        // Nearest first, so a long one loses its far end.
        var order = [trigger.id], seen: Set<UUID> = [trigger.id], next = 0
        while next < order.count {
            for link in out[order[next]] ?? [] where nodes[link.to] != nil && seen.insert(link.to).inserted { order.append(link.to) }
            next += 1
        }
        // What a step reads from, such as the person whose name it sends.
        for id in order {
            for link in into[id] ?? [] where nodes[link.from]?.isTrigger == false && seen.insert(link.from).inserted { order.append(link.from) }
        }
        var reply = AIToolReply(fields: ["id": .id(trigger.id), "name": .text(trigger.name), "watches": .text(about(trigger))])
        try reply.add("steps", order.compactMap { nodes[$0] }, key: \.id.uuidString, limit: 60, cursor: nil) { node in
            let links = (out[node.id] ?? []).filter { nodes[$0.to] != nil }
            return .fields([
                "id": .id(node.id), "name": .text(node.name), "kind": .text(node.kind), "role": .text(node.role),
                "device": node.deviceID.map { .text(deviceName($0)) }, "channel": node.channel.map(AIJSON.count),
                "settings": node.settings.isEmpty ? nil : .list(node.settings.prefix(30).map { .text("\($0.name): \($0.value)") }),
                "more_settings": node.settings.count > 30 ? .count(node.settings.count - 30) : nil,
                "cooldown_seconds": node.watch.map { .number($0.cooldownSeconds) },
                "leads_to": links.isEmpty ? nil : .list(links.prefix(40).map { link in
                    .fields(["id": .id(link.to), "name": .text(nodes[link.to]?.name ?? ""), "switched_off": link.isOn ? nil : .flag(true)])
                })
            ])
        }
        if reply.fields.removeValue(forKey: "next_cursor") != nil {
            reply.fields["note"] = .text("Only the steps nearest the trigger are here.")
        }
        return reply
    }

    private func trigger(_ id: UUID?) throws(AIToolError) -> AIFacts.Node {
        guard let id, let node = facts.nodes.first(where: { $0.id == id && $0.isTrigger }) else {
            throw AIToolError(code: "not_found", message: "No trigger has that ID. Use list_automations to find it.")
        }
        return node
    }

    // MARK: Problems and devices

    private func findProblems() throws(AIToolError) -> AIToolReply {
        var problems = AIProblemFinder.problems(in: facts), reply = AIToolReply()
        if inputs["tab_id"] != nil {
            guard let id = uuid("tab_id"), let tab = facts.tabs.first(where: { $0.id == id }) else { throw noTab }
            problems.removeAll { $0.tabID != id }
            reply.fields["tab"] = .text(tab.name)
            reply.fields["note"] = .text("Automations and devices every tab shares aren't included. Leave tab_id out for those.")
        }
        func key(_ problem: AIProblem) -> String {
            [problem.code, problem.summary] .joined(separator: "|")
                + [problem.tabID, problem.tileID, problem.nodeID, problem.deviceID].map { $0?.uuidString ?? "-" }.joined()
        }
        try reply.add("problems", problems, key: key, limit: 50, cursor: inputs["cursor"]) { problem in
            .fields([
                "severity": .text(problem.severity.rawValue), "code": .text(problem.code), "summary": .text(problem.summary), "fix": .text(problem.fix),
                "tab_id": problem.tabID.map(AIJSON.id), "tile_id": problem.tileID.map(AIJSON.id),
                "step_id": problem.nodeID.map(AIJSON.id), "device_id": problem.deviceID.map(AIJSON.id)
            ])
        }
        if problems.isEmpty { reply.fields["note"] = .text("Relay sees nothing wrong with the setup. It can't tell whether something was set up the way the person meant.") }
        return reply
    }

    private func listDevices() throws(AIToolError) -> AIToolReply {
        var users: [UUID: [String]] = [:]
        func use(_ id: UUID?, _ user: String) {
            if let id, users[id]?.contains(user) != true { users[id, default: []].append(user) }
        }
        for tab in facts.tabs {
            for tile in tab.tiles { for module in tile.modules { use(module.deviceID, "\(tile.name) on \(tab.name)") } }
        }
        let linked = Set(facts.links.flatMap { [$0.from, $0.to] })
        for node in facts.nodes where linked.contains(node.id) { use(node.deviceID, "\(node.name) in an automation") }

        let kind = inputs["kind"]?.lowercased()
        let devices = facts.devices.filter { device in
            kind.map { "\(device.kind) \(device.kindTitle)".lowercased().contains($0) } ?? true
        }
        var reply = AIToolReply()
        try reply.add("devices", devices, key: \.id, limit: 50, cursor: inputs["cursor"]) { device in
            let usedBy = device.deviceID.flatMap { users[$0] } ?? []
            return .fields([
                "id": .text(device.id), "name": .text(device.name), "kind": .text(device.kindTitle), "model": device.model.map(AIJSON.text),
                "state": .text(state(device.health)), "since": device.since.map { .text(stamp($0)) }, "reason": device.reason.map(AIJSON.text),
                "address": device.host.map { host in .text(device.port.map { "\(host):\($0)" } ?? host) },
                "used_by": .list(usedBy.prefix(10).map(AIJSON.text)), "used_by_count": usedBy.count > 10 ? .count(usedBy.count) : nil
            ])
        }
        if devices.isEmpty, kind != nil, !facts.devices.isEmpty {
            reply.fields["kinds"] = .list(Set(facts.devices.map(\.kindTitle)).sorted().prefix(30).map(AIJSON.text))
        }
        return reply
    }

    private func state(_ health: AIFacts.Device.Health) -> String {
        switch health {
        case .online: return "online"
        case .connecting: return "connecting"
        case .notHeardFrom: return "not heard from for a while"
        case .offline: return "offline"
        case .notBeingRead: return "not known: nothing in Relay is reading it now, or Relay doesn't watch this kind"
        case .switchedOff: return "switched off in Settings > External Devices"
        }
    }

    // MARK: Variables

    private func searchVariables() throws(AIToolError) -> AIToolReply {
        let found = facts.variables.filter { matches([$0.name]) }
        var reply = AIToolReply()
        if !facts.hiddenVariables.isEmpty {
            reply.fields["not_shared"] = .object(facts.hiddenVariables.mapValues(AIJSON.count))
        }
        try reply.add("variables", found, key: \.name, limit: 50, cursor: inputs["cursor"]) { variable in
            .fields([
                "name": .text(variable.name), "name_is_replaced": variable.isNameReplaced ? .flag(true) : nil,
                "type": variable.type.map(AIJSON.text), "value": variable.value.map(AIJSON.text), "status": .text(variable.status),
                "seconds_old": variable.updated.map { .number(max(0, now.timeIntervalSince($0)).rounded()) }
            ])
        }
        return reply
    }

    /// Every word asked for is somewhere in there.
    private func matches(_ texts: [String]) -> Bool {
        guard let query = inputs["query"] else { return true }
        let text = texts.joined(separator: " ")
        return query.split(whereSeparator: { $0 == " " || $0 == "_" }).allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }

    // MARK: Why, and what happened

    private func explain() throws(AIToolError) -> AIToolReply {
        let (from, to) = try range(), id = uuid("id")
        let overview = facts.tabs.flatMap(\.tiles).first { $0.id == id && $0.modules.contains { $0.alerts != nil } }
        let name: String, explanation: AITriggerExplanation
        let recorded = history(since: from, to: to)
        if let overview {
            name = overview.name
            explanation = AITriggerExplainer.explainOverviewAlerts(
                tileID: overview.id, facts: facts, history: recorded, from: from, to: to, timeZone: timeZone)
        } else {
            let node = try trigger(id)
            name = node.name
            explanation = AITriggerExplainer.explain(nodeID: node.id, facts: facts, history: recorded, from: from, to: to, timeZone: timeZone)
        }
        func list(_ findings: [AITriggerExplanation.Finding]) -> AIJSON {
            .list(findings.prefix(25).map { finding in
                .fields([
                    "code": .text(finding.code), "text": .text(finding.text), "from": finding.from.map { .text(stamp($0)) },
                    "to": finding.to.map { .text(stamp($0)) }
                ])
            })
        }
        return AIToolReply(fields: [
            "name": .text(name), "from": .text(stamp(from)), "to": .text(stamp(to)), "conclusion": .text(explanation.conclusion),
            "findings": list(explanation.findings), "gaps": list(explanation.gaps),
            "truncated": explanation.findings.count > 25 || explanation.gaps.count > 25 ? .flag(true) : nil
        ])
    }

    /// Only changes are recorded, so this looks back to the last time Relay opened: from there on,
    /// what was going on at `from` is known.
    private func history(since from: Date, to: Date) -> [AutomationHistoryRecord] {
        for days in [1.0, 4] {
            let found = history(from.addingTimeInterval(-days * 86_400), to)
            if found.contains(where: { $0.kind == .appStarted && $0.at <= from }) { return found }
        }
        return history(now.addingTimeInterval(-Double(AIToolResponder.historyDays + 1) * 86_400), to)
    }

    private func readHistory() throws(AIToolError) -> AIToolReply {
        let (from, to) = try range()
        var records = history(from, to)
        if inputs["trigger_id"] != nil {
            let id = try trigger(uuid("trigger_id")).id
            let runs = Set(records.filter { $0.nodeID == id }.compactMap(\.runID))
            let itsOwn: Set<AutomationHistoryRecord.Kind> = [.check, .fired, .firedNothingLinked, .action, .stoppedWaiting]
            records.removeAll { record in
                if [.overviewAlert, .overviewAlertsStarted, .overviewAlertsStopped].contains(record.kind) { return true }
                return itsOwn.contains(record.kind) && record.nodeID != id && record.runID.map(runs.contains) != true
            }
        } else {
            records.removeAll { $0.kind == .check }
        }
        let names = Dictionary(facts.nodes.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var reply = AIToolReply(fields: ["from": .text(stamp(from)), "to": .text(stamp(to))])
        func key(_ record: AutomationHistoryRecord) -> String {
            "\(record.at.timeIntervalSince1970)|\(record.kind.rawValue)|\(record.nodeID?.uuidString ?? "")|\(record.outcome?.rawValue ?? "")"
        }
        try reply.add("lines", Array(records.reversed()), key: key, limit: 100, cursor: inputs["cursor"]) { record in
            .fields([
                "at": .text(stamp(record.check?.from ?? record.at)), "until": (record.check?.to ?? record.until).map { .text(stamp($0)) },
                "event": .text(event(record)), "step": record.nodeID.map { .text(names[$0] ?? "a step that isn't in the open dashboard") },
                "result": record.outcome.map { .text(result($0)) }, "detail": record.detail.map { .text(AIFacts.clean($0)) },
                "times": record.repeats.map(AIJSON.count), "lowest": record.check?.lowest.map(AIJSON.number),
                "highest": record.check?.highest.map(AIJSON.number), "limit": record.check?.limit.map(AIJSON.number),
                "run": record.runID.map { .text(String($0.uuidString.prefix(8))) }
            ])
        }
        return reply
    }

    private func event(_ record: AutomationHistoryRecord) -> String {
        switch record.kind {
        case .appStarted: return "Relay opened"
        case .appQuit: return "Relay quit"
        case .liveModeOn: return "Live Mode on"
        case .liveModeOff: return "Live Mode off"
        case .holdStarted: return "another computer runs the automations"
        case .holdEnded: return "this computer runs the automations"
        case .automationsHeld: return "Hold Automations on"
        case .automationsResumed: return "Hold Automations off"
        case .sandboxOn: return "Sandbox Mode on"
        case .sandboxOff: return "Sandbox Mode off"
        case .fired: return "fired"
        case .firedNothingLinked: return "fired with nothing linked"
        case .action: return "action"
        case .stoppedWaiting: return "stopped while waiting in a Delay or Repeater"
        case .dayFull: return "the day's history is full, so nothing more was saved that day"
        case .overviewAlertsStarted: return "Wireless Overview alerts watching"
        case .overviewAlertsStopped: return "Wireless Overview alerts stopped watching"
        case .overviewAlert: return "Wireless Overview alert"
        case .check:
            switch record.check?.state {
            case .notSetUp: return "not set up"
            case .noReading: return "no reading"
            case .notMet: return "watching, limit not reached"
            case .met: return "past its limit, already fired for it"
            case .coolingDown: return "past its limit, but fired too recently"
            case .changing, nil: return "its answer kept changing"
            }
        }
    }

    private func result(_ outcome: AutomationActionOutcome) -> String {
        switch outcome {
        case .started: return "ran"
        case .sent: return "sent"
        case .failed: return "failed"
        case .heldLiveModeOff: return "not sent: Live Mode was off"
        case .heldOtherComputer: return "not sent: another computer runs the automations"
        case .heldAutomations: return "not sent: Hold Automations was on"
        case .sandboxed: return "not sent: Sandbox Mode was on"
        }
    }

    // MARK: Inputs

    private func uuid(_ name: String) -> UUID? { inputs[name].flatMap(UUID.init(uuidString:)) }

    private func range() throws(AIToolError) -> (from: Date, to: Date) {
        let to = min(try date("to", endOfDay: true) ?? now, now)
        let from = try date("from", endOfDay: false) ?? to.addingTimeInterval(-86_400)
        guard from < to else {
            throw AIToolError(code: "bad_input", message: "`from` has to be before `to`, and before now. It's \(stamp(now)) on this Mac.")
        }
        return (max(from, now.addingTimeInterval(-Double(AIToolResponder.historyDays) * 86_400)), to)
    }

    /// A day by itself means all of it.
    private func date(_ name: String, endOfDay: Bool) throws(AIToolError) -> Date? {
        guard let text = inputs[name] else { return nil }
        for options: ISO8601DateFormatter.Options in [.withInternetDateTime, [.withInternetDateTime, .withFractionalSeconds]] {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.isLenient = false
        for format in ["yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        formatter.dateFormat = "yyyy-MM-dd"
        if let day = formatter.date(from: text) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return endOfDay ? calendar.date(byAdding: .day, value: 1, to: day) : day
        }
        throw AIToolError(code: "bad_input", message: "Relay can't read \(name). Write it like 2026-03-15T08:00.")
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().timeZone(separator: .colon).time(includingFractionalSeconds: false))
    }
}
