//
//  ExternalDeviceDiscovery.swift
//  Relay
//
//  Created by Relay on 4/2026.
//

import Foundation
import Network
import Combine

struct ExternalDeviceDiscoveryResult: Identifiable, Hashable {
    let id = UUID()
    let kind: ExternalDeviceKind
    let name: String
    let model: String?
    let consoleModelIdentifier: String?
    let consoleSubmodelIdentifier: String?
    let host: String
    let displayHost: String
    let storedHost: String
    let port: UInt16
    let serviceType: String
    let isProvisional: Bool
    let shureCID: UUID?
    let shureUacn: String?
    let shureFctn: String?
    let shureSdtHost: String?
    let shureSdtPort: UInt16?
    let shureDdlURL: String?
    /// Allen & Heath: the base MIDI channel (0-15) the console answered on, when known.
    var consoleBaseMidiChannel: UInt8? = nil
}

/// How a scan result relates to the devices already saved.
nonisolated enum ExternalDeviceScanMatch: Equatable {
    case new
    case alreadyAdded(UUID)
    /// The same device at a new address. Matched by its SLP device ID, or for Shure by its
    /// device name (MIC3.105), or for a KLANG processor by its unit name ("FBR unit(2)"),
    /// when exactly one saved device has that name.
    case moved(UUID, previousHost: String)

    var isAlreadyAdded: Bool {
        if case .alreadyAdded = self { return true }
        return false
    }
}

nonisolated enum ExternalDeviceScanMatcher {
    static func match(
        kind: ExternalDeviceKind,
        host: String,
        shureCID: UUID?,
        shureDeviceName: String?,
        klangUnitName: String? = nil,
        in devices: [ExternalDeviceConfig]
    ) -> ExternalDeviceScanMatch {
        let sameKind = devices.filter { $0.kind == kind }
        let target = normalizedHost(host)

        if let shureCID, let device = sameKind.first(where: { $0.shureDiscoveryCID == shureCID }) {
            return normalizedHost(device.host) == target
                ? .alreadyAdded(device.id)
                : .moved(device.id, previousHost: device.host)
        }
        if let device = sameKind.first(where: { normalizedHost($0.host) == target }) {
            return .alreadyAdded(device.id)
        }
        if kind == .shureWireless, let name = normalizedName(shureDeviceName) {
            let named = sameKind.filter { normalizedName($0.shureDeviceIDName) == name }
            if named.count == 1 {
                return .moved(named[0].id, previousHost: named[0].host)
            }
        }
        // A KLANG processor added from a scan is saved under its unit name.
        if kind == .klangProcessor, let name = normalizedName(klangUnitName) {
            let named = sameKind.filter { normalizedName($0.name) == name }
            if named.count == 1 {
                return .moved(named[0].id, previousHost: named[0].host)
            }
        }
        return .new
    }

    private static func normalizedHost(_ host: String) -> String {
        host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.uppercased()
    }
}

/// Asks a Shure device for its name over the command-string port (TCP 2202). AD4, ULX-D and
/// QLX-D answer `GET DEVICE_ID` (`< REP DEVICE_ID {MIC3.101   } >`); a PSM1000 P10T answers
/// `GET DEVICE_NAME` (`< REPORT DEVICE_NAME IEM3.107 >`). Each family rejects or ignores the
/// other key, so one connection asks both. Read-only: no SET commands.
nonisolated enum ShureScanIdentity {
    static let queryPayload = "< GET DEVICE_ID >\r\n< GET DEVICE_NAME >\r\n"

    /// The device name in one `< ... >` frame, or nil when the frame isn't a name reply.
    static func name(fromFrame frame: String) -> String? {
        var body = frame.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("<") { body.removeFirst() }
        if body.hasSuffix(">") { body.removeLast() }
        let tokens = body.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 3,
              ["REP", "REPORT"].contains(tokens[0].uppercased()),
              ["DEVICE_ID", "DEVICE_NAME"].contains(tokens[1].uppercased()) else {
            return nil
        }
        let value: String
        if let open = body.firstIndex(of: "{"), let close = body.lastIndex(of: "}"), open < close {
            value = String(body[body.index(after: open)..<close])
        } else {
            value = tokens[2...].joined(separator: " ")
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Complete `< ... >` frames in `buffer`, plus whatever follows the last one.
    static func frames(in buffer: String) -> (frames: [String], remainder: String) {
        var frames: [String] = []
        var remainder = buffer
        while let open = remainder.firstIndex(of: "<"),
              let close = remainder[open...].firstIndex(of: ">") {
            frames.append(String(remainder[open...close]))
            remainder = String(remainder[remainder.index(after: close)...])
        }
        return (frames, remainder)
    }

    static func queryName(host: String, port: UInt16 = 2202, timeout: TimeInterval = 2.5) async -> String? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "ShureScanIdentity.query")
        let state = ScanIdentityQueryState<String>()

        return await withCheckedContinuation { continuation in
            state.continuation = continuation
            @Sendable func finish(_ name: String?) {
                if state.resumeOnce(with: name) {
                    connection.cancel()
                }
            }
            @Sendable func receive() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        let (frames, remainder) = frames(in: state.buffer + String(decoding: data, as: UTF8.self))
                        state.buffer = remainder.count > 4096 ? String(remainder.suffix(1024)) : remainder
                        if let name = frames.lazy.compactMap({ name(fromFrame: $0) }).first {
                            finish(name)
                            return
                        }
                    }
                    if isComplete || error != nil {
                        finish(nil)
                        return
                    }
                    receive()
                }
            }
            connection.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    connection.send(content: Data(queryPayload.utf8), completion: .contentProcessed { _ in })
                    receive()
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }
}

/// Asks a Sennheiser SSC device (EW-DX and other SSCv1 gear, UDP port 45) what it is:
/// `/device/identity/product` and `/device/name`. Read-only.
nonisolated enum SennheiserScanIdentity {
    struct Info: Equatable, Sendable {
        let product: String?
        let name: String?
    }

    static let queryPayload = #"{"device":{"identity":{"product":null},"name":null}}"#

    /// SSCv1 answers on UDP; Spectera's SSCv2 API is HTTPS on 443 and isn't asked.
    static func isSSCv1(port: UInt16) -> Bool { port != 443 }

    /// The product and name in one SSC reply, or nil when it carries neither.
    static func info(fromReply data: Data) -> Info? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let device = object["device"] as? [String: Any] else { return nil }
        func text(_ value: Any?) -> String? {
            guard let string = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !string.isEmpty else { return nil }
            return string
        }
        let product = text((device["identity"] as? [String: Any])?["product"])
        let name = text(device["name"])
        guard product != nil || name != nil else { return nil }
        return Info(product: product, name: name)
    }

    static func query(host: String, port: UInt16 = 45, timeout: TimeInterval = 2.0) async -> Info? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
        let queue = DispatchQueue(label: "SennheiserScanIdentity.query")
        let state = ScanIdentityQueryState<Info>()

        return await withCheckedContinuation { continuation in
            state.continuation = continuation
            @Sendable func finish(_ info: Info?) {
                if state.resumeOnce(with: info) {
                    connection.cancel()
                }
            }
            @Sendable func receive() {
                connection.receiveMessage { data, _, _, error in
                    if let data, let info = info(fromReply: data) {
                        finish(info)
                        return
                    }
                    if error != nil {
                        finish(nil)
                        return
                    }
                    receive()
                }
            }
            connection.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    connection.send(content: Data(queryPayload.utf8), completion: .contentProcessed { _ in })
                    receive()
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    /// The model to save for a scanned device: from the product it reported, else from its
    /// advertised name, else Spectera when it only offers the HTTPS API.
    @MainActor
    static func model(serviceName: String, port: UInt16, product: String?) -> SennheiserNetworkModel? {
        if let product, let model = SennheiserNetworkModel.from(deviceName: product) {
            return model
        }
        if let model = SennheiserNetworkModel.from(deviceName: serviceName) {
            return model
        }
        return port == 443 ? .specteraBaseStation : nil
    }

    /// A device that named a product Relay can't read (a ceiling mic, a speaker): leave it out.
    @MainActor
    static func isUnsupportedProduct(_ product: String?) -> Bool {
        guard let product else { return false }
        guard let model = SennheiserNetworkModel.from(deviceName: product) else { return true }
        return !model.isSupportedNow
    }
}

/// One identity query's mutable state. Touched only on the query's own serial queue,
/// except `resumeOnce`, which is locked so the continuation resumes exactly once.
private nonisolated final class ScanIdentityQueryState<Value: Sendable>: @unchecked Sendable {
    var continuation: CheckedContinuation<Value?, Never>?
    var buffer = ""
    private let lock = NSLock()

    func resumeOnce(with value: Value?) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return false }
        pending.resume(returning: value)
        return true
    }
}

