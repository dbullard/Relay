//
//  AutomationHistoryRecord.swift
//  Relay
//
//  One line of the automation history: what a trigger saw, or what an automation did. Holds
//  IDs, never names, message text or addresses. Names are looked up in the open dashboard when
//  the history is read.
//

import Foundation

/// What a trigger concluded the last time it checked.
nonisolated enum AutomationCheckState: String, Codable, Sendable {
    /// No receiver is chosen, or it's no longer in Relay.
    case notSetUp
    /// Nothing to go on: not connected, mic off, or no reading yet.
    case noReading
    case notMet
    /// The condition holds, and the trigger has fired for it.
    case met
    /// The condition holds, but the trigger fired too recently to fire again.
    case coolingDown
    /// The answer flipped too often to list each change.
    case changing
}

/// What one trigger concluded in one check.
nonisolated struct GraphTriggerCheck: Equatable, Sendable {
    var nodeId: UUID
    /// "moduleGroup.shure" or "moduleGroup.sennheiser".
    var groupKey: String
    var state: AutomationCheckState
    var reading: Double?
    var limit: Double?
}

/// One stretch of checks with the same answer.
nonisolated struct AutomationCheckSpan: Codable, Equatable, Sendable {
    var state: AutomationCheckState
    var from: Date
    var to: Date
    var lowest: Double?
    var highest: Double?
    var limit: Double?
}

nonisolated enum AutomationActionOutcome: String, Codable, Sendable {
    /// Relay ran it. Some actions never say more than this.
    case started
    /// Handed over. OSC and MIDI never confirm that it arrived.
    case sent
    case failed
    case heldLiveModeOff
    /// Another computer runs the automations, or Relay was still finding out whether one does.
    case heldOtherComputer
    /// Someone pressed Hold Automations.
    case heldAutomations
    /// Sandbox mode was on: it was logged instead of sent.
    case sandboxed
}

nonisolated struct AutomationHistoryRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Without an `appQuit` before it, Relay crashed or was force-quit.
        case appStarted, appQuit
        case liveModeOn, liveModeOff
        /// Another computer runs the automations (or Relay is still finding out whether one
        /// does), from `holdStarted` to `holdEnded`.
        case holdStarted, holdEnded
        /// Hold Automations was pressed, then let go.
        case automationsHeld, automationsResumed
        case sandboxOn, sandboxOff
        case check, fired, firedNothingLinked, action
        /// A Delay or Repeater was cut short.
        case stoppedWaiting
        /// The day's file reached its limit. Nothing more was saved that day.
        case dayFull
        /// Wireless Overview tiles with alerts turned on: the first appeared, the last left.
        case overviewAlertsStarted, overviewAlertsStopped, overviewAlert
    }

    var at: Date
    var kind: Kind
    var dashboardID: String?
    var nodeID: UUID?
    /// Such as "action.oscSend".
    var nodeKey: String?
    /// Joins a fire to its actions.
    var runID: UUID?
    var check: AutomationCheckSpan?
    var outcome: AutomationActionOutcome?
    /// Scrubbed failure text, or an Overview alert's kind.
    var detail: String?
    /// An Overview alert's channel or receiver, or the console a name send failed on.
    var subjectID: String?
    /// How many this line stands for, from `at` to `until`. Nil for one.
    var repeats: Int?
    var until: Date?
}
