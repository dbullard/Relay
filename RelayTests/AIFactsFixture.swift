import CoreGraphics
import Foundation
@testable import Relay

/// A made-up dashboard with a marker in every field AI Access must leave out.
@MainActor
enum AIFactsFixture {
    /// Never shown, whichever switches are on.
    static let secrets = ["CANARY-PW", "CANARY-HEADER", "CANARY-BODY", "CANARY-QUERY", "CANARY-SYSEX", "CANARY-NOTE"]
    static let names = ["CANARY-NAME", "CANARY-PEER"]
    /// Planning Center, roster and transcription values need both People and Text.
    static let namesAndText = ["CANARY-ROSTER", "CANARY-TRANSCRIPT"]
    static let addresses = ["192.0.2.77"]
    static let text = ["CANARY-STAGE", "CANARY-TEXT", "CANARY-PHRASE", "CANARY-VALUE"]
    static var all: [String] { secrets + names + namesAndText + addresses + text }

    static let shure = UUID(), console = UUID()
    static let tile = UUID(), overview = UUID(), personTile = UUID()
    static let battery = UUID(), word = UUID(), http = UUID(), osc = UUID(), midi = UUID(), notify = UUID()
    static let people = UUID(), sennheiserSend = UUID(), value = UUID(), condition = UUID()

    static func devices() -> [ExternalDeviceConfig] {
        var receiver = ExternalDeviceConfig(name: "Rack A", kind: .shureWireless, host: "192.0.2.77", port: 2202)
        receiver.id = shure
        receiver.shureModelIdentifier = "ad4q"
        receiver.shureChannelNames = [1: "CANARY-NAME"]
        receiver.notes = "CANARY-NOTE"
        var desk = ExternalDeviceConfig(name: "Desk 192.0.2.77", kind: .audioConsole, host: "192.0.2.77", port: 51325)
        desk.id = console
        desk.consoleModelIdentifier = "X32"
        desk.consoleTLSPassword = "CANARY-PW"
        desk.consoleTLSCertificateSHA256 = "CANARY-PW"
        return [receiver, desk]
    }

    static func tabs() -> [DashboardTab] {
        func module(_ kind: DashboardModuleKind) -> DashboardModuleModel { DashboardModuleModel(kind: kind, order: 0) }
        func tile(_ id: UUID, _ name: String, _ module: DashboardModuleModel) -> DashboardTileModel {
            DashboardTileModel(id: id, name: name, kind: .empty, modules: [module], offset: .zero)
        }
        var wireless = module(.shureWireless)
        wireless.shureConfig = ShureModuleConfig(selectedChannel: .init(deviceID: shure, channelIndex: 1))
        var watching = module(.shureOverview)
        var overviewConfig = ShureOverviewModuleConfig()
        overviewConfig.alertsEnabled = true
        overviewConfig.alertOnBattery = true
        overviewConfig.customChannelNames = ["\(shure.uuidString):1": "CANARY-NAME"]
        watching.shureOverviewConfig = overviewConfig
        let person = PersonTileModel(name: "CANARY-NAME", role: "Vocal", initials: "C")
        var page = WebpageModuleModel()
        page.urlString = "https://CANARY-PW@example.com/?key=CANARY-QUERY"
        var tab = DashboardTab(name: "Wireless", tiles: [
            tile(Self.tile, "Pastor mic", wireless),
            tile(overview, "All mics", watching),
            tile(personTile, "CANARY-NAME", module(.person(person))),
            tile(UUID(), "Notes", module(.text(TextModuleModel(header: nil, content: AttributedString("CANARY-TEXT"))))),
            tile(UUID(), "Page", module(.webpage(page)))
        ])
        tab.pcoItemNotes.notesByPlanID = ["1": ["2": "CANARY-NOTE"]]
        let column = DashboardRosterColumn(title: "Name")
        tab.rosterColumns = [column]
        tab.rosterRows = [DashboardRosterRow(values: [column.id.uuidString: "CANARY-ROSTER"])]
        var synced = DashboardTab(name: "Lobby", tiles: [])
        synced.syncGroupID = "group"
        synced.syncIsOwner = false
        synced.syncOwnerDeviceName = "CANARY-PEER"
        return [tab, synced]
    }

