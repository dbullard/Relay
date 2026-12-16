//
//  ValueTriggerMonitor.swift
//  Relay
//
//  The Value trigger: watches one live value and decides when it fires.
//

import Foundation

/// A Value trigger node that's linked to something, with its settings.
struct ValueTriggerWatch: Sendable {
    let nodeID: UUID
    let config: DashboardGraph.ValueTriggerConfig
}

struct ValueTriggerFire: Equatable {
    let nodeID: UUID
    let payload: SharedValuePayload

    /// The value as a number, when it reads as one.
    var number: Double? { payload.numberReading }
    var boolean: Bool? { payload.booleanReading }
}

/// A live value as a trigger sees it.
struct ValueTriggerReading: Equatable {
    enum Freshness: Int, Comparable {
        /// Left over from before, or its source isn't connected.
        case outOfDate
        /// Nothing new lately, which is normal for its source (OSC, automations). It still
        /// counts once it has been current since Relay opened.
        case quiet
        case current

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    var payload: SharedValuePayload
    var freshness: Freshness = .current
}

extension SharedValuePayload {
    /// Nil for anything that doesn't read as a plain number, such as "--" or "2:05".
    var numberReading: Double? {
        switch self {
        case let .number(value): return value.isFinite ? value : nil
        case let .text(text):
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isFinite ? $0 : nil }
        case .boolean, .payload: return nil
        }
    }

    var booleanReading: Bool? {
        if case let .boolean(value) = self { return value }
        return nil
    }
}

extension DashboardGraph.ValueTriggerConfig {
    /// Whether `payload` fits the rule, or nil when it can't be judged (no number to compare).
    func matches(_ payload: SharedValuePayload) -> Bool? {
        switch rule {
        case .changes: return nil
        case .equals: return isEqual(payload)
        case .notEquals: return !isEqual(payload)
        case .above, .below:
            guard let value = payload.numberReading,
                  let limit = SharedValuePayload.text(comparison).numberReading else { return nil }
            return rule == .above ? value > limit : value < limit
        }
    }

    private func isEqual(_ payload: SharedValuePayload) -> Bool {
        let wanted = comparison.trimmingCharacters(in: .whitespacesAndNewlines)
        if let boolean = payload.booleanReading { return Self.boolean(wanted) == boolean }
        if let value = payload.numberReading, let number = SharedValuePayload.text(wanted).numberReading { return value == number }
        return payload.displayValue.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(wanted) == .orderedSame
    }

    static func boolean(_ text: String) -> Bool? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }
}

/// Decides when each Value trigger fires. Pure: readings and the time come from the caller.
struct ValueTriggerEvaluator {
    /// How long a value may be missing and still be compared with what it was before. Longer
    /// than that (Live Mode was off, the Mac slept) starts over, without firing.
    static let longestGap: TimeInterval = 60
    /// Checks run once a second. A late one can't count for more than this toward the hold time.
    private static let longestStep: TimeInterval = 2

    private struct State {
        let config: DashboardGraph.ValueTriggerConfig
        /// It has been current since this started watching, so a quiet reading isn't left over.
        var hasBeenCurrent = false
        var lastUsableAt: Date?
        var lastCheckAt: Date?
        /// `.changes`: the value it last fired for, or started from.
        var reference: SharedValuePayload?
        /// What has to last for `heldSeconds`: the new value, or a match.
        var candidate: SharedValuePayload?
        var heldSeconds: TimeInterval = 0
        /// The other rules: it has not matched since the last fire.
        var isArmed = false
        var firedAt: Date?
    }

    private var states: [UUID: State] = [:]

    mutating func evaluate(
        _ watches: [ValueTriggerWatch], now: Date, reading: (_ token: String) -> ValueTriggerReading?
    ) -> [ValueTriggerFire] {
        var next: [UUID: State] = [:]
        var fires: [ValueTriggerFire] = []
        for watch in watches where watch.config.isComplete && next[watch.nodeID] == nil {
            var state = states[watch.nodeID].flatMap { $0.config == watch.config ? $0 : nil } ?? State(config: watch.config)
            if let payload = Self.check(&state, reading: reading(watch.config.token), now: now) {
                fires.append(ValueTriggerFire(nodeID: watch.nodeID, payload: payload))
            }
            next[watch.nodeID] = state
        }
        states = next
        return fires
    }

    /// The value to fire with, or nil.
    private static func check(_ state: inout State, reading: ValueTriggerReading?, now: Date) -> SharedValuePayload? {
        let step = min(max(state.lastCheckAt.map { now.timeIntervalSince($0) } ?? 0, 0), longestStep)
        state.lastCheckAt = now

        guard let reading, reading.freshness != .outOfDate else { return nil }
        if reading.freshness == .current { state.hasBeenCurrent = true }
        guard state.hasBeenCurrent else { return nil }
        let payload = reading.payload
        let isMatch = state.config.matches(payload)
        guard state.config.rule == .changes || isMatch != nil else { return nil }

        let isFirst = state.lastUsableAt.map { now.timeIntervalSince($0) > longestGap } ?? true
        state.lastUsableAt = now
        if isFirst {
            state.reference = payload
            state.candidate = nil
            state.isArmed = isMatch == false
            return nil
        }

        if let isMatch {
            if !isMatch { state.isArmed = true }
            guard isMatch, state.isArmed else {
                state.candidate = nil
                return nil
            }
        } else if payload == state.reference {
            state.candidate = nil
            return nil
        }

        // A match lasts while it keeps matching; a change lasts while the new value stays put.
        if let candidate = state.candidate, isMatch != nil || candidate == payload {
            state.heldSeconds += step
        } else {
            state.heldSeconds = 0
        }
        state.candidate = payload

        guard state.heldSeconds >= state.config.holdSeconds else { return nil }
        if let firedAt = state.firedAt, now >= firedAt,
           now.timeIntervalSince(firedAt) < state.config.cooldownSeconds { return nil }
        state.firedAt = now
        state.reference = payload
        state.candidate = nil
        state.isArmed = false
        return payload
    }
}

/// Checks the running dashboard's Value triggers against Relay's live values.
@MainActor
final class ValueTriggerMonitor {
    private var evaluator = ValueTriggerEvaluator()

    nonisolated init() {}

    func check(_ watches: [ValueTriggerWatch], now: Date) -> [ValueTriggerFire] {
        let resolver = SharedValueResolver()
        return evaluator.evaluate(watches, now: now) { resolver.reading(token: $0) }
    }
}
