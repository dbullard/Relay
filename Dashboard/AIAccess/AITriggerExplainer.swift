//
//  AITriggerExplainer.swift
//  Relay
//
//  Answers "why did or didn't it fire?" from the automation history and the open dashboard.
//  It says what was recorded, and says so when nothing was.
//

import Foundation

nonisolated struct AITriggerExplanation: Equatable, Sendable {
    struct Finding: Equatable, Sendable {
        var code: String
        var text: String
        var from: Date?
        var to: Date?
    }

    var conclusion: String
    /// Most likely cause first.
    var findings: [Finding] = []
    /// When nothing was recorded, and why.
    var gaps: [Finding] = []
}

nonisolated enum AITriggerExplainer {
    /// Waiting for the first reading after connecting is normal. Only a longer wait is a cause.
    static let shortestNoReading: TimeInterval = 60

    /// `history` may begin before `from`, so what was already going on then is known.
    static func explain(
        nodeID: UUID, facts: AIFacts, history: [AutomationHistoryRecord], from: Date, to: Date, timeZone: TimeZone = .current
    ) -> AITriggerExplanation {
        guard let node = facts.nodes.first(where: { $0.id == nodeID && $0.isTrigger }) else {
            return .init(conclusion: "That trigger isn't in the open dashboard.")
        }
        let period = Period(history: history, dashboardID: facts.app.dashboardID, from: from, to: to,
                            began: facts.app.historyBegan, timeZone: timeZone)
        let problems = AIProblemFinder.problems(in: facts)
        let now = problems.filter { problem in
            problem.nodeID == nodeID && problem.code != "link_off" && problem.code != "link_dangling"
                || problem.code == "device_offline" && problem.deviceID != nil && problem.deviceID == node.deviceID
        }.map { AITriggerExplanation.Finding(code: $0.code, text: "Now: \($0.summary) \($0.fix)") }

        let fires = period.records.filter { ($0.kind == .fired || $0.kind == .firedNothingLinked) && $0.nodeID == nodeID }
        var answer = fires.isEmpty ? quiet(node, facts: facts, problems: problems, period: period) : fired(fires, facts: facts, period: period)
        if !fires.isEmpty { answer.findings += readings(node, period: period).map(\.finding) }
        answer.findings += now
        answer.gaps = period.gaps
        return answer
    }

    // MARK: It fired

    private static func fired(_ fires: [AutomationHistoryRecord], facts: AIFacts, period: Period) -> AITriggerExplanation {
        let names = Dictionary(facts.nodes.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let runs = Set(fires.compactMap(\.runID))
        let count = fires.reduce(0) { $0 + ($1.repeats ?? 1) }
        let firstTime = period.clock(fires[0].at)
        let start = count == 1 ? "It fired at \(firstTime)" : "It fired \(count) times, first at \(firstTime)"

        guard fires.contains(where: { $0.kind == .fired }) else {
            return .init(conclusion: "\(start), but nothing was linked to it.", findings: [
                .init(code: "nothing_linked", text: "It fired with nothing linked to it.", from: fires[0].at, to: fires.last?.at)
            ])
        }

        /// The last word on each action of each run. "Started" only counts when nothing better came.
        struct Key: Hashable { var run: UUID?; var node: UUID? }
        var results: [Key: AutomationHistoryRecord] = [:], order: [Key] = []
        for record in period.records where record.kind == .action && record.runID.map(runs.contains) == true {
            let key = Key(run: record.runID, node: record.nodeID)
            if results[key] == nil { order.append(key) }
            if results[key] == nil || record.outcome != .started { results[key] = record }
        }
        let actions = order.compactMap { results[$0] }
        let stopped = period.records.filter { $0.kind == .stoppedWaiting && $0.runID.map(runs.contains) == true }

        func name(_ record: AutomationHistoryRecord) -> String {
            record.nodeID.flatMap { names[$0] } ?? "A step that has since been deleted"
        }
        func findings(_ outcome: AutomationActionOutcome, _ code: String, _ text: (String) -> String) -> [AITriggerExplanation.Finding] {
            let matching = actions.filter { $0.outcome == outcome }
            let groups = Dictionary(grouping: matching) { "\(name($0))|\($0.detail ?? "")" }
            return groups.values.sorted { $0[0].at < $1[0].at }.map { group in
                var line = text(name(group[0]))
                if let detail = group[0].detail { line += " It said: \(detail)" }
                let times = group.reduce(0) { $0 + ($1.repeats ?? 1) }
                if times > 1 { line += " (\(times) times)" }
                return .init(code: code, text: line, from: group[0].at, to: group.last?.until ?? group.last?.at)
            }
        }

        let held = findings(.heldLiveModeOff, "held_live_mode_off") { "\($0) wasn't sent, because Live Mode was off." }
            + findings(.heldOtherComputer, "held_other_computer") { "\($0) wasn't sent from here, because another computer runs the automations." }
            + findings(.heldAutomations, "held_automations") { "\($0) wasn't sent, because Hold Automations was on." }
            + findings(.sandboxed, "sandboxed") { "\($0) was only logged, because Sandbox Mode was on." }
        let stops = stopped.map {
            AITriggerExplanation.Finding(code: "stopped_waiting", text: "It was stopped while waiting in a Delay or Repeater.", from: $0.at, to: nil)
        }
        let failed = findings(.failed, "failed") { "\($0) failed." }
        let sent = findings(.sent, "sent") { "\($0) was sent. Relay can't always tell whether it arrived." }
        let ran = findings(.started, "ran") { "\($0) ran. It doesn't report whether it worked." }
        let all = held + stops + failed + sent + ran

        let ending: String
        if let first = held.first ?? stops.first ?? failed.first {
            ending = ". " + first.text
        } else if !sent.isEmpty || !ran.isEmpty {
            ending = ", and what it leads to ran."
        } else {
            ending = ". Relay didn't record what happened next."
        }
        return .init(conclusion: start + ending, findings: all)
    }

    // MARK: It didn't fire

    private static func quiet(_ node: AIFacts.Node, facts: AIFacts, problems: [AIProblem], period: Period) -> AITriggerExplanation {
        let isWireless = node.watch != nil || node.key == "moduleGroup.shure" || node.key == "moduleGroup.sennheiser"
        let seen = readings(node, period: period)
        var findings = seen.map(\.finding)
        findings += (isWireless ? period.notLive : []).map {
            .init(code: "live_mode_off", text: "Live Mode was off \(period.during($0)).", from: $0.start, to: $0.end)
        }
        findings += period.elsewhere.map {
            .init(code: "ran_elsewhere", text: "Another computer ran the automations \(period.during($0)).", from: $0.start, to: $0.end)
        }
        let watched = seen.contains { [.notMet, .met, .coolingDown, .changing].contains($0.state) }
        func answer(_ text: String) -> AITriggerExplanation { .init(conclusion: text, findings: findings) }

        if let missing = AIProblemFinder.missingSetup(node), !watched { return answer("It isn't set up: \(node.name) \(missing)") }
        if problems.contains(where: { $0.code == "trigger_not_linked" && $0.nodeID == node.id }), !watched {
            return answer("Nothing is linked to it, so Relay doesn't watch for it.")
        }
        if let before = period.recordingBeganAfter {
            return answer("Relay wasn't recording yet. Its history begins \(before).")
        }
        if period.isCovered(by: period.closed) { return answer("Relay wasn't running.") }
        if period.isCovered(by: period.elsewhere) { return answer("Another computer was running this dashboard's automations. Look there.") }
        if isWireless, period.isCovered(by: period.notLive) {
            return answer("Live Mode was off, and this trigger only watches its receiver in Live Mode.")
        }

        // It only gets readings in Live Mode, so having none outside it says nothing.
        let blind = seen.filter { reading in
            guard reading.state == .noReading, reading.seconds >= shortestNoReading else { return false }
            guard isWireless, let from = reading.finding.from, let to = reading.finding.to, from < to else { return true }
            let live = [DateInterval(start: from, end: to)].subtracting(period.notLive)
            return live.reduce(0) { $0 + $1.duration } >= shortestNoReading
        }
        let closest = seen.first { $0.state == .notMet }
        if let first = blind.first {
            let more = blind.count > 1 ? ", and \(blind.count - 1) more time\(blind.count > 2 ? "s" : "")" : ""
            let reading = closest.map { " The rest of the time, \($0.reading)" } ?? ""
            return answer(first.finding.text.trimmingSuffix(".") + more + "." + reading)
        }
        if let cooling = seen.first(where: { $0.state == .coolingDown || $0.state == .met }) { return answer(cooling.finding.text) }
        if let closest { return answer("It never reached its limit: \(closest.reading)") }
        if let first = seen.first { return answer(first.finding.text) }

        if period.wasAnotherDashboard {
            return answer("Nothing was recorded for it. A different dashboard, or an earlier version of this one, was open then.")
        }
        if isWireless { return answer("Nothing was recorded for it in that time.") }
        let source = AIProblemFinder.missingSource(of: node, in: facts).map { " Now, \(node.name) \($0.summary)" } ?? ""
        return answer("It didn't fire. Relay records when this kind of trigger fires, but not how close it came.\(source)")
    }

    // MARK: Readings

    private struct Reading {
        var state: AutomationCheckState
        var seconds: TimeInterval
        /// "the lowest reading was 31%, above the limit of 25%."
        var reading: String
        var finding: AITriggerExplanation.Finding
    }

    /// What the trigger saw. Likely causes first.
    private static func readings(_ node: AIFacts.Node, period: Period) -> [Reading] {
        let spans = period.records.filter { $0.kind == .check && $0.nodeID == node.id }.compactMap(\.check)
        let what = node.watch?.kind == "batteryBelow" ? "battery reading" : "reading"

        func one(_ span: AutomationCheckSpan, code: String, text: String, reading: String = "") -> Reading {
            let from = max(span.from, period.from), to = min(max(span.to, span.from), period.to)
            return Reading(state: span.state, seconds: to.timeIntervalSince(from), reading: reading,
                           finding: .init(code: code, text: text, from: from, to: to))
        }
        func during(_ span: AutomationCheckSpan) -> String {
            let from = max(span.from, period.from), to = min(span.to, period.to)
            return period.clock(from) == period.clock(to) ? "at \(period.clock(from))" : "from \(period.clock(from)) to \(period.clock(to))"
        }

        var found: [Reading] = []
        for span in spans where span.state == .notSetUp {
            found.append(one(span, code: "not_set_up", text: "It had no receiver or channel chosen \(during(span))."))
        }
        for span in spans.filter({ $0.state == .noReading }).sorted(by: { $0.to.timeIntervalSince($0.from) > $1.to.timeIntervalSince($1.from) }) {
            found.append(one(span, code: "no_reading", text: "Relay had no \(what) for this channel \(during(span))."))
        }
        for span in spans where span.state == .coolingDown {
            found.append(one(span, code: "cooldown", text: "It reached its limit \(during(span)), but had fired too recently to fire again."))
        }
        for span in spans where span.state == .met {
            found.append(one(span, code: "already_fired", text: "It was past its limit \(during(span)), and had already fired for that."))
        }
        for span in spans where span.state == .changing {
            found.append(one(span, code: "changing", text: "Its answer kept changing \(during(span))."))
        }

        let quiet = spans.filter { $0.state == .notMet }.sorted { $0.from < $1.from }
        if let first = quiet.first, let last = quiet.last {
            let limit = first.limit ?? node.watch?.limit
            let lowest = quiet.compactMap(\.lowest).min(), highest = quiet.compactMap(\.highest).max()
            let watchesForHigh = node.watch?.kind == "audioClip"
            let reading: String
            if let value = watchesForHigh ? highest : lowest, let limit {
                reading = "the \(watchesForHigh ? "highest" : "lowest") reading was \(amount(value, node)), "
                    + "\(watchesForHigh ? "below" : "above") the limit of \(amount(limit, node))."
            } else {
                reading = "what it watches for didn't happen."
            }
            var whole = first
            whole.to = last.to
            found.append(one(whole, code: "never_reached", text: "Between \(period.clock(max(first.from, period.from))) and "
                             + "\(period.clock(min(last.to, period.to))), \(reading)", reading: reading))
        }
        return found
    }

    private static func amount(_ value: Double, _ node: AIFacts.Node) -> String {
        let number = value == value.rounded() ? String(Int(value)) : String(format: "%.2g", value)
        switch node.watch?.kind {
        case "batteryBelow": return number + "%"
        case "rfBelow" where node.key == "moduleGroup.shure": return number + (value == 1 ? " bar" : " bars")
        default: return number
        }
    }

    // MARK: Wireless Overview alerts

    private static func alertName(_ kind: String?) -> String {
        switch kind {
        case "batteryLow": return "low battery"
        case "batteryCritical": return "critical battery"
        case "rfCritical": return "weak RF"
        case "connectionLost": return "lost connection"
        case "wontLast": return "battery won't last"
        case "interference": return "interference"
        case "encryption": return "encryption"
        default: return "other"
        }
    }

    static func explainOverviewAlerts(
        tileID: UUID, facts: AIFacts, history: [AutomationHistoryRecord], from: Date, to: Date, timeZone: TimeZone = .current
    ) -> AITriggerExplanation {
        let tiles = facts.tabs.flatMap { tab in tab.tiles.map { (tab: tab, tile: $0) } }
        guard let found = tiles.first(where: { $0.tile.id == tileID }), let alerts = found.tile.modules.compactMap(\.alerts).first else {
            return .init(conclusion: "That Wireless Overview tile isn't in the open dashboard.")
        }
        let period = Period(history: history, dashboardID: nil, from: from, to: to, began: facts.app.historyBegan, timeZone: timeZone)
        var answer = AITriggerExplanation(conclusion: "", gaps: period.gaps)

        let delivered = period.records.filter { $0.kind == .overviewAlert }
        for (kind, group) in Dictionary(grouping: delivered, by: { alertName($0.detail) }).sorted(by: { $0.value[0].at < $1.value[0].at }) {
            let times = group.prefix(5).map { period.clock($0.at) }.joined(separator: ", ")
            answer.findings.append(.init(code: "alert_delivered", text: "Relay showed \(group.count) \(kind) alert\(group.count == 1 ? "" : "s"), at \(times).",
                                         from: group[0].at, to: group.last?.at))
        }
        // Relay only knows that some Wireless Overview with alerts was showing, not which one.
        let others = tiles.filter { $0.tile.id != tileID && $0.tile.modules.contains { $0.alerts?.isOn == true } }
        if !others.isEmpty, alerts.isOn {
            answer.findings.append(.init(code: "several_overviews", text: "Other Wireless Overview tiles have alerts on too. Relay doesn't record which one was showing."))
        }
        if alerts.isOn {
            answer.findings.append(.init(code: "levels", text: "It warns at \(alerts.lowBatteryPercent)% battery and again at \(alerts.criticalBatteryPercent)%."
                                         + (alerts.kinds.contains("battery") ? "" : " Its battery alerts are switched off.")))
        }

        let away = period.notShowing
        for interval in away { answer.findings.insert(.init(code: "not_showing", text: "It wasn't on screen \(period.during(interval)).", from: interval.start, to: interval.end), at: 0) }
        for interval in period.notLive {
            answer.findings.append(.init(code: "live_mode_off", text: "Live Mode was off \(period.during(interval)).", from: interval.start, to: interval.end))
        }

        let shown = delivered.isEmpty ? "" : " " + answer.findings.filter { $0.code == "alert_delivered" }.map(\.text).joined(separator: " ")
        if !alerts.isOn {
            answer.conclusion = "Its alerts are switched off."
        } else if let before = period.recordingBeganAfter {
            answer.conclusion = "Relay wasn't recording yet. Its history begins \(before)."
        } else if period.isCovered(by: period.closed) {
            answer.conclusion = "Relay wasn't running."
        } else if period.isCovered(by: period.notLive), delivered.isEmpty {
            answer.conclusion = "Live Mode was off, so it wasn't watching."
        } else if !away.isEmpty {
            let when = away.prefix(3).map(period.during).joined(separator: ", and ")
            answer.conclusion = "The Wireless Overview wasn't on screen \(when), so it couldn't alert then.\(shown)"
        } else if !delivered.isEmpty {
            answer.conclusion = shown.trimmingCharacters(in: .whitespaces)
        } else if !period.knowsWhetherShowing {
            answer.conclusion = "Relay has no record of the Wireless Overview watching in that time."
        } else {
            answer.conclusion = (period.notLive.isEmpty ? "It was" : "While Live Mode was on, it was") + " watching and raised no alert. Relay doesn't save the Overview's readings, so how close it came isn't known."
        }
        return answer
    }
}

private nonisolated extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}

