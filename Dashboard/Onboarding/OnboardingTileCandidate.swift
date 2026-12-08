import Foundation

/// A tile the Build step proposes, built from something the user set up (a device, an
/// audio input) or from the starter-tile catalog. `isIncluded` drives the checklist and
/// the preview; `key` identifies the source across visits to the step (`id` is new each
/// time the list is built). `subtitle`/`systemImage` are display-only.
struct OnboardingTileCandidate: Identifiable, Equatable {
    let id: UUID
    let key: String
    let title: String
    let module: DashboardModuleModel
    var isIncluded: Bool = true
    var subtitle: String = ""
    var systemImage: String = "square.grid.2x2"
}

enum OnboardingTileCandidateFactory {
    /// Devices without a dashboard module of their own (consoles, OSC targets) give no
    /// tile; Automation uses them instead.
    static func candidate(for device: ExternalDeviceConfig) -> OnboardingTileCandidate? {
        switch device.kind {
        case .shureWireless:
            let config = ShureModuleConfig(
                selectedChannel: ExternalDevicesStore.ShureSelectedChannel(deviceID: device.id, channelIndex: 1)
            )
            let module = DashboardModuleModel(kind: .shureWireless, order: 0, shureConfig: config)
            return OnboardingTileCandidate(
                id: UUID(),
                key: "device:\(device.id.uuidString)",
                title: device.name,
                module: module,
                subtitle: "Wireless mic and IEM status",
                systemImage: device.kind.systemImage
            )

        case .sennheiserWireless:
            let config = SennheiserWirelessModuleConfig(externalDeviceID: device.id, channelIndex: 1)
            let module = DashboardModuleModel(kind: .sennheiserWireless, order: 0, sennheiserConfig: config)
            return OnboardingTileCandidate(
                id: UUID(),
                key: "device:\(device.id.uuidString)",
                title: device.name,
                module: module,
                subtitle: "Wireless mic and IEM status",
                systemImage: device.kind.systemImage
            )

        case .audioConsole, .vistaConsole, .klangProcessor, .lightingConsole, .genericOsc:
            return nil
        }
    }

    /// Every configured audio input becomes an RTA meter tile.
    static func candidate(for input: AudioInputConfig) -> OnboardingTileCandidate {
        let model = RTAModuleModel(inputID: input.id)
        let module = DashboardModuleModel(kind: .rta(model), order: 0)
        return OnboardingTileCandidate(
            id: UUID(),
            key: "input:\(input.id.uuidString)",
            title: input.name,
            module: module,
            subtitle: "Real-time frequency analyzer",
            systemImage: "waveform"
        )
    }

    /// Builds a candidate from a starter-tile catalog entry, using the entry's default
    /// `kind` and its display subtitle and icon.
    static func candidate(for entry: DashboardModuleCatalogItem) -> OnboardingTileCandidate {
        OnboardingTileCandidate(
            id: UUID(),
            key: starterKey(entry.id),
            title: entry.title,
            module: DashboardModuleModel(kind: entry.kind, order: 0),
            subtitle: entry.subtitle,
            systemImage: entry.systemImage
        )
    }

    static func starterKey(_ catalogID: String) -> String {
        "starter:\(catalogID)"
    }
}
