import Foundation

/// External Devices and connection settings carried by an opened .relay file,
/// held until the person chooses Replace, Merge or Skip.
///
/// Opening a file must never overwrite this Mac's config by itself: a file
/// saved on another machine, or with an older setup, would silently replace the
/// ProPresenter host/port/profiles, OSC, MIDI, Resolume, NDI and X32 settings
/// and the device list.
struct PendingImportedConfiguration {
    var externalDevices: ExternalDevicesStore.Snapshot?
    var settings: DashboardSettingsSnapshot?

    /// The config to ask about, or nil when the file matches this Mac.
    /// A file with an empty device list carries no device config, so Replace
    /// can never wipe this Mac's devices with nothing.
    static func forOpenedDocument(
        externalDevices: ExternalDevicesStore.Snapshot?,
        settings: DashboardSettingsSnapshot?,
        devicesDiffer: (ExternalDevicesStore.Snapshot) -> Bool,
        settingsDiffer: (DashboardSettingsSnapshot) -> Bool
    ) -> PendingImportedConfiguration? {
        let devices = externalDevices.flatMap { snapshot in
            snapshot.devices.isEmpty && snapshot.shureSelectedChannel == nil ? nil : snapshot
        }
        let devicesChanged = devices.map(devicesDiffer) ?? false
        let settingsChanged = settings.map(settingsDiffer) ?? false
        guard devicesChanged || settingsChanged else { return nil }
        return PendingImportedConfiguration(externalDevices: devices, settings: settings)
    }
}