@MainActor
final class ExternalDeviceDiscoveryService: ObservableObject {
    @Published private(set) var results: [ExternalDeviceDiscoveryResult] = []
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var statusText: String = "Idle"
    /// Names read from Shure devices during the scan, keyed by `storedHost`.
    @Published private(set) var shureDeviceNames: [String: String] = [:]
    /// What Sennheiser devices said they are during the scan, keyed by `storedHost`.
    @Published private(set) var sennheiserIdentities: [String: SennheiserScanIdentity.Info] = [:]
    /// Why the scan can't hear Shure devices, when it can't (e.g. UDP 8427 already in use).
    @Published private(set) var shureListenerProblem: String?
    var debugLoggingEnabled: Bool = false

    private struct ServiceEntry {
        let type: String
        let kind: ExternalDeviceKind
        let isProvisional: Bool
    }

    // Shure gear is found by its SLP adverts (ShureSLPDiscoveryService). Real Shure units
    // advertise no Bonjour services, so only Sennheiser is browsed here. SSC devices
    // (EW-DX) announce `_ssc._udp`, and may also announce `_ssc._tcp`; Spectera's HTTPS API
    // is `_ssc._tcp` on 443.
    private static let sscUDPType = "_ssc._udp"
    private let serviceEntries: [ServiceEntry] = [
        ServiceEntry(type: "_ssc._udp", kind: .sennheiserWireless, isProvisional: false),
        ServiceEntry(type: "_ssc._tcp", kind: .sennheiserWireless, isProvisional: false)
    ]
    private var sennheiserQueriedHosts: Set<String> = []
    /// Hosts that said they're Sennheiser gear Relay can't read; kept out of the list.
    private var unsupportedSennheiserHosts: Set<String> = []

    private var browsers: [NWBrowser] = []
    private let queue = DispatchQueue(label: "ExternalDeviceDiscoveryService")
    private var seenKeys: Set<String> = []
    private let shureSLPService = ShureSLPDiscoveryService()
    private var shureSLPCancellable: AnyCancellable?
    private var shureNameQueryHosts: Set<String> = []
    private var pendingShureNameHosts: [String] = []
    private var activeShureNameQueries = 0
    private let maxConcurrentShureNameQueries = 4
    /// Bumped on each scan so name queries from an earlier scan don't land in this one.
    private var scanGeneration = 0
    private var resolveConnections: [ObjectIdentifier: NWConnection] = [:]
    private let resolveTimeoutSeconds: TimeInterval = 5
    private let x32M32Service = X32M32DiscoveryService()
    private var x32M32Cancellable: AnyCancellable?
    private let dLiveService = DLiveDiscoveryService()
    private var dLiveCancellable: AnyCancellable?
    private var dLiveSweepCancellable: AnyCancellable?
    private let quService = QuDiscoveryService()
    private var quCancellable: AnyCancellable?
    private var quSweepCancellable: AnyCancellable?
    /// The Qu sweep waits for the dLive sweep: both use TCP 51325, and a Qu-5/6/7 serves one
    /// client at a time, so running them together let the Qu search take the only connection
    /// with a request that console ignores, and the dLive search's (which reads it) was reset.
    private var quSweepPending = false
    private let yamahaService = YamahaDiscoveryService()
    private var yamahaCancellable: AnyCancellable?
    private var yamahaSweepCancellable: AnyCancellable?
    private let wingService = WingDiscoveryService()
    private var wingCancellable: AnyCancellable?
    private let klangService = KLANGDiscoveryService()
    private var klangCancellable: AnyCancellable?
    private var resolvedServiceKeys: [String: Date] = [:]
    private let resolveCooldownSeconds: TimeInterval = 30
    private var scanIdleTimeoutWorkItem: DispatchWorkItem?
    /// Ends the scan once nothing new has turned up for this long. Shure units advertise
    /// about every 4 s, so all of them appear well inside it; repeat adverts from devices
    /// already listed don't extend it. Only a newly listed device restarts it: the X32 and
    /// Wing probes and replies don't (Wing re-broadcasts every 3 s, which kept it from ever
    /// running out). The Qu, dLive and Yamaha TCP sweeps don't extend it either: if it runs
    /// out while one is still probing, the scan ends when that sweep finishes.
    private let scanIdleTimeoutSeconds: TimeInterval = 15
    private var idleTimeoutElapsedDuringSweep = false
    private var scanStartedAt: Date?

    private func recordShureDiscoveryTrace(_ message: String, model: String? = nil) {
        guard WirelessLoggingPreferences.shureMasterVerbose else { return }
        if let model, !WirelessLoggingPreferences.isVerboseShure(forModel: model) {
            return
        }
        RelayDiagnosticsStore.shared.recordShureTrace("discovery \(message)")
    }

