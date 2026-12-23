//
//  AutomationSandbox.swift
//  Relay
//
//  Sandbox mode: automations run as usual, but what they would send is written to a log
//  instead of being sent.
//

import Combine
import Foundation

/// One line of the sandbox log.
struct AutomationSandboxEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        /// A trigger fired.
        case trigger
        /// Would have been sent.
        case notSent
        /// Stays on this computer, so it really happened: a variable, a notice, a branch taken.
        case done
    }

    let id = UUID()
    let at: Date
    let kind: Kind
    let title: String
    let detail: String
}

/// Whether sandbox mode is on, and what automations would have sent while it was. Never saved,
/// so Relay always starts with it off.
@MainActor
final class AutomationSandbox: ObservableObject {
    static let shared = AutomationSandbox()

    /// The log keeps this many lines, dropping the oldest.
    static let longestLog = 500

    @Published private(set) var isOn = false
    @Published private(set) var entries: [AutomationSandboxEntry] = []
    @Published var showsLog = false

    private let runtime: GraphAutomationRuntime

    init(runtime: GraphAutomationRuntime = .shared) {
        self.runtime = runtime
    }

    /// Turning it on starts a new log. Either way, automations waiting in a Delay or Repeater
    /// stop: a real one mustn't end in the sandbox, or a sandboxed one outside it.
    func setOn(_ on: Bool) {
        guard isOn != on else { return }
        if on { entries.removeAll() }
        isOn = on
        showsLog = on
        runtime.setSandboxed(on)
    }

    func log(_ kind: AutomationSandboxEntry.Kind, title: String, detail: String = "", at date: Date = Date()) {
        entries.append(AutomationSandboxEntry(at: date, kind: kind, title: title, detail: detail))
        if entries.count > Self.longestLog {
            entries.removeFirst(entries.count - Self.longestLog)
        }
    }

    func clearLog() {
        entries.removeAll()
    }

    /// The log as text, to paste into a message.
    var logText: String {
        entries.map { entry in
            let time = entry.at.formatted(date: .omitted, time: .standard)
            let what = [entry.kind.label, entry.title].compactMap { $0 }.joined(separator: " ")
            return entry.detail.isEmpty ? "\(time)  \(what)" : "\(time)  \(what): \(entry.detail)"
        }
        .joined(separator: "\n")
    }
}

extension AutomationSandboxEntry.Kind {
    /// What the log says before the title.
    var label: String? {
        switch self {
        case .trigger: return "Fired"
        case .notSent: return "Not sent"
        case .done: return nil
        }
    }
}

// MARK: - Names

enum GraphNodeTitle {
    /// What the step is called in the Add Node list.
    static func title(of key: String) -> String {
        switch key {
        case "action.httpRequest": return "HTTP Request"
        case "action.setVariable": return "Set Variable"
        case "destination.console": return "Console"
        case "destination.vista": return "Vista"
        case "utility.repeater": return "Repeater"
        case "utility.delay": return "Delay"
        case "utility.merge": return "Merge"
        case "utility.toggle": return "Toggle"
        case "utility.counter": return "Counter"
        case "utility.sequence": return "Sequence"
        case "utility.latch": return "Latch / Gate"
        case "utility.condition": return "If / Else"
        case "utility.variable": return "Variable"
        case "source.roster": return "Roster"
        case "source.consoleImport": return "Console Labels"
        case "source.wirelessImport": return "Wireless Labels"
        case "source.staticLabel": return "Static Label"
        case "source.currentTime": return "Current Time"
        case "moduleGroup.person": return "People"
        case "moduleGroup.pco", "moduleGroup.pcoItemChanged": return "Planning Center"
        case "moduleGroup.youtube": return "YouTube"
        case "moduleGroup.resolume": return "Resolume"
        case "moduleGroup.time": return "Time"
        case "moduleGroup.shure": return "Shure"
        case "moduleGroup.sennheiser": return "Sennheiser"
        case "moduleGroup.oscReceive": return "OSC Receive"
        case "moduleGroup.midiReceive": return "MIDI Receive"
        case "moduleGroup.transcription", "moduleGroup.wordTrigger": return "Word Trigger"
        case "moduleGroup.dbThreshold": return "dB Threshold"
        case "moduleGroup.manualTrigger": return "Manual Trigger"
        case "moduleGroup.keystrokeTrigger": return "Keystroke"
        case "moduleGroup.musicPlayer": return "Music Player"
        case "moduleGroup.appState": return "App State"
        case "moduleGroup.proPresenterTrigger": return "ProPresenter State"
        case DashboardGraph.buttonTriggerGroupKey: return "Canvas Button"
        case DashboardGraph.timecodeTriggerGroupKey: return "Timecode"
        case DashboardGraph.valueTriggerGroupKey: return "Value"
        case DashboardGraph.dawTransportTriggerGroupKey: return "DAW Transport"
        default: return DashboardActionDescriptor.kind(for: key)?.title ?? "Step"
        }
    }
}

