import Foundation

/// What to do with a network-scan result: match it against the saved devices, name it,
/// add it, or move a saved device to its new IP. Shared by Settings › External Devices
/// and the Setup Wizard's Devices step, so both save exactly the same device.
@MainActor
enum ExternalDeviceScanAdding {
    /// The devices the scan can't find, for the note under every scan list.
    static var cannotFindNote: String {
        "\(cannotFindSentence) Add these by IP."
    }

    /// The text under "Don't see a device?" at the end of a scan list: the usual reasons a
    /// device is missing, and which ones the scan can never find.
    static var missingDeviceHint: String {
        #if os(macOS)
        let thisDevice = "Mac"
        #else
        let thisDevice = "iPad"
        #endif
        return "Check that it's turned on and on the same network as this \(thisDevice), or add it by IP. \(cannotFindSentence)"
    }

    private static var cannotFindSentence: String {
        let models = Set(AudioConsoleModel.selectionCases)
        var consoles = ["DiGiCo"]
        if models.contains(.avidVenueS6L) { consoles.append("Avid S6L") }
        if RelayBuildConfig.isVistaIntegrationEnabled { consoles.append("Vista") }
        let list = ListFormatter.localizedString(byJoining: consoles)
        return "The scan can't find \(list) consoles, or Shure ANX4, ADTD and ADTQ."
    }

    /// Whether the scan stopped because Relay may not use the local network.
    static func isLocalNetworkDenied(_ service: ExternalDeviceDiscoveryService) -> Bool {
        service.statusText.contains("Local Network permission")
    }

    /// Stable identity for a result across re-announce/re-resolve events, which give the
    /// result a fresh `id` mid-scan.
    static func key(for result: ExternalDeviceDiscoveryResult) -> String {
        "\(result.kind.rawValue)|\(result.storedHost)|\(port(for: result))"
    }

    /// Shure Wireless devices' TCP control port is always 2202, whatever port the result
    /// carries (SLP fallback discovery reports 8427, which is not the control port).
    static func port(for result: ExternalDeviceDiscoveryResult) -> UInt16 {
        if result.kind == .shureWireless {
            return 2202
        }
        return result.port
    }

    /// How a scan row relates to the saved devices: by SLP device ID, then IP, then (Shure)
    /// the device name read during the scan.
    static func match(
        for result: ExternalDeviceDiscoveryResult,
        service: ExternalDeviceDiscoveryService,
        store: ExternalDevicesStore
    ) -> ExternalDeviceScanMatch {
        ExternalDeviceScanMatcher.match(
            kind: result.kind,
            host: result.storedHost,
            shureCID: result.shureCID,
            shureDeviceName: service.shureDeviceNames[result.storedHost],
            in: store.devices
        )
    }

    /// The name the device reported (MIC3.101) when the scan read one; otherwise the
    /// advertised name, which for Shure is only the factory model string.
    static func displayName(for result: ExternalDeviceDiscoveryResult, service: ExternalDeviceDiscoveryService) -> String {
        switch result.kind {
        case .shureWireless:
            if let name = service.shureDeviceNames[result.storedHost] { return name }
        case .sennheiserWireless:
            if let name = service.sennheiserIdentities[result.storedHost]?.name { return name }
        default:
            break
        }
        return result.name
    }

    static func shureDeviceIDName(for result: ExternalDeviceDiscoveryResult, service: ExternalDeviceDiscoveryService) -> String? {
        guard result.kind == .shureWireless else { return nil }

        if let uacn = result.shureUacn, uacn.uppercased().contains("IEM") {
            return uacn.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if result.serviceType == "slp-udp-8427" {
            if let model = normalizedShureModelName(result.model),
               result.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                == model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
                return nil
            }
            return result.name
        }

        let slpMatch = service.results.first {
            $0.kind == .shureWireless &&
            $0.serviceType == "slp-udp-8427" &&
            $0.storedHost == result.storedHost
        }

        if let slpMatch {
            if let uacn = slpMatch.shureUacn, uacn.uppercased().contains("IEM") {
                return uacn.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let model = normalizedShureModelName(slpMatch.model),
               slpMatch.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                == model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
                return nil
            }
            return slpMatch.name
        }

        return nil
    }

    static func shureModelIdentifier(for result: ExternalDeviceDiscoveryResult, service: ExternalDeviceDiscoveryService) -> String? {
        guard result.kind == .shureWireless else { return result.model }

        let slpMatch = service.results.first {
            $0.kind == .shureWireless &&
            $0.serviceType == "slp-udp-8427" &&
            $0.storedHost == result.storedHost
        }

        if let model = ShureNetworkModel.mostSpecific(from: [
            slpMatch?.model,
            result.model,
            slpMatch?.name,
            result.name
        ]) {
            return model.rawValue
        }

        let raw = slpMatch?.model ?? result.model
        return normalizedShureModelName(raw)
    }