    func startScan() {
        stopScan()
        results.removeAll()
        seenKeys.removeAll()
        resolvedServiceKeys.removeAll()
        shureDeviceNames.removeAll()
        sennheiserIdentities.removeAll()
        sennheiserQueriedHosts.removeAll()
        unsupportedSennheiserHosts.removeAll()
        shureNameQueryHosts.removeAll()
        pendingShureNameHosts.removeAll()
        shureListenerProblem = nil
        scanGeneration += 1
        scanStartedAt = Date()
        isScanning = true
        statusText = "Scanning local network…"

        scheduleIdleTimeout()

        if shureSLPCancellable == nil {
            shureSLPCancellable = shureSLPService.$devices
                .receive(on: DispatchQueue.main)
                .sink { [weak self] devices in
                    self?.handleShureSLPDevices(devices)
                }
        }
        if x32M32Cancellable == nil {
            x32M32Cancellable = x32M32Service.$devices
                .receive(on: DispatchQueue.main)
                .sink { [weak self] devices in
                    self?.handleX32M32Devices(devices)
                }
        }
        if quCancellable == nil {
            quCancellable = quService.$devices
                .receive(on: DispatchQueue.main)
                .sink { [weak self] devices in
                    self?.handleQuDevices(devices)
                }
        }
        if dLiveCancellable == nil {
            dLiveCancellable = dLiveService.$devices
                .receive(on: DispatchQueue.main)
                .sink { [weak self] devices in
                    self?.handleDLiveDevices(devices)
                }
        }
        if quSweepCancellable == nil {
            quSweepCancellable = quService.$isSweeping
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.consoleSweepChanged()
                }
        }
        if dLiveSweepCancellable == nil {
            dLiveSweepCancellable = dLiveService.$isSweeping
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.startQuSweepIfReady()
                    self?.consoleSweepChanged()
                }
        }
        if yamahaCancellable == nil {
            yamahaCancellable = yamahaService.$devices
                .receive(on: DispatchQueue.main)
                .sink { [weak self] devices in
                    self?.handleYamahaDevices(devices)
                }
        }
        if yamahaSweepCancellable == nil {
            yamahaSweepCancellable = yamahaService.$isSweeping
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.consoleSweepChanged()
                }
        }
        if wingCancellable == nil {
            wingCancellable = wingService.$devices
                .receive(on: DispatchQueue.main)
                .sink { [weak self] devices in
                    self?.handleWingDevices(devices)
                }
        }
        if klangCancellable == nil {
            klangCancellable = klangService.$devices
                .receive(on: DispatchQueue.main)
                .sink { [weak self] devices in
                    self?.handleKLANGDevices(devices)
                }
        }
        #if DEBUG
        shureSLPService.debugLoggingEnabled = debugLoggingEnabled
        x32M32Service.debugLoggingEnabled = debugLoggingEnabled
        dLiveService.debugLoggingEnabled = debugLoggingEnabled
        quService.debugLoggingEnabled = debugLoggingEnabled
        yamahaService.debugLoggingEnabled = debugLoggingEnabled
        wingService.debugLoggingEnabled = debugLoggingEnabled
        klangService.debugLoggingEnabled = debugLoggingEnabled
        #endif
        quService.preferredTargetIP = nil
        shureSLPService.autoStopOnIdle = false
        RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
            "scan started mode=external_devices",
            key: "network_scan_started",
            minInterval: 15
        )
        x32M32Service.startScan()
        dLiveService.startScan()
        quSweepPending = true
        if Self.isYamahaScanEnabled {
            yamahaService.startScan()
        }
        wingService.startScan()
        klangService.startScan()

        recordShureDiscoveryTrace("scan_start source=slp")
        if !shureSLPService.start() {
            let reason = shureSLPService.lastStartFailure ?? "the Shure discovery listener didn't start"
            shureListenerProblem = "Shure devices can't be found: \(reason)."
            RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
                "scan shure_slp_unavailable reason=\(reason)",
                key: "network_scan_shure_slp_unavailable",
                minInterval: 300,
                level: "warning"
            )
        }

        for entry in serviceEntries {
            let parameters = entry.type.hasSuffix("._udp") ? NWParameters.udp : NWParameters.tcp
            let descriptor = NWBrowser.Descriptor.bonjour(type: entry.type, domain: nil)
            let browser = NWBrowser(for: descriptor, using: parameters)

            browser.browseResultsChangedHandler = { results, _ in
                Task { @MainActor [weak self] in
                    self?.handleBrowseResults(results, entry: entry)
                }
            }

            browser.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .failed(let error) = state {
                    Task { @MainActor in
                        let message = String(describing: error)
                        if message.contains("NoAuth") {
                            self.statusText = "Local Network permission is required to scan. Enable Relay in System Settings › Privacy & Security › Local Network."
                            RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
                                "scan blocked local_network_permission entry=\(entry.type)",
                                key: "network_scan_local_permission",
                                minInterval: 600,
                                level: "warning"
                            )
                        } else {
                            self.statusText = "Scan error: \(error.localizedDescription)"
                            RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
                                "scan browser_failed entry=\(entry.type) error=\(error.localizedDescription)",
                                key: "network_scan_browser_failed_\(entry.type)",
                                minInterval: 300,
                                level: "warning"
                            )
                        }
                    }
                }
            }

            browsers.append(browser)
            browser.start(queue: queue)
        }

    }

    func stopScan() {
        scanIdleTimeoutWorkItem?.cancel()
        scanIdleTimeoutWorkItem = nil
        idleTimeoutElapsedDuringSweep = false

        for browser in browsers {
            browser.cancel()
        }
        browsers.removeAll()
        for connection in resolveConnections.values {
            connection.cancel()
        }
        resolveConnections.removeAll()
        // Name queries already queued keep running so rows found just before Stop still get
        // their names; the next scan clears them.
        if shureSLPService.isRunning {
            shureSLPService.stop()
        }
        x32M32Service.stopScan()
        quSweepPending = false
        dLiveService.stopScan()
        quService.stopScan()
        yamahaService.stopScan()
        wingService.stopScan()
        klangService.stopScan()
        isScanning = false
        statusText = results.isEmpty ? "No devices discovered" : "Scan complete"
        logScanSummary()
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>, entry: ServiceEntry) {
        #if DEBUG
        if debugLoggingEnabled, !results.isEmpty {
            print("[ExternalDeviceDiscovery] browse results type=\(entry.type) count=\(results.count)")
        }
        #endif
        for result in results {
            resolve(result: result, entry: entry)
        }
    }

    private func resolve(result: NWBrowser.Result, entry: ServiceEntry) {
        switch result.endpoint {
        case .hostPort(let host, let port):
            addResult(
                name: host.debugDescription,
                host: host,
                port: port,
                entry: entry
            )
        case .service(let name, let type, let domain, _):
            let serviceKey = "\(name)|\(type)|\(domain)|\(entry.type)"
            if let last = resolvedServiceKeys[serviceKey],
               Date().timeIntervalSince(last) < resolveCooldownSeconds {
                return
            }
            let endpoint = NWEndpoint.service(name: name, type: type, domain: domain, interface: nil)
            let parameters = entry.type.hasSuffix("._udp") ? NWParameters.udp : NWParameters.tcp
            // Mark it now so a burst of browse updates doesn't start several lookups at once.
            resolvedServiceKeys[serviceKey] = Date()
            let connection = NWConnection(to: endpoint, using: parameters)
            let connectionID = ObjectIdentifier(connection)
            resolveConnections[connectionID] = connection
            connection.stateUpdateHandler = { [weak self] state in
                let owner = self
                switch state {
                case .ready:
                    if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint {
                        Task { @MainActor in
                            owner?.addResult(name: name, host: host, port: port, entry: entry)
                        }
                    }
                    connection.cancel()
                case .failed:
                    connection.cancel()
                case .cancelled:
                    Task { @MainActor in
                        owner?.resolveConnections.removeValue(forKey: connectionID)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            // A service that never resolves would otherwise keep its connection open forever.
            queue.asyncAfter(deadline: .now() + resolveTimeoutSeconds) {
                connection.cancel()
            }
        default:
            break
        }
    }

    private func addResult(name: String, host: NWEndpoint.Host, port: NWEndpoint.Port, entry: ServiceEntry) {
        let hostString = host.debugDescription
        let displayHost = Self.displayHost(from: hostString)
        let storedHost = Self.storedHost(from: hostString)
        let portValue = UInt16(port.rawValue)
        let key = "\(entry.kind.rawValue)|\(storedHost)|\(portValue)"
        let isNew = !seenKeys.contains(key)
        if isNew {
            seenKeys.insert(key)
        }

        #if DEBUG
        if debugLoggingEnabled {
            print("[ExternalDeviceDiscovery] found type=\(entry.type) kind=\(entry.kind.rawValue) name=\(name) host=\(hostString) port=\(portValue) provisional=\(entry.isProvisional)")
        }
        #endif
        Task { @MainActor in
            if entry.kind == .sennheiserWireless {
                guard !unsupportedSennheiserHosts.contains(storedHost) else { return }
                // A device that announces both _ssc._udp and _ssc._tcp gets one row. Relay
                // reads SSC over UDP, so the UDP announcement wins.
                if let existing = results.firstIndex(where: {
                    $0.kind == .sennheiserWireless && $0.storedHost == storedHost
                }) {
                    let existingIsUDP = results[existing].serviceType == Self.sscUDPType
                    if existingIsUDP && entry.type != Self.sscUDPType { return }
                    if !existingIsUDP && entry.type == Self.sscUDPType {
                        results.remove(at: existing)
                    }
                }
            }
            let result = ExternalDeviceDiscoveryResult(
                    kind: entry.kind,
                    name: name,
                    model: nil,
                    consoleModelIdentifier: nil,
                    consoleSubmodelIdentifier: nil,
                    host: hostString,
                    displayHost: displayHost,
                    storedHost: storedHost,
                    port: portValue,
                    serviceType: entry.type,
                    isProvisional: entry.isProvisional,
                    shureCID: nil,
                    shureUacn: nil,
                    shureFctn: nil,
                    shureSdtHost: nil,
                    shureSdtPort: nil,
                    shureDdlURL: nil
                )
            // Browse updates repeat every result; replace the row rather than adding it again.
            if let idx = results.firstIndex(where: {
                $0.kind == entry.kind && $0.storedHost == storedHost && $0.port == portValue
            }) {
                results[idx] = result
            } else {
                results.append(result)
            }
            results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if isNew {
                scheduleIdleTimeout()
            }
            if entry.kind == .sennheiserWireless {
                querySennheiserIdentity(host: storedHost, port: portValue)
            }
        }
    }

    private func querySennheiserIdentity(host: String, port: UInt16) {
        guard SennheiserScanIdentity.isSSCv1(port: port),
              sennheiserQueriedHosts.insert(host).inserted else { return }
        let generation = scanGeneration
        Task { [weak self] in
            let info = await SennheiserScanIdentity.query(host: host, port: port)
            guard let self, let info, generation == self.scanGeneration else { return }
            if SennheiserScanIdentity.isUnsupportedProduct(info.product) {
                self.unsupportedSennheiserHosts.insert(host)
                self.results.removeAll { $0.kind == .sennheiserWireless && $0.storedHost == host }
                return
            }
            self.sennheiserIdentities[host] = info
        }
    }

    /// The model a scanned Sennheiser device should be saved with, when it can be told.
    func sennheiserModel(for result: ExternalDeviceDiscoveryResult) -> SennheiserNetworkModel? {
        guard result.kind == .sennheiserWireless else { return nil }
        return SennheiserScanIdentity.model(
            serviceName: result.name,
            port: result.port,
            product: sennheiserIdentities[result.storedHost]?.product
        )
    }

    private func handleShureSLPDevices(_ devices: [ShureSLPDiscoveredDevice]) {
        #if DEBUG
        if debugLoggingEnabled, !devices.isEmpty {
            print("[ExternalDeviceDiscovery] SLP devices count=\(devices.count)")
        }
        #endif
        for device in devices {
            guard isLikelyShureSLPDevice(device) else {
                #if DEBUG
                if debugLoggingEnabled {
                    print("[ExternalDeviceDiscovery] ignoring non-Shure SLP device host=\(device.ipAddress) name=\(device.name ?? "nil") model=\(device.model ?? "nil")")
                }
                #endif
                continue
            }
            let slpName = device.name ?? device.model ?? "Shure Device"
            addShureSLPResult(
                name: slpName,
                model: device.model,
                ipAddress: device.ipAddress,
                cid: device.cid,
                sdtHost: device.sdtHost,
                sdtPort: device.sdtPort,
                ddlURL: device.ddlURL,
                uacn: device.name,
                fctn: device.model
            )
        }
    }

    private func isLikelyShureSLPDevice(_ device: ShureSLPDiscoveredDevice) -> Bool {
        if device.cid != nil || device.sdtHost != nil || device.sdtPort != nil || device.ddlURL != nil {
            return true
        }

        if ShureNetworkModel.mostSpecific(from: [device.model, device.name, device.ddlURL]) != nil {
            return true
        }

        let haystacks = [
            device.model,
            device.name,
            device.ddlURL,
            device.attributes["device-description"],
            device.attributes["manufacturer"],
            device.attributes["vendor"]
        ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.uppercased() }

        let shureKeywords = [
            "SHURE", "AXIENT", "ULX-D", "ULXD", "QLX-D", "QLXD", "SLX-D", "SLXD",
            "PSM", "P10T", "AD4", "ANX4", "ADTD", "ADTQ"
        ]
        if haystacks.contains(where: { text in
            shureKeywords.contains { text.contains($0) }
        }) {
            return true
        }

        return device.attributes.keys.contains { key in
            let lower = key.lowercased()
            return lower.hasPrefix("acn-") || lower.hasPrefix("csl-esta.")
        }
    }

    private func handleX32M32Devices(_ devices: [X32M32DiscoveredConsole]) {
        #if DEBUG
        if debugLoggingEnabled, !devices.isEmpty {
            print("[ExternalDeviceDiscovery] X32/M32 devices count=\(devices.count)")
        }
        #endif
        for device in devices {
            addX32M32Result(
                name: device.name,
                model: device.model,
                ipAddress: device.ipAddress,
                consoleModelIdentifier: device.consoleModelIdentifier
            )
        }
    }

    private func handleWingDevices(_ devices: [WingDiscoveredConsole]) {
        #if DEBUG
        if debugLoggingEnabled, !devices.isEmpty {
            print("[ExternalDeviceDiscovery] WING devices count=\(devices.count)")
        }
        #endif
        for device in devices {
            addWingResult(name: device.name, model: device.model, ipAddress: device.ipAddress)
        }
    }

    /// KLANG processors, one row each. The list arrives whole each time and a processor can
    /// move to a better address mid-scan (169.254 → its LAN address), so rows that are no
    /// longer in it are dropped.
    private func handleKLANGDevices(_ devices: [KLANGDiscoveredProcessor]) {
        guard isScanning else { return }
        let rows = devices.map(Self.klangResult(for:))
        let hosts = Set(rows.map(\.storedHost))
        results.removeAll { $0.kind == .klangProcessor && !hosts.contains($0.storedHost) }
        var listedNew = false
        for row in rows {
            let key = "\(ExternalDeviceKind.klangProcessor.rawValue)|\(row.storedHost)"
            if seenKeys.insert(key).inserted { listedNew = true }
            if let idx = results.firstIndex(where: { $0.kind == .klangProcessor && $0.storedHost == row.storedHost }) {
                let existing = results[idx]
                if existing.name != row.name || existing.model != row.model {
                    results[idx] = row
                }
            } else {
                print("[ExternalDeviceScan] add name=\(row.name) kind=klangProcessor host=\(row.host) port=\(row.port) source=klang")
                results.append(row)
            }
        }
        results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if listedNew {
            scheduleIdleTimeout()
        }
    }

    static func klangResult(for processor: KLANGDiscoveredProcessor) -> ExternalDeviceDiscoveryResult {
        ExternalDeviceDiscoveryResult(
            kind: .klangProcessor,
            name: processor.displayName,
            model: processor.modelDescription,
            consoleModelIdentifier: nil,
            consoleSubmodelIdentifier: nil,
            host: processor.ipAddress,
            displayHost: processor.ipAddress,
            storedHost: processor.ipAddress,
            port: KLANGProtocol.processorPort,
            serviceType: "osc-udp-9110",
            isProvisional: false,
            shureCID: nil,
            shureUacn: nil,
            shureFctn: nil,
            shureSdtHost: nil,
            shureSdtPort: nil,
            shureDdlURL: nil
        )
    }

    private func handleQuDevices(_ devices: [QuDiscoveredConsole]) {
        #if DEBUG
        if debugLoggingEnabled, !devices.isEmpty {
            print("[ExternalDeviceDiscovery] Qu devices count=\(devices.count)")
        }
        #endif
        for device in devices {
            addQuResult(
                name: device.name,
                model: device.model,
                ipAddress: device.ipAddress,
                consoleModelIdentifier: device.consoleModelIdentifier
            )
        }
    }

    private func handleDLiveDevices(_ devices: [DLiveDiscoveredConsole]) {
        #if DEBUG
        if debugLoggingEnabled, !devices.isEmpty {
            print("[ExternalDeviceDiscovery] dLive devices count=\(devices.count)")
        }
        #endif
        for device in devices {
            addDLiveResult(
                name: device.name,
                model: device.model,
                ipAddress: device.ipAddress,
                port: device.port,
                consoleModelIdentifier: device.consoleModelIdentifier,
                consoleSubmodelIdentifier: device.consoleSubmodelIdentifier,
                consoleBaseMidiChannel: device.baseMidiChannel
            )
        }
    }

    /// Yamaha consoles are only looked for when this build can add one.
    static var isYamahaScanEnabled: Bool {
        !Set(AudioConsoleModel.selectionCases).isDisjoint(with: [.yamahaDm7, .yamahaRivage, .yamahaClQl])
    }

    static func consoleModel(for family: YamahaScanIdentity.Family) -> AudioConsoleModel {
        switch family {
        case .dm7: return .yamahaDm7
        case .rivage: return .yamahaRivage
        case .clql: return .yamahaClQl
        }
    }

    private func handleYamahaDevices(_ devices: [YamahaDiscoveredConsole]) {
        #if DEBUG
        if debugLoggingEnabled, !devices.isEmpty {
            print("[ExternalDeviceDiscovery] Yamaha devices count=\(devices.count)")
        }
        #endif
        for device in devices {
            let model = Self.consoleModel(for: device.identity.family)
            addDLiveResult(
                name: device.identity.displayName,
                model: "Yamaha \(device.identity.productName)",
                ipAddress: device.ipAddress,
                port: device.identity.port,
                consoleModelIdentifier: model.rawValue,
                consoleSubmodelIdentifier: nil
            )
        }
    }

    private func addShureSLPResult(
        name: String,
        model: String?,
        ipAddress: String,
        cid: UUID?,
        sdtHost: String?,
        sdtPort: UInt16?,
        ddlURL: String?,
        uacn: String?,
        fctn: String?
    ) {
        let displayHost = Self.displayHost(from: ipAddress)
        let storedHost = Self.storedHost(from: ipAddress)
        let portValue: UInt16 = 8427
        let key = "\(ExternalDeviceKind.shureWireless.rawValue)|\(storedHost)|\(portValue)"
        let alreadySeen = seenKeys.contains(key)
        if !alreadySeen { seenKeys.insert(key) }

        let existingIndex = results.firstIndex {
            $0.kind == .shureWireless && $0.storedHost == storedHost && $0.port == portValue
        }
        if let idx = existingIndex {
            let existing = results[idx]
            let isSame = existing.name == name
                && existing.model == model
                && existing.host == ipAddress
                && existing.port == portValue
                && existing.shureCID == cid
                && existing.shureUacn == uacn
                && existing.shureFctn == fctn
                && existing.shureSdtHost == sdtHost
                && existing.shureSdtPort == sdtPort
                && existing.shureDdlURL == ddlURL
            if isSame {
                return
            }
        }
        let shouldLog = !alreadySeen || existingIndex != nil

        #if DEBUG
        if debugLoggingEnabled {
            print("[ExternalDeviceDiscovery] found type=slp-udp-8427 kind=\(ExternalDeviceKind.shureWireless.rawValue) name=\(name) host=\(ipAddress) port=\(portValue) provisional=false")
        }
        #endif
        if shouldLog {
            print("[ExternalDeviceScan] add name=\(name) kind=shureWireless host=\(ipAddress) port=\(portValue) source=slp")
            recordShureDiscoveryTrace(
                "result name=\(name) host=\(storedHost) port=\(portValue) source=slp model=\(model ?? "unknown")",
                model: model
            )
        }

        let result = ExternalDeviceDiscoveryResult(
            kind: .shureWireless,
            name: name,
            model: model,
            consoleModelIdentifier: nil,
            consoleSubmodelIdentifier: nil,
            host: ipAddress,
            displayHost: displayHost,
            storedHost: storedHost,
            port: portValue,
            serviceType: "slp-udp-8427",
            isProvisional: false,
            shureCID: cid,
            shureUacn: uacn,
            shureFctn: fctn,
            shureSdtHost: sdtHost,
            shureSdtPort: sdtPort,
            shureDdlURL: ddlURL
        )

        Task { @MainActor in
            if let idx = results.firstIndex(where: { $0.kind == .shureWireless && $0.storedHost == storedHost && $0.port == portValue }) {
                results[idx] = result
            } else if !alreadySeen {
                results.append(result)
            }
            results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if !alreadySeen {
                scheduleIdleTimeout()
            }
            queueShureNameQuery(host: storedHost)
        }
    }

    private func queueShureNameQuery(host: String) {
        guard shureNameQueryHosts.insert(host).inserted else { return }
        pendingShureNameHosts.append(host)
        pumpShureNameQueries()
    }

    private func pumpShureNameQueries() {
        while activeShureNameQueries < maxConcurrentShureNameQueries, !pendingShureNameHosts.isEmpty {
            let host = pendingShureNameHosts.removeFirst()
            let generation = scanGeneration
            activeShureNameQueries += 1
            Task { [weak self] in
                let name = await ShureScanIdentity.queryName(host: host)
                guard let self else { return }
                self.activeShureNameQueries -= 1
                if let name, generation == self.scanGeneration {
                    self.shureDeviceNames[host] = name
                    self.recordShureDiscoveryTrace("name host=\(host) name=\(name)")
                }
                self.pumpShureNameQueries()
            }
        }
    }

    private func addX32M32Result(
        name: String,
        model: String?,
        ipAddress: String,
        consoleModelIdentifier: String?
    ) {
        let displayHost = Self.displayHost(from: ipAddress)
        let storedHost = Self.storedHost(from: ipAddress)
        let portValue: UInt16 = 10023
        let key = "\(ExternalDeviceKind.audioConsole.rawValue)|\(displayHost)"
        let alreadySeen = seenKeys.contains(key)
        if !alreadySeen { seenKeys.insert(key) }

        #if DEBUG
        if debugLoggingEnabled {
            print("[ExternalDeviceDiscovery] found type=osc-udp-10023 kind=\(ExternalDeviceKind.audioConsole.rawValue) name=\(name) host=\(ipAddress) port=\(portValue) provisional=false")
        }
        #endif

        let result = ExternalDeviceDiscoveryResult(
            kind: .audioConsole,
            name: name,
            model: model,
            consoleModelIdentifier: consoleModelIdentifier,
            consoleSubmodelIdentifier: nil,
            host: ipAddress,
            displayHost: displayHost,
            storedHost: storedHost,
            port: portValue,
            serviceType: "osc-udp-10023",
            isProvisional: false,
            shureCID: nil,
            shureUacn: nil,
            shureFctn: nil,
            shureSdtHost: nil,
            shureSdtPort: nil,
            shureDdlURL: nil
        )

        Task { @MainActor in
            if let idx = results.firstIndex(where: { $0.kind == .audioConsole && $0.displayHost == displayHost }) {
                results[idx] = result
            } else if !alreadySeen {
                results.append(result)
            }
            results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if !alreadySeen {
                scheduleIdleTimeout()
            }
        }
    }

    private func addWingResult(name: String, model: String?, ipAddress: String) {
        let displayHost = Self.displayHost(from: ipAddress)
        let storedHost = Self.storedHost(from: ipAddress)
        let portValue: UInt16 = 2223
        let key = "\(ExternalDeviceKind.audioConsole.rawValue)|\(displayHost)"
        let alreadySeen = seenKeys.contains(key)
        if !alreadySeen { seenKeys.insert(key) }

        #if DEBUG
        if debugLoggingEnabled {
            print("[ExternalDeviceDiscovery] found type=osc-udp-2223 kind=\(ExternalDeviceKind.audioConsole.rawValue) name=\(name) host=\(ipAddress) port=\(portValue) provisional=false")
        }
        #endif

        let result = ExternalDeviceDiscoveryResult(
            kind: .audioConsole,
            name: name,
            model: model,
            consoleModelIdentifier: AudioConsoleModel.behringerWing.rawValue,
            consoleSubmodelIdentifier: nil,
            host: ipAddress,
            displayHost: displayHost,
            storedHost: storedHost,
            port: portValue,
            serviceType: "osc-udp-2223",
            isProvisional: false,
            shureCID: nil,
            shureUacn: nil,
            shureFctn: nil,
            shureSdtHost: nil,
            shureSdtPort: nil,
            shureDdlURL: nil
        )

        Task { @MainActor in
            if let idx = results.firstIndex(where: { $0.kind == .audioConsole && $0.displayHost == displayHost }) {
                results[idx] = result
            } else if !alreadySeen {
                results.append(result)
            }
            results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if !alreadySeen {
                scheduleIdleTimeout()
            }
        }
    }

    private func addQuResult(
        name: String,
        model: String?,
        ipAddress: String,
        consoleModelIdentifier: String?
    ) {
        let displayHost = Self.displayHost(from: ipAddress)
        let storedHost = Self.storedHost(from: ipAddress)
        let portValue: UInt16 = 51325
        let key = "\(ExternalDeviceKind.audioConsole.rawValue)|\(displayHost)"
        let alreadySeen = seenKeys.contains(key)
        if !alreadySeen { seenKeys.insert(key) }

        #if DEBUG
        if debugLoggingEnabled {
            print("[ExternalDeviceDiscovery] found type=tcp-51325 kind=\(ExternalDeviceKind.audioConsole.rawValue) name=\(name) host=\(ipAddress) port=\(portValue) provisional=false")
        }
        #endif

        let result = ExternalDeviceDiscoveryResult(
            kind: .audioConsole,
            name: name,
            model: model,
            consoleModelIdentifier: consoleModelIdentifier,
            consoleSubmodelIdentifier: nil,
            host: ipAddress,
            displayHost: displayHost,
            storedHost: storedHost,
            port: portValue,
            serviceType: "tcp-51325",
            isProvisional: false,
            shureCID: nil,
            shureUacn: nil,
            shureFctn: nil,
            shureSdtHost: nil,
            shureSdtPort: nil,
            shureDdlURL: nil
        )

        Task { @MainActor in
            if let idx = results.firstIndex(where: { $0.kind == .audioConsole && $0.displayHost == displayHost }) {
                let existing = results[idx]
                if shouldReplaceQuScanResult(existing: existing, replacement: result) {
                    results[idx] = result
                }
            } else if !alreadySeen {
                results.append(result)
            }
            results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if !alreadySeen {
                scheduleIdleTimeout()
            }
        }
    }

    private func shouldReplaceQuScanResult(existing: ExternalDeviceDiscoveryResult,
                                           replacement: ExternalDeviceDiscoveryResult) -> Bool {
        guard existing.kind == .audioConsole, replacement.kind == .audioConsole else { return true }

        if existing.consoleModelIdentifier == AudioConsoleModel.allenHeathDlive.rawValue
            || existing.consoleModelIdentifier == AudioConsoleModel.allenHeathAvantis.rawValue
            || existing.consoleModelIdentifier == AudioConsoleModel.allenHeathSq.rawValue {
            return false
        }

        if existing.consoleModelIdentifier == AudioConsoleModel.allenHeathQu.rawValue {
            if existing.model != nil, replacement.model == nil {
                return false
            }
        }

        return true
    }

    private func addDLiveResult(
        name: String,
        model: String?,
        ipAddress: String,
        port: UInt16,
        consoleModelIdentifier: String?,
        consoleSubmodelIdentifier: String?,
        consoleBaseMidiChannel: UInt8? = nil
    ) {
        let displayHost = Self.displayHost(from: ipAddress)
        let storedHost = Self.storedHost(from: ipAddress)
        let key = "\(ExternalDeviceKind.audioConsole.rawValue)|\(displayHost)"
        let alreadySeen = seenKeys.contains(key)
        if !alreadySeen { seenKeys.insert(key) }

        #if DEBUG
        if debugLoggingEnabled {
            print("[ExternalDeviceDiscovery] found type=tcp-\(port) kind=\(ExternalDeviceKind.audioConsole.rawValue) name=\(name) host=\(ipAddress) port=\(port) provisional=false")
        }
        #endif

        let result = ExternalDeviceDiscoveryResult(
            kind: .audioConsole,
            name: name,
            model: model,
            consoleModelIdentifier: consoleModelIdentifier,
            consoleSubmodelIdentifier: consoleSubmodelIdentifier,
            host: ipAddress,
            displayHost: displayHost,
            storedHost: storedHost,
            port: port,
            serviceType: "tcp-\(port)",
            isProvisional: false,
            shureCID: nil,
            shureUacn: nil,
            shureFctn: nil,
            shureSdtHost: nil,
            shureSdtPort: nil,
            shureDdlURL: nil,
            consoleBaseMidiChannel: consoleBaseMidiChannel
        )

        Task { @MainActor in
            if let idx = results.firstIndex(where: { $0.kind == .audioConsole && $0.displayHost == displayHost }) {
                let existing = results[idx]
                if shouldReplaceDLiveScanResult(existing: existing, replacement: result) {
                    results[idx] = result
                }
            } else if !alreadySeen {
                results.append(result)
            }
            results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if !alreadySeen {
                scheduleIdleTimeout()
            }
        }
    }

    private func shouldReplaceDLiveScanResult(existing: ExternalDeviceDiscoveryResult,
                                              replacement: ExternalDeviceDiscoveryResult) -> Bool {
        guard existing.kind == .audioConsole, replacement.kind == .audioConsole else { return true }
        guard existing.consoleModelIdentifier == AudioConsoleModel.allenHeathDlive.rawValue,
              replacement.consoleModelIdentifier == AudioConsoleModel.allenHeathDlive.rawValue else {
            return true
        }

        let preferredPort: UInt16 = 51325
        if existing.port != preferredPort, replacement.port == preferredPort {
            return true
        }
        if existing.port == preferredPort, replacement.port != preferredPort {
            return false
        }

        let existingName = existing.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacementName = replacement.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isLowValueDLiveScanName(replacementName), isLowValueDLiveScanName(existingName) {
            return true
        }
        return false
    }

    private func isLowValueDLiveScanName(_ name: String) -> Bool {
        guard !name.isEmpty else { return true }
        if name.count < 3 { return true }
        return name.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
    }

    private func scheduleIdleTimeout() {
        scanIdleTimeoutWorkItem?.cancel()
        idleTimeoutElapsedDuringSweep = false
        let workItem = DispatchWorkItem { [weak self] in
            self?.idleTimeoutElapsed()
        }
        scanIdleTimeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + scanIdleTimeoutSeconds, execute: workItem)
    }

    private var isConsoleSweepRunning: Bool {
        quSweepPending || quService.isSweeping || dLiveService.isSweeping || yamahaService.isSweeping
    }

    /// Starts the legacy Qu sweep once the dLive sweep has finished, leaving out the hosts
    /// it already identified.
    private func startQuSweepIfReady() {
        guard isScanning, quSweepPending, !dLiveService.isSweeping else { return }
        quSweepPending = false
        quService.skippedHosts = Set(dLiveService.devices.map(\.ipAddress))
        quService.startScan()
    }

    private func idleTimeoutElapsed() {
        guard isScanning else { return }
        if isConsoleSweepRunning {
            // Nothing new for the whole idle period; stop once the sweep has covered every host.
            idleTimeoutElapsedDuringSweep = true
            return
        }
        stopScan()
    }

    private func consoleSweepChanged() {
        guard isScanning, !isConsoleSweepRunning, idleTimeoutElapsedDuringSweep else { return }
        stopScan()
    }

    private static func displayHost(from host: String) -> String {
        if let percentIndex = host.firstIndex(of: "%") {
            return String(host[..<percentIndex])
        }
        return host
    }

    private static func storedHost(from host: String) -> String {
        let trimmed = displayHost(from: host)
        // Keep IPv6 link-local scope if needed; strip for IPv4 or global IPv6.
        if host.contains("%"), host.lowercased().hasPrefix("fe80:") {
            return host
        }
        return trimmed
    }

    private func logScanSummary() {
        let duration = scanStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        let groupedByService = Dictionary(grouping: results, by: \.serviceType)
        let serviceSummary = groupedByService
            .map { key, values in "\(key)=\(values.count)" }
            .sorted()
            .joined(separator: ", ")
        let deviceKindSummary = Dictionary(grouping: results, by: \.kind)
            .map { key, values in "\(key.rawValue)=\(values.count)" }
            .sorted()
            .joined(separator: ", ")
        let shureMode = shureListenerProblem == nil ? "slp" : "unavailable"

        RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
            "scan finished duration=\(String(format: "%.1f", duration))s results=\(results.count) kinds=[\(deviceKindSummary.isEmpty ? "none" : deviceKindSummary)] services=[\(serviceSummary.isEmpty ? "none" : serviceSummary)] shure_mode=\(shureMode)",
            key: "network_scan_summary",
            minInterval: 10
        )
        scanStartedAt = nil
    }
}