// MARK: - What an action would send

extension GraphActionExecutor {
    /// Logs an action instead of running it, and says so on its node.
    static func holdBackInSandbox(actionKey: String, nodeId: UUID, graph: DashboardGraph, context: ExecutionContext?) {
        let detail = sandboxText(actionKey: actionKey, nodeId: nodeId, graph: graph, context: context)
        AutomationSandbox.shared.log(.notSent, title: GraphNodeTitle.title(of: actionKey), detail: detail)
        reportRunStatus(.sandboxed(detail), nodeId: nodeId)
    }

    /// Logs what would have gone to a console. `nodeId` is nil when no node asked for it.
    static func holdBackInSandbox(consoleLines lines: [String], deviceId: UUID, nodeId: UUID? = nil) {
        let name = ExternalDevicesStore.shared.devices.first(where: { $0.id == deviceId })?.name ?? "Console"
        AutomationSandbox.shared.log(.notSent, title: name, detail: lines.joined(separator: "\n"))
        if let nodeId {
            reportRunStatus(.sandboxed(lines.joined(separator: ", ")), nodeId: nodeId)
        }
    }

    /// What an action node would do right now, with variables and linked names filled in.
    static func sandboxText(
        actionKey: String, nodeId: UUID, graph: DashboardGraph, context: ExecutionContext?
    ) -> String {
        let id = nodeId.uuidString
        func filled(_ text: String) -> String {
            (context?.renderVariableText(text) ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func problem(_ text: String) -> String { "Would fail. \(text)" }
        func device(_ deviceId: UUID?) -> ExternalDeviceConfig? {
            ExternalDevicesStore.shared.devices.first { $0.id == deviceId }
        }

        switch actionKey {
        case "action.sendAllConsoles":
            return "Names and snapshots to the linked consoles"

        case "action.oscSend":
            let cfg = graph.oscSendActionConfigByNodeId[id] ?? DashboardGraph.OSCSendActionConfig()
            let host = cfg.targetIP.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = cfg.address.trimmingCharacters(in: .whitespacesAndNewlines)
            if let failure = GraphActionRunStatus.oscPreflightFailure(host: host, port: cfg.targetPort, address: address) {
                return problem(failure)
            }
            let values = cfg.arguments.compactMap { $0.resolvedValue() }
            guard values.count == cfg.arguments.count else { return problem("An argument value is invalid.") }
            return ([address] + values.map(sandboxText(of:))).joined(separator: " ") + " to \(host):\(cfg.targetPort)"

        case "action.midiSend":
            let cfg = graph.midiSendActionConfigByNodeId[id] ?? DashboardGraph.MIDISendActionConfig()
            let bytes = buildMIDIBytes(from: cfg)
            return bytes.isEmpty ? problem("There's no MIDI message to send.") : sandboxText(ofMIDI: bytes)

        case "action.httpRequest":
            let cfg = graph.httpRequestActionConfigByNodeId[id] ?? DashboardGraph.HTTPRequestActionConfig()
            let address = filled(cfg.urlString)
            guard !address.isEmpty, URL(string: address)?.scheme != nil else {
                return problem(address.isEmpty ? "There's no URL." : "\u{201C}\(address)\u{201D} isn't a valid URL.")
            }
            let body = (context?.renderVariableJSON(cfg.body) ?? cfg.body).trimmingCharacters(in: .whitespacesAndNewlines)
            let request = "\(cfg.method.rawValue) \(address)"
            return body.isEmpty ? request : "\(request)\n\(body)"

        case "action.lanNotify":
            let cfg = graph.lanNotifyActionConfigByNodeId[id] ?? DashboardGraph.LANNotifyActionConfig()
            return "\(joined(filled(cfg.title), filled(cfg.message))) (to \(cfg.targetMode.displayName))"

        case "action.notify":
            let cfg = graph.notifyActionConfigByNodeId[id] ?? DashboardGraph.NotifyActionConfig()
            return joined(filled(cfg.title), filled(cfg.message))

        case "action.setVariable":
            guard let cfg = graph.setVariableActionConfigByNodeId[id],
                  let target = cfg.targetVariableNodeId.flatMap({ graph.variableNodeConfigByNodeId[$0.uuidString] }) else {
                return "No variable chosen"
            }
            let value: String
            switch target.valueType {
            case .text: value = filled(cfg.textValue)
            case .number, .float: value = cfg.numberValue.formatted()
            case .boolean: value = cfg.booleanValue ? "true" : "false"
            }
            return "\(target.name) = \(value)"

        case "action.appControl":
            let cfg = graph.appControlActionConfigByNodeId[id] ?? DashboardGraph.AppControlActionConfig()
            return cfg.actionKind.displayName

        case "action.proPresenterTrigger":
            let cfg = graph.proPresenterTriggerActionConfigByNodeId[id] ?? DashboardGraph.ProPresenterTriggerActionConfig()
            guard let name = cfg.targetName, !name.isEmpty else { return cfg.triggerPath }
            return "\(name) (\(cfg.triggerPath))"

        case "action.resolumeTrigger":
            let cfg = graph.resolumeTriggerActionConfigByNodeId[id] ?? DashboardGraph.ResolumeTriggerActionConfig()
            return ResolumeTriggerResolver.label(for: cfg)

        case "action.klang":
            let cfg = graph.klangActionConfigByNodeId[id] ?? KLANGActionConfig()
            return sandboxText(of: cfg)

        case "action.musicPlayer":
            return sandboxText(of: graph.musicActionConfigByNodeId[id] ?? MusicActionConfig())

        case "action.companion":
            return sandboxText(of: graph.companionActionConfigByNodeId[id] ?? CompanionActionConfig(), fill: filled)

        case "action.smartLightControl":
            let cfg = graph.smartLightActionConfigByNodeId[id] ?? DashboardGraph.SmartLightActionConfig()
            guard cfg.profileID != nil else { return problem("Select a Smart Light profile.") }
            let lights = cfg.effectiveDeviceIDs.count
            guard lights > 0 else { return problem("Select a Smart Light device.") }
            let action = resolvedSmartLightAction(config: cfg, nodeId: nodeId, graph: graph, context: context)
            var text = action.kind.displayName
            if action.kind == .setBrightness, let percent = action.brightnessPercent {
                text += " to \(Int(percent.rounded()))%"
            }
            if action.kind == .activateScene, !cfg.sceneName.isEmpty { text += " \(cfg.sceneName)" }
            return "\(text) (\(lights) \(lights == 1 ? "light" : "lights"))"

        case "action.shureSend":
            let cfg = graph.shureSendActionConfigByNodeId[id] ?? DashboardGraph.ShureSendActionConfig()
            guard let device = device(cfg.deviceId) else { return problem("Select a Shure device.") }
            guard device.shureSupportsDestinationCommands else {
                return problem("\(device.name) doesn't accept control commands.")
            }
            switch cfg.commandKind {
            case .setChannelName:
                let names = shureNamesToSend(
                    cfg, nodeId: nodeId, graph: graph, context: context, channelCount: device.effectiveShureChannelCount)
                return sandboxText(ofNames: names, on: device) ?? problem("There's no channel name to send.")
            case .rawCommand:
                let command = filled(cfg.rawCommand)
                return command.isEmpty ? problem("There's no command.") : "\(command) to \(device.name)"
            }

        case "action.sennheiserSend":
            let cfg = graph.sennheiserSendActionConfigByNodeId[id] ?? DashboardGraph.SennheiserSendActionConfig()
            guard let device = device(cfg.deviceId) else { return problem("Select a Sennheiser device.") }
            guard device.sennheiserSupportsDestinationCommands else {
                return problem("\(device.name) doesn't accept control commands.")
            }
            let channelCount = ExternalDevicesStore.shared.sennheiserChannelCount(for: device)
            let channel = min(max(1, cfg.channelIndex), channelCount)
            guard cfg.commandKind == .advanced
                    || (cfg.commandKind != .setRfMute && device.sennheiserNetworkModel?.supportsSscV1Control == true) else {
                return problem("\(device.name) doesn't support this command.")
            }
            switch cfg.commandKind {
            case .advanced:
                return "\(cfg.method.rawValue) \(filled(cfg.path)) to \(device.name)"
            case .setChannelName:
                let names = sennheiserNamesToSend(
                    cfg, nodeId: nodeId, graph: graph, context: context, channel: channel, channelCount: channelCount)
                return sandboxText(ofNames: names, on: device) ?? problem("There's no channel name to send.")
            case .setMute:
                return "\(cfg.muteEnabled ? "Mute" : "Unmute") channel \(channel) on \(device.name)"
            case .setGain:
                return "Channel \(channel) gain \(sennheiserGain(cfg.gainDb).formatted()) dB on \(device.name)"
            case .setRfMute:
                return problem("\(device.name) doesn't support this command.")
            }

        default:
            return ""
        }
    }

    private static func joined(_ title: String, _ message: String) -> String {
        [title, message].filter { !$0.isEmpty }.joined(separator: ": ")
    }

    /// Nil when there are none. Receivers keep eight letters of a name.
    private static func sandboxText(ofNames names: [(channel: Int, name: String)], on device: ExternalDeviceConfig) -> String? {
        guard !names.isEmpty else { return nil }
        return names.map { "Channel \($0.channel) name \u{201C}\($0.name.prefix(8))\u{201D}" }.joined(separator: "\n")
            + "\non \(device.name)"
    }

    static func sandboxText(of value: OSCValue) -> String {
        switch value {
        case .int32(let number): return "\(number)"
        case .float32(let number): return "\(number)"
        case .string(let text): return "\u{201C}\(text)\u{201D}"
        case .bool(let flag): return flag ? "true" : "false"
        default: return value.debugDescription
        }
    }

    /// The message in words, then as sent, such as "Note On 60, velocity 100, channel 1 (90 3C 64)".
    static func sandboxText(ofMIDI bytes: [UInt8]) -> String {
        let hex = hexString(bytes)
        guard let status = bytes.first, bytes.count >= 2 else { return hex }
        let channel = Int(status & 0x0F) + 1
        let words: String
        switch (status & 0xF0, bytes.count) {
        case (0x90, 3): words = "Note On \(bytes[1]), velocity \(bytes[2]), channel \(channel)"
        case (0x80, 3): words = "Note Off \(bytes[1]), velocity \(bytes[2]), channel \(channel)"
        case (0xC0, 2): words = "Program Change \(bytes[1]), channel \(channel)"
        case (0xB0, 3): words = "Control \(bytes[1]) value \(bytes[2]), channel \(channel)"
        default: return hex
        }
        return "\(words) (\(hex))"
    }

    static func sandboxText(of config: KLANGActionConfig) -> String {
        var parts = [config.kind == .mute ? config.muteMode.title : config.kind.title]
        if config.kind.needsMix { parts.append("mix \(config.mix)") }
        if config.kind.needsInput { parts.append("input \(config.input)") }
        switch config.kind {
        case .setLevel, .setMixLevel: parts.append("\(config.levelDB.formatted()) dB")
        case .nudgeLevel, .nudgeMix: parts.append("by \(config.nudgeDB.formatted()) dB")
        case .recallSnapshot: parts.append("\(config.snapshotNumber)")
        default: break
        }
        return parts.joined(separator: ", ")
    }

    static func sandboxText(of config: MusicActionConfig) -> String {
        if case .failure(let error) = config.command { return "Would fail. \(error.localizedDescription)" }
        var parts = ["\(config.app.title): \(config.kind.title)"]
        if config.kind == .playItem { parts.append(config.item) }
        if config.kind.needsVolume { parts.append("\(config.volume)%") }
        if config.kind.needsSeconds { parts.append("\(config.seconds.formatted()) seconds") }
        return parts.joined(separator: ", ")
    }

    static func sandboxText(of config: CompanionActionConfig, fill: (String) -> String) -> String {
        config.kind == .setVariable ? "\(config.summary) to \u{201C}\(fill(config.variableValue))\u{201D}" : config.summary
    }

    static func sandboxText(of command: GraphCommand) -> String {
        guard case .console(let command) = command else { return "Command" }
        switch command {
        case .setChannelName(_, let channel, let name): return "Channel \(channel) name \u{201C}\(name)\u{201D}"
        case .fireSnapshot(_, .index(let index)): return "Recall scene \(index)"
        case .fireSnapshot(_, .name(let name)): return "Recall scene \(name)"
        case .setChannelParameter(_, let channel, .mute, let value): return "\(value > 0 ? "Mute" : "Unmute") channel \(channel)"
        case .setChannelParameter(_, let channel, .level, let value): return "Channel \(channel) level \(value.formatted()) dB"
        case .setChannelParameter(_, let channel, .pan, let value): return "Channel \(channel) pan \(value.formatted())"
        case .createSnapshot(_, let index): return "Create snapshot \(index)"
        case .renameSnapshot(_, let index, let name): return "Snapshot \(index) name \u{201C}\(name)\u{201D}"
        case .sendMidi(_, let bytes): return "MIDI \(hexString(bytes))"
        case .createCue(_, let index, let name): return "Create cue \(index) \u{201C}\(name)\u{201D}"
        case .createSnippet(_, let index, let name): return "Create snippet \(index) \u{201C}\(name)\u{201D}"
        case .renameSnippet(_, let slot, let name): return "Snippet \(slot) name \u{201C}\(name)\u{201D}"
        case .digicoOSC(_, let address, let value): return "\(address) \(value)"
        case .digicoOSCInt32(_, let address, let value): return "\(address) \(value)"
        case .venueOSC(_, let address, let value): return "\(address) \(sandboxText(of: value))"
        }
    }
}