    static func graph() -> DashboardGraph {
        var graph = DashboardGraph()
        let steps: [(UUID, String)] = [
            (battery, "moduleGroup.shure"), (word, "moduleGroup.wordTrigger"), (value, "moduleGroup.valueTrigger"),
            (http, "action.httpRequest"), (osc, "action.oscSend"), (midi, "action.midiSend"), (notify, "action.notify"),
            (sennheiserSend, "action.sennheiserSend"), (people, "moduleGroup.person"), (condition, "utility.condition")
        ]
        graph.moduleGroupNodeInstances = steps.map { .init(id: $0.0, groupKey: $0.1) }
        graph.shureTriggerConfigByNodeId[battery.uuidString] = .init(deviceID: shure, channelIndex: 1)
        graph.wordTriggerConfigByNodeId[word.uuidString] = .init(rules: [.init(phrase: "CANARY-PHRASE")])
        graph.valueTriggerConfigByNodeId[value.uuidString] = .init(token: "#{person_canary_name}", rule: .equals, comparison: "CANARY-VALUE")
        var request = DashboardGraph.HTTPRequestActionConfig()
        request.urlString = "http://user:CANARY-PW@192.0.2.77/CANARY-BODY?key=CANARY-QUERY"
        request.headersJSON = #"{"Authorization": "CANARY-HEADER"}"#
        request.body = "CANARY-BODY"
        graph.httpRequestActionConfigByNodeId[http.uuidString] = request
        var send = DashboardGraph.OSCSendActionConfig()
        send.targetIP = "192.0.2.77"
        send.targetPort = 9000
        send.address = "/cue/1/start"
        send.arguments = [.init(id: UUID(), value: .string("CANARY-TEXT"))]
        graph.oscSendActionConfigByNodeId[osc.uuidString] = send
        var message = DashboardGraph.MIDISendActionConfig()
        message.messageKind = .sysex
        message.sysexHex = "CANARY-SYSEX"
        graph.midiSendActionConfigByNodeId[midi.uuidString] = message
        var note = DashboardGraph.NotifyActionConfig()
        note.title = "CANARY-STAGE"
        note.message = "CANARY-STAGE"
        graph.notifyActionConfigByNodeId[notify.uuidString] = note
        var raw = DashboardGraph.SennheiserSendActionConfig()
        raw.commandKind = .advanced
        raw.path = "/CANARY-QUERY"
        raw.jsonBody = "CANARY-BODY"
        graph.sennheiserSendActionConfigByNodeId[sennheiserSend.uuidString] = raw
        graph.customPeopleByNodeId[people.uuidString] = [.init(position: "Vocal", name: "CANARY-NAME")]
        graph.links = [(battery, notify), (battery, http), (word, osc), (value, midi), (value, sennheiserSend), (battery, condition)]
            .map { link($0.0, to: $0.1) }
        return graph
    }

    static func link(_ from: UUID, to: UUID, isOn: Bool = true) -> GraphLink {
        GraphLink(fromTileId: from, fromPortId: "node:\(from.uuidString)", toTileId: to,
                  toPortId: "node:\(to.uuidString)", kind: .automation, isEnabled: isOn)
    }

    static func values() -> [SharedValue] {
        func system(_ key: String, _ name: String, _ payload: SharedValuePayload) -> SharedValue {
            SharedValue(name: name, binding: .system(key: key), payload: payload, status: .live, origin: .suggested)
        }
        return [
            system("clock:time", "clock_local_time", .text("09:41:00")),
            system("roster:1:2:3", "roster_team_row_1_name", .text("CANARY-ROSTER")),
            system("transcription:1:text", "transcription_1_latest_text", .text("CANARY-TRANSCRIPT")),
            system("propresenter:1:slide_text", "propresenter_1_slide_text", .text("CANARY-TEXT")),
            system("newthing:1", "newthing_1", .text("CANARY-ROSTER")),
            system("computer:1:connected", "computer_CANARY-PEER_connected", .boolean(true)),
            SharedValue(name: "person_CANARY-NAME_1", binding: .manual, payload: .text("CANARY-NAME"), status: .live),
            SharedValue(name: "cue_count", binding: .manual, payload: .number(3), status: .live),
            SharedValue(name: "sermon_title", binding: .manual, payload: .text("CANARY-TEXT"), status: .live),
            SharedValue(name: "Rack A_CANARY-NAME_battery", binding: .shure(deviceID: shure, channel: 1, field: .batteryPercent),
                        payload: .number(80), status: .live, origin: .suggested)
        ]
    }

    static func health() -> [ConnectionHealthEntry] {
        [ConnectionHealthEntry(id: "shure.\(shure.uuidString)", name: "Rack A", kind: "Shure Wireless", systemImage: "mic",
                               state: .offline, detail: "No answer from 192.0.2.77:2202")]
    }

    static func facts(
        _ policy: AIAccessPolicy = AIAccessPolicy(), parts: Set<AIFactsPart> = Set(AIFactsPart.allCases),
        tabs: [DashboardTab]? = nil, graph: DashboardGraph? = nil, devices: [ExternalDeviceConfig]? = nil,
        values: [SharedValue]? = nil, health: [ConnectionHealthEntry]? = nil, app: AIFacts.App? = nil
    ) -> AIFacts {
        AIFactsBuilder.build(
            tabs: tabs ?? Self.tabs(), graph: graph ?? Self.graph(), devices: devices ?? Self.devices(),
            values: values ?? Self.values(), health: health ?? Self.health(),
            app: app ?? AIFacts.App(version: "1.0", isLive: true, runner: .anotherComputer, runnerName: "CANARY-PEER"),
            policy: policy, parts: parts
        )
    }

    /// Which markers are in there, ignoring case and what a variable name does to punctuation.
    static func markers(in value: Any) -> Set<String> {
        var text = ""
        dump(value, to: &text)
        func plain(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "_", with: "-") }
        let haystack = plain(text)
        return Set(all.filter { haystack.contains(plain($0)) })
    }
}