/// Tells Allen & Heath consoles apart from their replies on the MIDI-over-TCP port (51325).
///
/// dLive and Avantis share one SysEx header and channel-name request; they differ in input
/// count (dLive 128, Avantis 96), so asking for Input 97's name answers only on a dLive.
/// SQ ignores that SysEx and is read with an NRPN "get" instead (SQ MIDI Protocol, 3.7).
/// A Qu-5/6/7 answers the same get, so a second get of Input 48's mute tells them apart:
/// an SQ has 48 inputs and answers it, a Qu-5/6/7 has no such channel and stays silent.
nonisolated enum AllenHeathScanIdentity {
    enum Console: Equatable {
        /// `reportedName` is the name the console gave for Input 97, when it gave one.
        case dLive(reportedName: String?)
        case avantis
        case sq
        /// Qu-5, Qu-6 or Qu-7 (the SQ-style Qu protocol, not the legacy Qu-16/24/32 SysEx).
        case qu
    }

    struct NameReply: Equatable {
        let channelNote: UInt8
        let name: String
        /// The base MIDI channel N (0-11) the reply came on: `header, 0N, 02, CH, name, F7`.
        var baseChannel: UInt8 = 0
    }

    static let controlPort: UInt16 = 51325
    static let sysExHeader: [UInt8] = [0xF0, 0x00, 0x00, 0x1A, 0x50, 0x10, 0x01, 0x00]
    static let input97Note: UInt8 = 0x60
    static let input1Note: UInt8 = 0x00
    /// NRPN parameter LSB of Input 48's mute (MSB 00). Only an SQ has that input.
    static let input48MuteLSB: UInt8 = 0x2F

    /// Name requests for Input 97 on every possible base MIDI channel (0–11), then the same
    /// for Input 1. The Input 97 requests go first, so a dLive answers them first.
    static func dLiveFamilyProbe() -> Data {
        var bytes: [UInt8] = []
        for note in [input97Note, input1Note] {
            for baseChannel: UInt8 in 0...11 {
                bytes += sysExHeader + [baseChannel, 0x01, note, 0xF7]
            }
        }
        return Data(bytes)
    }

    /// A read-only "get" of Input 1's mute on each of the 16 MIDI channels. The final `7F` is
    /// what makes it a get; `00` in that place would toggle the mute.
    static let sqGetProbe: Data = {
        var bytes: [UInt8] = []
        for channel: UInt8 in 0...15 {
            let status = 0xB0 | channel
            bytes += [status, 0x63, 0x00, status, 0x62, 0x00, status, 0x60, 0x7F]
        }
        return Data(bytes)
    }()

    /// A read-only get of one mute parameter on one MIDI channel (0-15).
    static func muteGet(channel: UInt8, lsb: UInt8) -> Data {
        let status = 0xB0 | (channel & 0x0F)
        return Data([status, 0x63, 0x00, status, 0x62, lsb, status, 0x60, 0x7F])
    }

    /// The get that tells an SQ from a Qu-5/6/7, sent on the channel that answered `sqGetProbe`.
    static func input48Probe(channel: UInt8) -> Data {
        muteGet(channel: channel, lsb: input48MuteLSB)
    }

    /// Channel-name replies (`header, 0N, 02, CH, name…, F7`) found in `data`.
    static func nameReplies(in data: Data) -> [NameReply] {
        sysExMessages(in: data).compactMap { message in
            guard message.count >= 12,
                  message.starts(with: sysExHeader),
                  (0x00...0x0B).contains(message[8]),
                  message[9] == 0x02 else { return nil }
            let nameBytes = message[11..<(message.count - 1)]
            let name = String(bytes: nameBytes, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return NameReply(channelNote: message[10], name: name, baseChannel: message[8])
        }
    }

    /// What the replies so far say the console is, or nil while that isn't settled.
    /// - Parameters:
    ///   - isControlPort: the reply came on 51325 (a dLive Surface answers on 51328 instead).
    ///   - avantisGraceElapsed: an Input 1 reply has waited long enough for an Input 97 reply.
    ///   - sqProbeSent: the SQ get went out, so an NRPN reply to it counts.
    ///   - input48WaitElapsed: `input48Probe` went out and has waited long enough for an answer.
    static func classify(_ data: Data,
                         isControlPort: Bool,
                         avantisGraceElapsed: Bool,
                         sqProbeSent: Bool,
                         input48WaitElapsed: Bool = false) -> Console? {
        let replies = nameReplies(in: data)
        if let input97 = replies.first(where: { $0.channelNote == input97Note }) {
            return .dLive(reportedName: input97.name)
        }
        if replies.contains(where: { $0.channelNote == input1Note }) {
            if !isControlPort { return .dLive(reportedName: nil) }
            return avantisGraceElapsed ? .avantis : nil
        }
        if sqProbeSent, isControlPort, containsSQGetReply(data) {
            if muteReplyChannel(data, lsb: input48MuteLSB) != nil { return .sq }
            return input48WaitElapsed ? .qu : nil
        }
        return nil
    }

    /// The base MIDI channel (0-15) the console answered on, so it can be saved with the
    /// device instead of falling back to a default. dLive and Avantis: the `0N` byte of the
    /// name reply. SQ and Qu-5/6/7: the channel of the NRPN answer to `sqGetProbe`.
    static func baseMidiChannel(in data: Data, console: Console) -> UInt8? {
        switch console {
        case .dLive:
            let replies = nameReplies(in: data)
            return (replies.first(where: { $0.channelNote == input97Note }) ?? replies.first)?.baseChannel
        case .avantis:
            return nameReplies(in: data).first(where: { $0.channelNote == input1Note })?.baseChannel
        case .sq, .qu:
            return sqGetReplyChannel(data)
        }
    }

    /// True when `data` holds an NRPN value for parameter 00/00 (Input 1 mute), the SQ's
    /// answer to `sqGetProbe`. Handles running status and skips SysEx.
    static func containsSQGetReply(_ data: Data) -> Bool {
        sqGetReplyChannel(data) != nil
    }

    /// The MIDI channel (0-15) of the SQ's answer to `sqGetProbe`, if `data` holds one.
    static func sqGetReplyChannel(_ data: Data) -> UInt8? {
        muteReplyChannel(data, lsb: 0x00)
    }

    /// The MIDI channel (0-15) of an NRPN value for mute parameter 00/`lsb` in `data`, if
    /// there is one. Handles running status and skips SysEx and real-time bytes.
    static func muteReplyChannel(_ data: Data, lsb: UInt8) -> UInt8? {
        var status: UInt8?
        var dataBytes: [UInt8] = []
        var inSysEx = false
        var selected: [UInt8: (msb: UInt8, lsb: UInt8?)] = [:]

        for byte in data {
            if inSysEx {
                if byte == 0xF7 { inSysEx = false }
                continue
            }
            if byte >= 0xF8 { continue }               // real-time bytes can appear anywhere
            if byte == 0xF0 {
                inSysEx = true
                status = nil
                continue
            }
            if byte & 0x80 != 0 {
                status = byte < 0xF0 ? byte : nil
                dataBytes = []
                continue
            }
            guard let status else { continue }
            dataBytes.append(byte)
            let kind = status & 0xF0
            let length = (kind == 0xC0 || kind == 0xD0) ? 1 : 2
            guard dataBytes.count == length else { continue }
            defer { dataBytes = [] }
            guard kind == 0xB0 else { continue }

            let channel = status & 0x0F
            switch dataBytes[0] {
            case 0x63:
                selected[channel] = (msb: dataBytes[1], lsb: nil)
            case 0x62:
                if let msb = selected[channel]?.msb { selected[channel] = (msb: msb, lsb: dataBytes[1]) }
            case 0x06:
                if let parameter = selected[channel], parameter.msb == 0x00, parameter.lsb == lsb {
                    return channel
                }
            default:
                break
            }
        }
        return nil
    }

    /// The name to list a dLive under: what it reported, unless that's empty or a bare number.
    static func dLiveDisplayName(reported: String?, fallback: String) -> String {
        guard let reported, reported.count >= 3,
              !reported.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) else {
            return fallback
        }
        return reported
    }

    static func sysExMessages(in data: Data) -> [[UInt8]] {
        let bytes = [UInt8](data)
        var messages: [[UInt8]] = []
        var start: Int?
        for (index, byte) in bytes.enumerated() {
            if byte == 0xF0 {
                start = index
            } else if byte == 0xF7, let begin = start {
                messages.append(Array(bytes[begin...index]))
                start = nil
            }
        }
        return messages
    }
}