private nonisolated extension [DateInterval] {
    /// What's left of these once `others` are taken out.
    func subtracting(_ others: [DateInterval]) -> [DateInterval] {
        others.reduce(self) { left, other in
            left.flatMap { span -> [DateInterval] in
                guard other.start < span.end, other.end > span.start else { return [span] }
                var rest: [DateInterval] = []
                if span.start < other.start { rest.append(.init(start: span.start, end: other.start)) }
                if other.end < span.end { rest.append(.init(start: other.end, end: span.end)) }
                return rest
            }
        }
    }
}

// MARK: - What was going on

/// The asked-for time, with what was going on during it.
private nonisolated struct Period {
    let from: Date, to: Date
    /// Lines in the asked-for time.
    let records: [AutomationHistoryRecord]
    /// When Relay wasn't running.
    let closed: [DateInterval]
    let notLive: [DateInterval]
    /// When another computer ran the automations.
    let elsewhere: [DateInterval]
    /// When no Wireless Overview with alerts was on screen. They only watch in Live Mode, so this
    /// leaves out when it was off.
    let notShowing: [DateInterval]
    let knowsWhetherShowing: Bool
    /// Set when the whole time is before the history begins.
    let recordingBeganAfter: String?
    let gaps: [AITriggerExplanation.Finding]
    /// Nothing recorded in that time is from the open dashboard.
    let wasAnotherDashboard: Bool
    /// The start of the asked-for time, or of the history if that's later.
    private let recordedFrom: Date
    private let format: Date.FormatStyle

    init(history: [AutomationHistoryRecord], dashboardID: String?, from: Date, to: Date, began: Date?, timeZone: TimeZone) {
        self.from = from
        self.to = max(from, to)
        let end = self.to
        var style = Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: timeZone).hour().minute()
        if to.timeIntervalSince(from) > 86_400 { style = style.weekday(.abbreviated).month(.abbreviated).day() }
        format = style
        func clock(_ date: Date) -> String { date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ") }

        records = history.filter { ($0.until ?? $0.check?.to ?? $0.at) >= from && ($0.check?.from ?? $0.at) <= end }
        // Steps are found by their own IDs: a dashboard's ID changes when a tab gets its first
        // automation, and its history must not go with it.
        let written = Set(records.compactMap(\.dashboardID))
        wasAnotherDashboard = dashboardID.map { !written.isEmpty && !written.contains($0) } ?? false

        var closed: [(Date, Date)] = [], crashes: [(Date, Date)] = []
        var last: Date?, stoppedAt: Date?
        for record in history {
            switch record.kind {
            case .appQuit: stoppedAt = record.at
            case .appStarted:
                if let stopped = stoppedAt {
                    closed.append((stopped, record.at))
                } else if let last {
                    closed.append((last, record.at))
                    crashes.append((last, record.at))
                }
                stoppedAt = nil
            default: break
            }
            last = max(last ?? .distantPast, record.until ?? record.check?.to ?? record.at)
        }
        if let stoppedAt { closed.append((stoppedAt, .distantFuture)) }
        func clipped(_ spans: [(Date, Date)]) -> [DateInterval] {
            spans.compactMap { start, stop in
                let start = max(start, from), stop = min(stop, end)
                return start < stop ? DateInterval(start: start, end: stop) : nil
            }
        }
        self.closed = clipped(closed)

        /// When it was off, from its on and off lines. Relay starts with it off.
        func off(_ on: AutomationHistoryRecord.Kind, _ off: AutomationHistoryRecord.Kind) -> (spans: [DateInterval], isKnown: Bool) {
            let events = history.filter { [on, off, .appStarted, .appQuit].contains($0.kind) }
            guard let first = events.first else { return ([], false) }
            var spans: [(Date, Date)] = []
            // Only changes are written, so it was the other way before the first one.
            var since: Date? = first.kind == on ? .distantPast : first.at
            for event in events {
                if event.kind == on {
                    if let start = since { spans.append((start, event.at)) }
                    since = nil
                } else if since == nil {
                    since = event.at
                }
            }
            if let since { spans.append((since, .distantFuture)) }
            return (clipped(spans), true)
        }
        notLive = off(.liveModeOn, .liveModeOff).spans
        let showing = off(.overviewAlertsStarted, .overviewAlertsStopped)
        // Watching starts and stops a moment after Live Mode does. That isn't the tab being hidden.
        notShowing = showing.spans.subtracting(notLive).filter { $0.duration >= 10 }
        knowsWhetherShowing = showing.isKnown

        var elsewhere: [(Date, Date)] = [], heldSince: Date?
        for record in history {
            switch record.kind {
            case .holdStarted: heldSince = record.at
            case .holdEnded, .appQuit, .appStarted:
                if let start = heldSince { elsewhere.append((start, record.at)) }
                else if record.kind == .holdEnded { elsewhere.append((.distantPast, record.at)) }
                heldSince = nil
            default: break
            }
        }
        if let heldSince { elsewhere.append((heldSince, .distantFuture)) }
        self.elsewhere = clipped(elsewhere)

        let start = began ?? history.first?.at
        recordedFrom = min(max(start ?? from, from), end)
        recordingBeganAfter = start == nil || start! > end ? start.map { "on " + $0.formatted(
            Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: timeZone).month(.abbreviated).day().year().hour().minute()
        ).replacingOccurrences(of: "\u{202F}", with: " ") } ?? "when Relay next runs" : nil

        var gaps: [AITriggerExplanation.Finding] = []
        if let start, start > from { gaps.append(.init(code: "before_history", text: "Relay's history begins at \(clock(start)).", from: from, to: min(start, end))) }
        let crashed = clipped(crashes)
        for interval in self.closed {
            let didCrash = crashed.contains(interval)
            gaps.append(.init(
                code: didCrash ? "crashed" : "relay_closed",
                text: didCrash
                    ? "Relay stopped without quitting after \(clock(interval.start)), and started again at \(clock(interval.end))."
                    : "Relay was closed from \(clock(interval.start)) to \(clock(interval.end)).",
                from: interval.start, to: interval.end
            ))
        }
        for record in records where record.kind == .dayFull {
            gaps.append(.init(code: "day_full", text: "The day's history was full at \(clock(record.at)). Nothing more was saved that day.", from: record.at))
        }
        self.gaps = gaps
    }

    func clock(_ date: Date) -> String { date.formatted(format).replacingOccurrences(of: "\u{202F}", with: " ") }

    func during(_ interval: DateInterval) -> String { "from \(clock(interval.start)) to \(clock(interval.end))" }

    /// Whether they fill all the recorded part of the asked-for time.
    func isCovered(by spans: [DateInterval]) -> Bool {
        let total = to.timeIntervalSince(recordedFrom)
        // A second or two either side of a switch isn't worth calling a difference.
        return total > 0 && spans.reduce(0) { $0 + $1.duration } >= total - 2
    }
}
