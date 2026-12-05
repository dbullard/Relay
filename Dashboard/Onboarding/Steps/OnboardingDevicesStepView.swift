import SwiftUI

/// Auto-scans all network-discoverable hardware (Qu, X32/M32, Wing, Shure
/// Wireless, Sennheiser Wireless) via the same ExternalDeviceDiscoveryService used
/// by ExternalDevicesSettingsView, and lets the user add found devices with one tap.
/// (DiGiCo consoles have no discovery probe and are add-manually-only elsewhere in the app.)
struct OnboardingDevicesStepView: View {
    @StateObject private var discoveryService = ExternalDeviceDiscoveryService()
    @State private var addedResultKeys: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(discoveryService.statusText)
                    .foregroundStyle(.secondary)
                Spacer()
                if discoveryService.isScanning {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    discoveryService.startScan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(discoveryService.isScanning)
            }

            Text("Some devices (DiGiCo consoles, Shure ANX4 / ADTD / ADTQ) don't answer network discovery. Add them by IP address later in Settings › External Devices.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 8) {
                    if discoveryService.results.isEmpty && !discoveryService.isScanning {
                        Text("No devices found yet. Check that this device is on the same network as your gear, then Rescan.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    }
                    ForEach(discoveryService.results) { result in
                        let isAdded = addedResultKeys.contains(discoveryKey(for: result))
                            || scanMatch(for: result).isAlreadyAdded
                        Button {
                            add(result)
                        } label: {
                            OnboardingChecklistRow(
                                icon: result.kind.systemImage,
                                title: scannedName(for: result) ?? result.name,
                                subtitle: result.kind.displayName
                            ) {
                                if isAdded {
                                    Label("Added", systemImage: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                } else {
                                    Text("Add")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isAdded)
                    }
                }
            }
        }
        .padding(20)
        .onAppear {
            discoveryService.startScan()
        }
        .onDisappear { discoveryService.stopScan() }
    }

    /// Stable identity for a discovery result across re-announce/re-resolve events, which
    /// generate a fresh `ExternalDeviceDiscoveryResult.id` (a UUID) mid-scan. Mirrors
    /// `ExternalDevicesSettingsView.discoveryKey(for:)`.
    private func discoveryKey(for result: ExternalDeviceDiscoveryResult) -> String {
        "\(result.kind.rawValue)|\(result.storedHost)|\(resolvedDiscoveryPort(for: result))"
    }

    /// Shure Wireless devices' real TCP control port is always 2202, regardless of the
    /// port carried by the discovery result (SLP fallback discovery reports 8427, which is
    /// not the control port). Mirrors `ExternalDevicesSettingsView.resolvedDiscoveryPort(for:)`.
    private func resolvedDiscoveryPort(for result: ExternalDeviceDiscoveryResult) -> UInt16 {
        if result.kind == .shureWireless {
            return 2202
        }
        return result.port
    }

    /// The name a Shure (MIC3.101) or Sennheiser device reported during the scan, if it answered.
    private func scannedName(for result: ExternalDeviceDiscoveryResult) -> String? {
        switch result.kind {
        case .shureWireless: return discoveryService.shureDeviceNames[result.storedHost]
        case .sennheiserWireless: return discoveryService.sennheiserIdentities[result.storedHost]?.name
        default: return nil
        }
    }

    private func scanMatch(for result: ExternalDeviceDiscoveryResult) -> ExternalDeviceScanMatch {
        ExternalDeviceScanMatcher.match(
            kind: result.kind,
            host: result.storedHost,
            shureCID: result.shureCID,
            shureDeviceName: scannedName(for: result),
            in: ExternalDevicesStore.shared.devices
        )
    }

    private func add(_ result: ExternalDeviceDiscoveryResult) {
        switch scanMatch(for: result) {
        case .alreadyAdded:
            addedResultKeys.insert(discoveryKey(for: result))
            return
        case .moved(let deviceID, _):
            // A device saved earlier that now has a different IP: point it at the new one.
            ExternalDevicesStore.shared.updateDevice(id: deviceID) { device in
                device.host = result.storedHost
                if let cid = result.shureCID { device.shureDiscoveryCID = cid }
            }
            addedResultKeys.insert(discoveryKey(for: result))
            return
        case .new:
            break
        }
        let resolvedPort = resolvedDiscoveryPort(for: result)
        let name = scannedName(for: result)
        _ = ExternalDevicesStore.shared.addDevice(
            name: name ?? result.name,
            kind: result.kind,
            host: result.storedHost,
            port: resolvedPort,
            consoleModelIdentifier: result.consoleModelIdentifier,
            consoleSubmodelIdentifier: result.consoleSubmodelIdentifier,
            shureDeviceIDName: result.kind == .shureWireless ? name : nil,
            shureDiscoveryCID: result.shureCID,
            shureDiscoveryUACN: result.shureUacn,
            shureDiscoveryFCTN: result.shureFctn,
            shureSdtHost: result.shureSdtHost,
            shureSdtPort: result.shureSdtPort,
            shureDiscoveryDDLURL: result.shureDdlURL,
            sennheiserModelIdentifier: discoveryService.sennheiserModel(for: result)?.rawValue,
            consoleBaseMidiChannel: result.consoleBaseMidiChannel
        )
        addedResultKeys.insert(discoveryKey(for: result))
    }
}