/// What one dLive-probe connection has heard so far, shared by its receive loop and timers.
private nonisolated final class AllenHeathProbeState: @unchecked Sendable {
    struct Fields {
        var buffer = Data()
        var settled = false
        var sqProbeSent = false
        var avantisGraceStarted = false
        var avantisGraceElapsed = false
        var input48ProbeSent = false
        var input48WaitElapsed = false
    }

    private let lock = NSLock()
    private var fields = Fields()

    func update<T>(_ body: (inout Fields) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&fields)
    }
}

struct DLiveDiscoveredConsole: Identifiable, Hashable {
    let id: UUID
    let ipAddress: String
    let name: String
    let model: String?
    let consoleModelIdentifier: String?
    let consoleSubmodelIdentifier: String?
    let port: UInt16
    /// The base MIDI channel (0-15) the console answered on, when the scan saw it.
    let baseMidiChannel: UInt8?

    init(ipAddress: String,
         name: String,
         model: String?,
         consoleModelIdentifier: String?,
         consoleSubmodelIdentifier: String?,
         port: UInt16,
         baseMidiChannel: UInt8? = nil) {
        self.id = UUID()
        self.ipAddress = ipAddress
        self.name = name
        self.model = model
        self.consoleModelIdentifier = consoleModelIdentifier
        self.consoleSubmodelIdentifier = consoleSubmodelIdentifier
        self.port = port
        self.baseMidiChannel = baseMidiChannel
    }
}