    static func normalizedShureModelName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        if upper.contains("PSM1000") {
            return "P10T"
        }
        if upper.contains("PSM900") {
            return "P9T"
        }
        if upper.contains("MCR AD") || upper.contains("MCR_AD") {
            return "ANX4"
        }
        if upper.hasSuffix("_RX") || upper.hasSuffix("-RX") {
            return String(trimmed.dropLast(3))
        }
        if upper.hasSuffix("_TX") || upper.hasSuffix("-TX") {
            return String(trimmed.dropLast(3))
        }
        return trimmed
    }

    /// Saves a new device from a scan result.
    @discardableResult
    static func add(
        _ result: ExternalDeviceDiscoveryResult,
        service: ExternalDeviceDiscoveryService,
        store: ExternalDevicesStore
    ) -> ExternalDeviceConfig {
        let resolvedPort = port(for: result)
        let scannedName = service.shureDeviceNames[result.storedHost]
        let deviceIDName = scannedName ?? shureDeviceIDName(for: result, service: service)
        let modelIdentifier = shureModelIdentifier(for: result, service: service)
        let name = displayName(for: result, service: service)
        #if DEBUG
        print("[ExternalDeviceScan] add name=\(result.name) kind=\(result.kind.rawValue) host=\(result.storedHost) port=\(resolvedPort) service=\(result.serviceType)")
        #endif
        if result.kind == .shureWireless, WirelessLoggingPreferences.shureMasterVerbose {
            let modelDescription = modelIdentifier ?? result.model ?? "unknown"
            RelayDiagnosticsStore.shared.recordShureTrace(
                "discovery add_device name=\(name) host=\(result.storedHost) port=\(resolvedPort) service=\(result.serviceType) model=\(modelDescription)"
            )
        }
        return store.addDevice(
            name: name,
            kind: result.kind,
            host: result.storedHost,
            port: resolvedPort,
            consoleModelIdentifier: result.consoleModelIdentifier,
            consoleSubmodelIdentifier: result.consoleSubmodelIdentifier,
            shureModelIdentifier: modelIdentifier,
            shureDeviceIDName: deviceIDName,
            psmSessionHost: result.shureSdtHost,
            psmSessionPort: result.shureSdtPort,
            shureDiscoveryCID: result.shureCID,
            shureDiscoveryUACN: result.shureUacn,
            shureDiscoveryFCTN: result.shureFctn,
            shureSdtHost: result.shureSdtHost,
            shureSdtPort: result.shureSdtPort,
            shureDiscoveryDDLURL: result.shureDdlURL,
            sennheiserModelIdentifier: service.sennheiserModel(for: result)?.rawValue,
            consoleBaseMidiChannel: result.consoleBaseMidiChannel
        )
    }

    /// Points a saved device at the IP the scan found it on.
    static func updateMovedDevice(
        _ deviceID: UUID,
        from previousHost: String,
        to result: ExternalDeviceDiscoveryResult,
        store: ExternalDevicesStore
    ) {
        #if DEBUG
        print("[ExternalDeviceScan] update host device=\(deviceID) from=\(previousHost) to=\(result.storedHost)")
        #endif
        if result.kind == .shureWireless, WirelessLoggingPreferences.shureMasterVerbose {
            RelayDiagnosticsStore.shared.recordShureTrace(
                "discovery update_host from=\(previousHost) to=\(result.storedHost) service=\(result.serviceType)"
            )
        }
        store.updateDevice(id: deviceID) { device in
            device.host = result.storedHost
            if let cid = result.shureCID { device.shureDiscoveryCID = cid }
            if device.shureSdtHost == previousHost || result.shureSdtHost != nil {
                device.shureSdtHost = result.shureSdtHost ?? result.storedHost
            }
            if let port = result.shureSdtPort { device.shureSdtPort = port }
            if device.psmSessionHost == previousHost {
                device.psmSessionHost = result.shureSdtHost ?? result.storedHost
            }
        }
    }

    /// Records what the scan learned about devices already added: the SLP device ID, so a
    /// later scan still recognises them after an IP change, and the device name when none
    /// is saved. Leaves values that are already set alone.
    static func backfillScanIdentities(service: ExternalDeviceDiscoveryService, store: ExternalDevicesStore) {
        for result in service.results where result.kind == .shureWireless {
            guard case .alreadyAdded(let deviceID) = match(for: result, service: service, store: store),
                  let device = store.devices.first(where: { $0.id == deviceID }) else { continue }
            if device.shureDiscoveryCID == nil, let cid = result.shureCID {
                store.updateDevice(id: deviceID) { $0.shureDiscoveryCID = cid }
            }
            let savedName = device.shureDeviceIDName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if savedName.isEmpty, let name = service.shureDeviceNames[result.storedHost] {
                store.updateShureDeviceIDName(deviceID: deviceID, name: name)
            }
        }
    }
}
