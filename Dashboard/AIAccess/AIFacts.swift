//
//  AIFacts.swift
//  Relay
//
//  What AI Access may say about the open dashboard: a plain copy with sign-ins, names,
//  addresses and typed text already left out. Everything an AI app is told comes from here.
//

import CryptoKit
import Foundation

/// The three switches in AI Access settings. All off to start with.
nonisolated struct AIAccessPolicy: Equatable, Sendable {
    var showsPeople = false
    var showsAddresses = false
    var showsText = false
}

nonisolated enum AIFactsPart: CaseIterable, Sendable { case app, tabs, automations, devices, variables }

nonisolated struct AIFacts: Sendable {
    /// Stands in for something that was left out.
    static let hidden = "hidden"

    struct App: Equatable, Sendable {
        enum Runner: String, Sendable {
            case thisComputer
            case anotherComputer
            /// Just opened: still finding out whether another computer runs it.
            case findingOut
        }

        var version = ""
        var isLive = false
        /// The "When Not Live" setting is Don't Send.
        var holdsWhenNotLive = true
        /// Someone pressed Hold Automations.
        var isHeld = false
        var runner = Runner.thisComputer
        /// The other computer's name.
        var runnerName: String?
        /// Which dashboard's history lines belong to what's open.
        var dashboardID: String?
        /// When the saved history begins. Nil when there is none.
        var historyBegan: Date?
    }

    struct Tab: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        /// Numbered from 1.
        var position: Int
        /// It comes from another computer, which also runs its automations.
        var isSynced: Bool
        var syncedFrom: String?
        var tiles: [Tile]
    }

    struct Tile: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        var isHidden: Bool
        var modules: [Module]
    }

    struct Module: Codable, Equatable, Sendable {
        /// Such as "shureWireless". Never changes, unlike `title`.
        var kind: String
        var title: String
        var deviceID: UUID?
        var channel: Int?
        /// A text tile's contents.
        var text: String?
        var alerts: OverviewAlerts?
        /// What the Tile Overview says is wrong with how it's set up.
        var problem: String?
    }

    /// A Wireless Overview tile's alerts.
    struct OverviewAlerts: Codable, Equatable, Sendable {
        var isOn: Bool
        var kinds: [String]
        var lowBatteryPercent: Int
        var criticalBatteryPercent: Int
        /// Nil watches every receiver.
        var deviceIDs: [UUID]?
    }

    struct Setting: Codable, Equatable, Sendable {
        var name: String
        var value: String
    }

    struct Node: Codable, Equatable, Sendable {
        var id: UUID
        /// Such as "action.oscSend".
        var key: String
        var name: String
        /// What kind of step it is, such as "OSC Send".
        var kind: String
        var role: String
        /// It does nothing unless something is linked into it.
        var needsInput: Bool
        /// Hidden in the Automation view. It still works.
        var isHidden: Bool
        /// It stands for a tile's data and is always there, linked or not.
        var isAutomatic: Bool
        /// The tab it belongs to, when it belongs to one.
        var tabID: UUID?
        var deviceID: UUID?
        var channel: Int?
        var watch: Watch?
        var settings: [Setting] = []

        var isTrigger: Bool { role == "trigger" }
    }

    /// What a wireless trigger watches.
    struct Watch: Codable, Equatable, Sendable {
        /// Such as "batteryBelow".
        var kind: String
        var limit: Double?
        var anyChannel: Bool
        /// It watches the receiver itself, so the channel doesn't matter.
        var watchesReceiver: Bool
        var cooldownSeconds: Double
    }

    struct Link: Codable, Equatable, Sendable {
        var id: UUID
        var from: UUID
        var to: UUID
        var isOn: Bool
    }

    struct Device: Equatable, Sendable {
        enum Health: String, Codable, Sendable {
            case online, connecting, notHeardFrom, offline
            /// Nothing in Relay is asking it for anything, so whether it answers isn't known.
            case notBeingRead
            case switchedOff
        }

        var id: String
        /// Nil for a connection that isn't in Settings > Devices, such as ProPresenter.
        var deviceID: UUID?
        var name: String
        /// Such as "shureWireless".
        var kind: String
        var kindTitle: String
        var model: String?
        var isEnabled: Bool
        var health: Health
        var since: Date?
        var reason: String?
        var host: String?
        var port: Int?
    }

    struct Variable: Equatable, Sendable {
        var name: String
        /// The name holds a channel's name, which is often a person's, so it was replaced by the
        /// channel's number.
        var isNameReplaced: Bool
        /// "text", "number" or "boolean".
        var type: String?
        /// `AIFacts.hidden` when it was left out. Nil when there is none.
        var value: String?
        var status: String
        var updated: Date?
    }

    var app = App()
    var tabs: [Tab] = []
    var nodes: [Node] = []
    var links: [Link] = []
    var devices: [Device] = []
    var variables: [Variable] = []
    /// How many variables were left out entirely, by family, such as "roster".
    var hiddenVariables: [String: Int] = [:]
    var policy = AIAccessPolicy()

    /// Changes when the tabs, tiles, steps or links do, and not when a reading, a connection or
    /// a problem does. Pages of a long answer are only good for one revision.
    var revision: String {
        struct Shape: Encodable { var tabs: [Tab]; var nodes: [Node]; var links: [Link] }
        var shape = Shape(tabs: tabs, nodes: nodes, links: links)
        for tab in shape.tabs.indices {
            for tile in shape.tabs[tab].tiles.indices {
                for module in shape.tabs[tab].tiles[tile].modules.indices {
                    shape.tabs[tab].tiles[tile].modules[module].problem = nil
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: (try? encoder.encode(shape)) ?? Data())
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