final class DLiveDiscoveryService: ObservableObject {
    @Published private(set) var devices: [DLiveDiscoveredConsole] = []
    @Published private(set) var isRunning: Bool = false
    /// True while the subnet sweep has probes outstanding.
    @Published private(set) var isSweeping: Bool = false
    var debugLoggingEnabled: Bool = false

    private struct ProbeEndpoint {
        let port: UInt16
        let name: String
        let submodel: String
    }

    private let probeEndpoints: [ProbeEndpoint] = [
        ProbeEndpoint(port: 51325, name: "dLive MixRack", submodel: "dlive_mixrack"),
        ProbeEndpoint(port: 51328, name: "dLive Surface", submodel: "dlive_surface")
    ]
    private let queue = DispatchQueue(label: "DLiveDiscovery.queue", qos: .utility, attributes: .concurrent)
    private let stateQueue = DispatchQueue(label: "DLiveDiscovery.state")
    private let maxConcurrentProbes = 64
    private let probeTimeout: TimeInterval = 2.0
    private let responseTimeout: TimeInterval = 2.5
    private let probeThrottle: TimeInterval = 0.003
    /// How long a console has to answer the dLive/Avantis request before the SQ get goes out.
    private let sqProbeDelay: TimeInterval = 0.8
    /// How long an Input 1 reply waits for an Input 97 reply before the console counts as Avantis.
    private let avantisGrace: TimeInterval = 0.4
    /// How long a console that answered the SQ get has to answer `input48Probe` before it
    /// counts as a Qu-5/6/7 rather than an SQ.
    private let input48Wait: TimeInterval = 0.6

