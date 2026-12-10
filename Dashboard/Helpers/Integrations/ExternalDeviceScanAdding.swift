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
            klangUnitName: klangUnitName(for: result),
            in: store.devices
        )
    }

    /// The unit name a KLANG processor reported, for spotting one that changed IP. Nil for
    /// other kinds and for a processor that didn't give a name (the row then shows a
    /// stand-in, which mustn't match a saved device called that).
    static func klangUnitName(for result: ExternalDeviceDiscoveryResult) -> String? {
        guard result.kind == .klangProcessor, result.name != KLANGDiscoveredProcessor.fallbackName else { return nil }
        return result.name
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
        // A KLANG row's model is display text ("KLANG:vokal+ · KOS 6.1.3"), not a model code.
        if result.kind == .klangProcessor { return nil }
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

// MARK: - Reads after adding

/// What the scan itself doesn't read: console channel names (X32/M32, dLive, Avantis) and
/// Shure device and channel names. Runs in the background after devices are added or moved
/// from a scan, in Settings and in the Setup Wizard alike.
extension ExternalDeviceScanAdding {
    /// Reads channel names for the new consoles and refreshes the new and moved Shure devices.
    /// The Setup Wizard calls this; Settings calls the two parts itself so its Shure refresh
    /// can show progress.
    static func readDetailsAfterAdding(added: [ExternalDeviceConfig], moved: [ExternalDeviceConfig] = []) {
        syncConsoleChannelNames(added)
        let shure = (added + moved).filter { $0.kind == .shureWireless }
        guard !shure.isEmpty else { return }
        Task.detached(priority: .utility) {
            await refreshShureDevices(shure, status: { _ in }, shouldContinue: { true })
        }
    }

    /// How many channel names to read from a console, or nil when Relay can't read them
    /// (SQ's protocol has no channel-name message; Qu, WING and Yamaha have no read here).
    nonisolated static func channelNameSyncCount(for device: ExternalDeviceConfig) -> Int? {
        guard device.kind == .audioConsole else { return nil }
        if X32ModelIdentifier.matches(device.consoleModelIdentifier) { return 32 }
        switch device.audioConsoleModel {
        case .allenHeathDlive: return 128
        case .allenHeathAvantis: return 96  // Avantis V2.0+ firmware
        default: return nil
        }
    }

    /// Reads and saves channel names for each console that supports it, one at a time.
    static func syncConsoleChannelNames(_ devices: [ExternalDeviceConfig]) {
        let consoles = devices.filter { $0.isEnabled && channelNameSyncCount(for: $0) != nil }
        guard !consoles.isEmpty else { return }
        Task.detached(priority: .utility) {
            for device in consoles {
                guard let count = channelNameSyncCount(for: device) else { continue }
                let isX32 = X32ModelIdentifier.matches(device.consoleModelIdentifier)
                let map: [Int: String]
                if isX32 {
                    map = await ConsoleConnectorRegistry.shared
                        .syncX32ChannelNames(externalDeviceId: device.id, channelCount: count, timeout: 2.0)
                } else {
                    map = await ConsoleConnectorRegistry.shared
                        .syncAllenHeathChannelNames(externalDeviceId: device.id, channelCount: count, timeout: 1.0)
                }
                if !map.isEmpty {
                    let now = Date()
                    await MainActor.run {
                        ExternalDevicesStore.shared.updateDevice(id: device.id) { $0.lastChannelSyncAt = now }
                        if isX32 {
                            persistX32ChannelNames(map, at: now, deviceID: device.id)
                        } else {
                            persistAllenHeathChannelNames(map, at: now, deviceID: device.id)
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    static func persistX32ChannelNames(_ map: [Int: String], at date: Date, deviceID: UUID) {
        let mapKey = "prodlink.x32sync.map.\(deviceID.uuidString)"
        let tsKey = "prodlink.x32sync.ts.\(deviceID.uuidString)"
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: mapKey)
        } else {
            UserDefaults.standard.removeObject(forKey: mapKey)
        }
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: tsKey)
    }

    static func persistAllenHeathChannelNames(_ map: [Int: String], at date: Date, deviceID: UUID) {
        let mapKey = "prodlink.ah.sync.map.\(deviceID.uuidString)"
        let tsKey = "prodlink.ah.sync.ts.\(deviceID.uuidString)"
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: mapKey)
        } else {
            UserDefaults.standard.removeObject(forKey: mapKey)
        }
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: tsKey)
        UserDefaults.standard.removeObject(forKey: "prodlink.dlive.sync.map.\(deviceID.uuidString)")
        UserDefaults.standard.removeObject(forKey: "prodlink.dlive.sync.ts.\(deviceID.uuidString)")
    }

    nonisolated static func isP10TDevice(_ device: ExternalDeviceConfig) -> Bool {
        let model = device.shureModelIdentifier?.uppercased() ?? ""
        let name = device.name.uppercased()
        if model.contains("P10T") || model.contains("PSM1000") {
            return true
        }
        if name.contains("P10T") || name.contains("PSM 1000") || name.contains("PSM1000") {
            return true
        }
        if let uacn = device.shureDiscoveryUACN?.uppercased(),
           uacn.contains("P10T") || uacn.contains("PSM1000") {
            return true
        }
        if let fctn = device.shureDiscoveryFCTN?.uppercased(),
           fctn.contains("P10T") || fctn.contains("PSM1000") {
            return true
        }
        return false
    }

    /// Reads device and channel names from each Shure device: four at a time with an 18 s
    /// cap each, then P10Ts one by one.
    /// - Parameters:
    ///   - status: progress text, for a view that shows it.
    ///   - shouldContinue: returning false skips the devices not started yet.
    nonisolated static func refreshShureDevices(
        _ devices: [ExternalDeviceConfig],
        status: @escaping (String) async -> Void,
        shouldContinue: @escaping () async -> Bool
    ) async {
        let p10tDevices = devices.filter { Self.isP10TDevice($0) }
        let nonP10tDevices = devices.filter { !Self.isP10TDevice($0) }
#if DEBUG
        print("[ExternalDevices] Shure refresh classification p10t=\(p10tDevices.count) nonP10t=\(nonP10tDevices.count)")
        for device in p10tDevices {
            let model = device.shureModelIdentifier ?? ""
            let uacn = device.shureDiscoveryUACN ?? ""
            let fctn = device.shureDiscoveryFCTN ?? ""
            print("[ExternalDevices] Shure refresh P10T device=\(device.name) host=\(device.host):\(device.port) model=\(model) uacn=\(uacn) fctn=\(fctn)")
        }
#endif
        let p10tSnapshot = p10tDevices
        let nonP10tSnapshot = nonP10tDevices

        async let nonP10tRefresh: Void = {
            let total = nonP10tSnapshot.count
            var completedCount = 0
            var timeoutCount = 0
            let maxConcurrent = 4
            var iterator = Array(nonP10tSnapshot.enumerated()).makeIterator()

            await withTaskGroup(of: (Int, Bool, ExternalDeviceConfig).self) { group in
                func submitNext() {
                    guard let next = iterator.next() else { return }
                    let (index, device) = next
                    group.addTask {
                        let keepGoing = await shouldContinue()
                        guard keepGoing else { return (index, false, device) }
                        let label = "(\(index + 1)/\(total)) \(device.name) \(device.host)"
                        await status("Refreshing \(label)…")
                        let completed = await Self.refreshShureAfterScanWithTimeout(device)
                        if completed {
                            await MainActor.run {
                                ExternalDevicesStore.shared.updateDevice(id: device.id) { device in
                                    device.lastChannelSyncAt = Date()
                                }
                            }
                        }
                        return (index, completed, device)
                    }
                }

                if total > 0 {
                    for _ in 0..<min(maxConcurrent, total) {
                        submitNext()
                    }

                    while let (_, completed, device) = await group.next() {
                        if completed {
                            completedCount += 1
                        } else {
                            timeoutCount += 1
                            let label = "\(device.name) \(device.host)"
                            await status("Timed out \(label)")
#if DEBUG
                            print("[ExternalDevices] Shure refresh timed out device=\(device.name) host=\(device.host):\(device.port)")
#endif
                        }
                        submitNext()
                    }
                }
            }
#if DEBUG
            if completedCount < total {
                print("[ExternalDevices] Shure refresh incomplete completed=\(completedCount) total=\(total) timeouts=\(timeoutCount)")
            } else {
                print("[ExternalDevices] Shure refresh complete completed=\(completedCount) total=\(total)")
            }
#endif
        }()

        if !p10tSnapshot.isEmpty {
#if DEBUG
            print("[ExternalDevices] Shure P10T post-refresh start count=\(p10tSnapshot.count)")
#endif
            for (index, device) in p10tSnapshot.enumerated() {
#if DEBUG
                let existing = device.shureDeviceIDName ?? ""
                print("[ExternalDevices] Shure P10T device ID refresh start device=\(device.name) host=\(device.host):\(device.port) existing=\(existing)")
#endif
                let label = "(\(index + 1)/\(p10tSnapshot.count)) \(device.name) \(device.host)"
                await status("Refreshing \(label) names…")
                _ = await ShureWirelessService.refreshDeviceIDNameSync(
                    for: device,
                    allowP10T: true,
                    forceRefresh: true,
                    timeoutSeconds: 8.0
                )
                await status("Refreshing \(label) channel names…")
                _ = await ShureWirelessService.refreshChannelNamesSync(
                    for: device,
                    timeoutSeconds: 3.0
                )
                await MainActor.run {
                    ExternalDevicesStore.shared.updateDevice(id: device.id) { device in
                        device.lastChannelSyncAt = Date()
                    }
                }
            }
#if DEBUG
            print("[ExternalDevices] Shure P10T post-refresh done")
#endif
        }

        _ = await nonP10tRefresh
        Task.detached(priority: .utility) {
#if DEBUG
            print("[ExternalDevices] Shure device ID post-refresh start count=\(devices.count)")
#endif

            for device in nonP10tSnapshot {
                await ShureWirelessService.refreshDeviceIDName(for: device)
            }

#if DEBUG
            print("[ExternalDevices] Shure device ID post-refresh done")
#endif
        }

#if DEBUG
        print("[ExternalDevices] Shure refresh main loop complete")
#endif
    }

    nonisolated static func refreshShureAfterScanWithTimeout(_ device: ExternalDeviceConfig) async -> Bool {
        let isP10T = Self.isP10TDevice(device)

#if DEBUG
        print("[ExternalDevices] Shure refresh task start device=\(device.name) host=\(device.host):\(device.port)")
#endif

        if isP10T {
            // Skip P10T during the concurrent phase; a sequential pass runs later.
            return true
        }

        let timeout: TimeInterval = 18.0
        return await withTaskGroup(of: (Bool, Bool)?.self) { group in
            group.addTask {
                let result = await ShureWirelessService.refreshShureAfterScan(for: device)
                return result
            }
            group.addTask {
                let nanos = UInt64(max(0, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                return nil
            }
            let resultTuple = await group.next() ?? nil
            group.cancelAll()
            let result = resultTuple.map { $0.0 || $0.1 } ?? false
#if DEBUG
            if let resultTuple {
                print("[ExternalDevices] Shure refresh task done device=\(device.name) idOK=\(resultTuple.0) channelOK=\(resultTuple.1)")
            } else {
                print("[ExternalDevices] Shure refresh task timeout device=\(device.name)")
            }
#endif
            return result
        }
    }
}
