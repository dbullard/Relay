//
//  SharedTabGear.swift
//  Relay
//
//  What a tile on a shared tab says about gear that each computer chooses for itself
//  (`preservingLocalConnectionConfig`).
//

import SwiftUI

enum SharedTabGear {
    /// The line under a tile's settings on a shared tab, or nil for tiles that use no gear.
    static func settingsNote(for kind: DashboardModuleKind) -> String? {
        let choice: String
        switch kind {
        case .shureWireless, .sennheiserWireless: choice = "receiver chosen here is"
        case .shureOverview: choice = "receivers chosen here are"
        case .proPresenter, .resolume: choice = "connection chosen here is"
        case .dawTransport: choice = "DAW chosen here is"
        case .ndi: choice = "source chosen here is"
        case .rta, .spectrograph, .dbReader: choice = "input chosen here is"
        case .liveTranscription: choice = "inputs chosen here are"
        // These follow each other between computers that have the same one.
        case .consoleMeters: return "This tab is shared. A computer that doesn\u{2019}t have this console keeps its own choice."
        case .klangCue: return "This tab is shared. A computer that doesn\u{2019}t have this processor keeps its own choice."
        default: return nil
        }
        return "This tab is shared, but the \(choice) for this computer only."
    }

    /// What to show in place of a tile whose gear isn't set up on this computer, or nil when it is.
    /// Tiles with nothing chosen say so themselves.
    static func notSetUpHere(
        _ module: DashboardModuleModel, in tile: DashboardTileModel, deviceIDs: Set<UUID>, audioInputIDs: Set<UUID>,
        isViewOnly: Bool = false
    ) -> SharedTabPrompt? {
        guard let gear = missingGear(module, in: tile, deviceIDs: deviceIDs, audioInputIDs: audioInputIDs) else { return nil }
        let choose = "hoose this computer\u{2019}s \(gear) in the tile\u{2019}s settings."
        return SharedTabPrompt(
            title: "Set up on this computer",
            // Settings can't be opened while only viewing.
            message: isViewOnly ? "Switch this tab to Edit, then c\(choose)" : "C\(choose)")
    }

    private static func missingGear(
        _ module: DashboardModuleModel, in tile: DashboardTileModel, deviceIDs: Set<UUID>, audioInputIDs: Set<UUID>
    ) -> String? {
        func missing(_ chosen: UUID?, from known: Set<UUID>) -> Bool { chosen.map { !known.contains($0) } ?? false }
        switch module.kind {
        case .shureWireless:
            guard module.shureConfig?.demoEnabled != true else { return nil }
            return missing((module.shureConfig?.selectedChannel ?? tile.shureSelectedChannel)?.deviceID, from: deviceIDs) ? "receiver" : nil
        case .shureOverview:
            guard let config = module.shureOverviewConfig, config.deviceScope == .selectedDevices,
                  !config.selectedDeviceIDs.isEmpty else { return nil }
            return config.selectedDeviceIDs.allSatisfy { !deviceIDs.contains($0) } ? "receivers" : nil
        case .sennheiserWireless:
            guard module.sennheiserConfig?.demoEnabled != true else { return nil }
            return missing(module.sennheiserConfig?.externalDeviceID, from: deviceIDs) ? "receiver" : nil
        case .consoleMeters(let model): return missing(model.deviceID, from: deviceIDs) ? "console" : nil
        case .klangCue(let model): return missing(model.deviceID, from: deviceIDs) ? "KLANG processor" : nil
        case .rta(let model):
            let inputs = ([model.inputID] + model.additionalInputIDs).compactMap { $0 }
            return !inputs.isEmpty && inputs.allSatisfy { !audioInputIDs.contains($0) } ? "input" : nil
        // Linked to the RTA, it reads the RTA's input.
        case .spectrograph(let model): return !model.linkToRTA && missing(model.inputID, from: audioInputIDs) ? "input" : nil
        case .dbReader(let model): return missing(model.inputID, from: audioInputIDs) ? "input" : nil
        default: return nil
        }
    }
}

/// Shows "Set up on this computer" in place of a tile on a shared tab whose gear isn't here.
struct SharedTabGearGate: ViewModifier {
    let module: DashboardModuleModel
    let tile: DashboardTileModel
    let tab: DashboardTab
    @ObservedObject private var devices = ExternalDevicesStore.shared
    @ObservedObject private var viewModes = SyncedTabViewModes.shared

    private var prompt: SharedTabPrompt? {
        guard tab.syncGroupID != nil else { return nil }
        return SharedTabGear.notSetUpHere(
            module, in: tile, deviceIDs: Set(devices.devices.map(\.id)),
            audioInputIDs: Set(AudioInputsConfigStore.shared.inputs.map(\.id)), isViewOnly: viewModes.isViewOnly(tab))
    }

    func body(content: Content) -> some View {
        if let prompt {
            ModuleEmptyState(prompt.title, systemImage: "gearshape", hint: prompt.message)
        } else {
            content
        }
    }
}