    /// What a probe does next when the replies so far don't settle it.
    private enum ProbeFollowUp {
        case none
        case startAvantisGrace
        case askInput48(channel: UInt8)
    }

    private var devicesByEndpoint: [String: DLiveDiscoveredConsole] = [:]
    private var activeConnections: [String: NWConnection] = [:]
    private var timeoutWorkItems: [String: DispatchWorkItem] = [:]
    private var isCancelled: Bool = false
    /// Bumped by each startScan so a sweep still winding down from an earlier scan stops
    /// scheduling probes and can't clear `isSweeping` for the new one.
    private var sweepGeneration = 0

    func startScan() {
        guard !isRunning else { return }
        devices.removeAll()
        devicesByEndpoint.removeAll()
        isCancelled = false
        isRunning = true
        isSweeping = true
        sweepGeneration += 1
        let generation = sweepGeneration
        log("Started scan")

        queue.async { [weak self] in
            self?.probeSubnets(generation: generation)
        }
    }

    func stopScan() {
        isCancelled = true
        let workItems = stateQueue.sync { timeoutWorkItems }
        for (_, item) in workItems {
            item.cancel()
        }
        stateQueue.sync { timeoutWorkItems.removeAll() }

        let connections = stateQueue.sync { activeConnections }
        for (_, connection) in connections {
            connection.cancel()
        }
        stateQueue.sync { activeConnections.removeAll() }
        isRunning = false
        isSweeping = false
    }

    private func log(_ message: String) {
        #if DEBUG
        if debugLoggingEnabled {
            print("[DLiveDiscovery] \(message)")
        }
        #endif
    }

    private func markSweepFinished(generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.sweepGeneration else { return }
            self.isSweeping = false
        }
    }

    private func probeSubnets(generation: Int) {
        guard let subnet = LocalSubnets.primary() else {
            log("No current IPv4 subnet available")
            markSweepFinished(generation: generation)
            return
        }
        let targets = subnet.sweepHosts().map(LocalSubnets.string(from:))
        log("Probing \(targets.count) hosts on \(subnet.interfaceName)")

        let semaphore = DispatchSemaphore(value: maxConcurrentProbes)
        let sweep = DispatchGroup()
        var scheduledIndex = 0
        sweepLoop: for ip in targets {
            for endpoint in probeEndpoints {
                if isCancelled || generation != sweepGeneration { break sweepLoop }
                semaphore.wait()
                sweep.enter()
                // Every way a probe ends calls this; the gate lets only the first through,
                // so each probe frees exactly one semaphore slot. It also fires when self
                // is already gone, which keeps the semaphore balanced at deallocation.
                let gate = ProbeCompletionGate {
                    semaphore.signal()
                    sweep.leave()
                }
                let delay = probeThrottle * Double(scheduledIndex)
                scheduledIndex += 1
                queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else {
                        gate.fire()
                        return
                    }
                    self.probeHost(ip, endpoint: endpoint, completion: gate.fire)
                }
            }
        }
        sweep.notify(queue: queue) { [weak self] in
            self?.markSweepFinished(generation: generation)
        }
    }

    private func probeHost(_ ip: String, endpoint: ProbeEndpoint, completion: @escaping () -> Void) {
        guard !isCancelled else {
            completion()
            return
        }

        let key = "\(ip):\(endpoint.port)"
        let connection = NWConnection(
            host: NWEndpoint.Host(ip),
            port: NWEndpoint.Port(rawValue: endpoint.port) ?? 0,
            using: .tcp
        )
        stateQueue.sync {
            activeConnections[key] = connection
        }

        let timeoutWorkItem = DispatchWorkItem { [weak self, weak connection] in
            connection?.cancel()
            self?.stateQueue.sync {
                self?.activeConnections.removeValue(forKey: key)
                self?.timeoutWorkItems.removeValue(forKey: key)
            }
            completion()
        }
        stateQueue.sync {
            timeoutWorkItems[key] = timeoutWorkItem
        }
        queue.asyncAfter(deadline: .now() + probeTimeout, execute: timeoutWorkItem)

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                // Only reachable while self is alive: a connection that outlives
                // DLiveDiscoveryService has already been through stopScan()'s cancel(),
                // and .ready never follows a cancel.
                guard let self else { return }
                self.log("Connected \(key)")
                self.rescheduleTimeout(for: key, seconds: self.responseTimeout, completion: completion)
                let state = AllenHeathProbeState()
                connection.send(content: AllenHeathScanIdentity.dLiveFamilyProbe(), completion: .contentProcessed({ _ in }))
                self.receiveIdentity(on: connection, ip: ip, endpoint: endpoint, state: state, completion: completion)
                if endpoint.port == AllenHeathScanIdentity.controlPort {
                    self.scheduleSQProbe(on: connection, state: state)
                }
            case .waiting:
                // A refused port parks the connection in .waiting until the timeout; the
                // host isn't a dLive on this port, so finish now.
                if let self {
                    self.cleanupConnection(for: key)
                }
                completion()
            case .failed:
                // completion() must run even if self has been deallocated (e.g. the
                // owning view was torn down right after stopScan()) — it's what
                // balances this probe's semaphore.wait() in probeSubnets() with a
                // signal(). Skipping it leaves the semaphore under-signaled and
                // crashes when its last reference is released.
                if let self {
                    self.cleanupConnection(for: key)
                }
                completion()
            case .cancelled:
                // Same reasoning as .failed above — must fire unconditionally.
                if let self {
                    self.cleanupConnection(for: key)
                }
                completion()
            default:
                break
            }
        }

        connection.start(queue: queue)
    }

    private func receiveIdentity(on connection: NWConnection,
                                 ip: String,
                                 endpoint: ProbeEndpoint,
                                 state: AllenHeathProbeState,
                                 completion: @escaping () -> Void) {
        func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, _, error in
                guard let self else { return }

                if let data, !data.isEmpty {
                    state.update { $0.buffer.append(data) }
                    if self.evaluateProbe(state, connection: connection, ip: ip, endpoint: endpoint, completion: completion) {
                        return
                    }
                }

                if error != nil {
                    self.cleanupConnection(for: "\(ip):\(endpoint.port)")
                    completion()
                    return
                }

                receiveNext()
            }
        }

        receiveNext()
    }

    /// Sends the SQ get if nothing has answered the dLive/Avantis request by then. dLive and
    /// Avantis answer that request first, so they never receive it.
    private func scheduleSQProbe(on connection: NWConnection, state: AllenHeathProbeState) {
        queue.asyncAfter(deadline: .now() + sqProbeDelay) { [weak connection] in
            guard let connection else { return }
            let shouldSend = state.update { fields -> Bool in
                guard !fields.settled,
                      AllenHeathScanIdentity.nameReplies(in: fields.buffer).isEmpty else { return false }
                fields.sqProbeSent = true
                return true
            }
            if shouldSend {
                connection.send(content: AllenHeathScanIdentity.sqGetProbe, completion: .contentProcessed({ _ in }))
            }
        }
    }

    /// Settles the probe once the replies identify the console. Returns true when it did.
    @discardableResult
    private func evaluateProbe(_ state: AllenHeathProbeState,
                               connection: NWConnection,
                               ip: String,
                               endpoint: ProbeEndpoint,
                               completion: @escaping () -> Void) -> Bool {
        let isControlPort = endpoint.port == AllenHeathScanIdentity.controlPort
        let (console, followUp) = state.update { fields -> (AllenHeathScanIdentity.Console?, ProbeFollowUp) in
            guard !fields.settled else { return (nil, .none) }
            if let console = AllenHeathScanIdentity.classify(
                fields.buffer,
                isControlPort: isControlPort,
                avantisGraceElapsed: fields.avantisGraceElapsed,
                sqProbeSent: fields.sqProbeSent,
                input48WaitElapsed: fields.input48WaitElapsed
            ) {
                fields.settled = true
                return (console, .none)
            }
            if isControlPort, fields.sqProbeSent, !fields.input48ProbeSent,
               let channel = AllenHeathScanIdentity.sqGetReplyChannel(fields.buffer) {
                fields.input48ProbeSent = true
                return (nil, .askInput48(channel: channel))
            }
            let hasInput1Reply = AllenHeathScanIdentity.nameReplies(in: fields.buffer)
                .contains { $0.channelNote == AllenHeathScanIdentity.input1Note }
            guard hasInput1Reply, !fields.avantisGraceStarted else { return (nil, .none) }
            fields.avantisGraceStarted = true
            return (nil, .startAvantisGrace)
        }

        switch followUp {
        case .none:
            break
        case .startAvantisGrace:
            queue.asyncAfter(deadline: .now() + avantisGrace) { [weak self, weak connection] in
                state.update { $0.avantisGraceElapsed = true }
                guard let connection else { return }
                self?.evaluateProbe(state, connection: connection, ip: ip, endpoint: endpoint, completion: completion)
            }
        case .askInput48(let channel):
            connection.send(content: AllenHeathScanIdentity.input48Probe(channel: channel), completion: .contentProcessed({ _ in }))
            queue.asyncAfter(deadline: .now() + input48Wait) { [weak self, weak connection] in
                state.update { $0.input48WaitElapsed = true }
                guard let connection else { return }
                self?.evaluateProbe(state, connection: connection, ip: ip, endpoint: endpoint, completion: completion)
            }
        }
        guard let console else { return false }

        let buffer = state.update { $0.buffer }
        let baseMidiChannel = AllenHeathScanIdentity.baseMidiChannel(in: buffer, console: console)
        let discovered = discoveredConsole(console, ip: ip, endpoint: endpoint, baseMidiChannel: baseMidiChannel)
        log("Identified \(ip):\(endpoint.port) as \(discovered.model ?? discovered.name)")
        Task { @MainActor [weak self] in
            self?.addDiscovered(discovered)
        }
        cleanupConnection(for: "\(ip):\(endpoint.port)")
        completion()
        return true
    }

    private func discoveredConsole(_ console: AllenHeathScanIdentity.Console,
                                   ip: String,
                                   endpoint: ProbeEndpoint,
                                   baseMidiChannel: UInt8?) -> DLiveDiscoveredConsole {
        switch console {
        case .dLive(let reportedName):
            return DLiveDiscoveredConsole(
                ipAddress: ip,
                name: AllenHeathScanIdentity.dLiveDisplayName(reported: reportedName, fallback: endpoint.name),
                model: AudioConsoleModel.allenHeathDlive.displayName,
                consoleModelIdentifier: AudioConsoleModel.allenHeathDlive.rawValue,
                consoleSubmodelIdentifier: endpoint.submodel,
                port: endpoint.port,
                baseMidiChannel: baseMidiChannel
            )
        case .avantis, .sq, .qu:
            let model: AudioConsoleModel
            switch console {
            case .sq: model = .allenHeathSq
            case .qu: model = .allenHeathQu
            default: model = .allenHeathAvantis
            }
            return DLiveDiscoveredConsole(
                ipAddress: ip,
                name: model.displayName,
                model: model.displayName,
                consoleModelIdentifier: model.rawValue,
                consoleSubmodelIdentifier: nil,
                port: AllenHeathScanIdentity.controlPort,
                baseMidiChannel: baseMidiChannel
            )
        }
    }

    private func addDiscovered(_ discovered: DLiveDiscoveredConsole) {
        let key = "\(discovered.ipAddress):\(discovered.port)"
        if let existing = devicesByEndpoint[key] {
            if existing != discovered {
                devicesByEndpoint[key] = discovered
                if let idx = devices.firstIndex(where: { $0.ipAddress == discovered.ipAddress && $0.port == discovered.port }) {
                    devices[idx] = discovered
                }
            }
        } else {
            devicesByEndpoint[key] = discovered
            devices.append(discovered)
        }
    }

    private func cleanupConnection(for key: String) {
        let workItem = stateQueue.sync { timeoutWorkItems[key] }
        workItem?.cancel()
        _ = stateQueue.sync { timeoutWorkItems.removeValue(forKey: key) }
        let connection = stateQueue.sync { activeConnections[key] }
        connection?.cancel()
        _ = stateQueue.sync { activeConnections.removeValue(forKey: key) }
    }

    private func rescheduleTimeout(for key: String, seconds: TimeInterval, completion: @escaping () -> Void) {
        stateQueue.sync {
            if let existing = timeoutWorkItems[key] {
                existing.cancel()
            }

            let workItem = DispatchWorkItem { [weak self] in
                self?.cleanupConnection(for: key)
                completion()
            }
            timeoutWorkItems[key] = workItem
            queue.asyncAfter(deadline: .now() + seconds, execute: workItem)
        }
    }
}
