//
//  QuDiscoveryService.swift
//  Relay
//
//  Created by Relay on 4/2026.
//

import Foundation
import Combine
import Network

#if canImport(Darwin)
import Darwin
#endif

struct QuDiscoveredConsole: Identifiable, Hashable {
    let id: UUID
    let ipAddress: String
    let name: String
    let model: String?
    let consoleModelIdentifier: String?

    init(ipAddress: String, name: String, model: String?, consoleModelIdentifier: String?) {
        self.id = UUID()
        self.ipAddress = ipAddress
        self.name = name
        self.model = model
        self.consoleModelIdentifier = consoleModelIdentifier
    }
}

final class QuDiscoveryService: ObservableObject {
    @Published private(set) var devices: [QuDiscoveredConsole] = []
    @Published private(set) var isRunning: Bool = false
    /// True while the subnet sweep has probes outstanding; goes false once every target
    /// has answered, refused or timed out.
    @Published private(set) var isSweeping: Bool = false
    var debugLoggingEnabled: Bool = false
    var preferredTargetIP: String? = nil
    /// Hosts the subnet sweep leaves out, because another search already identified them.
    /// A Qu-5/6/7 serves one TCP client at a time, so probing it again would only hold
    /// that connection for nothing.
    var skippedHosts: Set<String> = []

    private let port: UInt16 = 51325
    private let queue = DispatchQueue(label: "QuDiscovery.queue", qos: .utility, attributes: .concurrent)
    private let stateQueue = DispatchQueue(label: "QuDiscovery.state")
    private let maxConcurrentProbes = 64
    private let probeTimeout: TimeInterval = 2.0
    private let responseTimeout: TimeInterval = 5.0
    private let probeThrottle: TimeInterval = 0.005
    private let diagnosticsMinInterval: TimeInterval = 60

    private var devicesByIP: [String: QuDiscoveredConsole] = [:]
    private var activeConnections: [String: NWConnection] = [:]
    private var timeoutWorkItems: [String: DispatchWorkItem] = [:]
    private var isCancelled: Bool = false
    /// Bumped by each startScan so a sweep still winding down from an earlier scan stops
    /// scheduling probes.
    private var sweepGeneration = 0
    private var outstandingProbeCount: Int = 0
    private var didScheduleAllTargets: Bool = false
    /// Diagnostic counters are incremented from `NWConnection` callbacks that can run
    /// concurrently on `queue` (up to `maxConcurrentProbes` at once) and are read back
    /// from `stopScan()`. Plain `Int` fields raced under concurrent probing; this box
    /// serializes access instead.
    private let counters = DiscoveryScanCounters()

    private var isTargetedScan: Bool {
        guard let override = preferredTargetIP?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !override.isEmpty
    }

    private func logDiagnosticError(_ message: String, keySuffix: String) {
        Task { @MainActor in
            RelayDiagnosticsStore.shared.recordThrottledError(message, tag: "Qu", key: "qu_\(keySuffix)", minInterval: diagnosticsMinInterval)
        }
    }

    private func logProbeFailureIfNeeded(_ message: String, keySuffix: String) {
        guard isTargetedScan else {
            log(message)
            return
        }
        logDiagnosticError(message, keySuffix: keySuffix)
    }

    func startScan() {
        guard !isRunning else { return }
        devices.removeAll()
        devicesByIP.removeAll()
        isCancelled = false
        isRunning = true
        counters.reset()
        stateQueue.sync {
            outstandingProbeCount = 0
            didScheduleAllTargets = false
        }

        isSweeping = true
        log("Started scan on TCP \(port)")

        sweepGeneration += 1
        let generation = sweepGeneration
        queue.async { [weak self] in
            self?.probeSubnets(generation: generation)
        }
    }

    private func log(_ message: String) {
        #if DEBUG
        if debugLoggingEnabled {
            print("[QuDiscovery] \(message)")
        }
        #endif
    }

    private func markSweepFinished() {
        DispatchQueue.main.async { [weak self] in
            self?.isSweeping = false
        }
    }

    func stopScan() {
        isCancelled = true
        log("Stopping scan")

        let workItems = stateQueue.sync { timeoutWorkItems }
        for (_, workItem) in workItems {
            workItem.cancel()
        }
        stateQueue.sync { timeoutWorkItems.removeAll() }

        let connections = stateQueue.sync { activeConnections }
        for (_, connection) in connections {
            connection.cancel()
        }
        stateQueue.sync { activeConnections.removeAll() }

        isRunning = false
        isSweeping = false
        let probes = counters.value("probeAttempt")
        let connected = counters.value("connectedHost")
        let identified = counters.value("identifiedHost")
        let timeouts = counters.value("timeout")
        let connectFailures = counters.value("connectFailure")
        let receiveErrors = counters.value("receiveError")
        Task { @MainActor in
            RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
                "qu scan probes=\(probes) connected=\(connected) identified=\(identified) timeouts=\(timeouts) connect_failures=\(connectFailures) receive_errors=\(receiveErrors)",
                key: "network_scan_qu_summary",
                minInterval: 30
            )
        }
    }

    private func probeSubnets(generation: Int) {
        let targets = candidateIPv4Targets()
        if targets.isEmpty {
            log("No private subnet targets found")
            logDiagnosticError("No private subnet targets found for discovery", keySuffix: "no_targets")
            markSweepFinished()
            return
        }
        log("Probing \(targets.count) targets")
        Task { @MainActor in
            RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
                "qu targets=\(targets.count) preferred_target=\(preferredTargetIP?.isEmpty == false ? preferredTargetIP! : "none")",
                key: "network_scan_qu_targets",
                minInterval: 15
            )
        }

        let semaphore = DispatchSemaphore(value: maxConcurrentProbes)

        for (index, ip) in targets.enumerated() {
            if isCancelled || generation != sweepGeneration { break }
            semaphore.wait()
            stateQueue.sync {
                outstandingProbeCount += 1
            }
            let delay = probeThrottle * Double(index)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                // self can be nil if the owning service was deallocated (e.g. the
                // wizard step was popped) while this probe was still staggered/pending.
                // The signal() must still fire to balance this probe's semaphore.wait()
                // above — skipping it leaves the semaphore under-signaled and crashes
                // libdispatch when its last reference is released.
                guard let self else {
                    semaphore.signal()
                    return
                }
                self.probeHost(ip) {
                    semaphore.signal()
                }
            }
        }
        stateQueue.sync {
            didScheduleAllTargets = true
        }
        checkForScanCompletion()
    }

    private func probeHost(_ ip: String, completion: @escaping () -> Void) {
        guard !isCancelled else {
            completion()
            return
        }

        let completionGate = ProbeCompletionGate { [weak self] in
            completion()
            self?.stateQueue.sync {
                self?.outstandingProbeCount = max(0, (self?.outstandingProbeCount ?? 1) - 1)
            }
            self?.checkForScanCompletion()
        }
        let finish = {
            completionGate.fire()
        }

        let host = NWEndpoint.Host(ip)
        let port = NWEndpoint.Port(rawValue: self.port) ?? 0
        let connection = NWConnection(host: host, port: port, using: .tcp)
        counters.increment("probeAttempt")
        stateQueue.sync {
            activeConnections[ip] = connection
        }
        log("Probing \(ip):\(self.port)")

        let timeoutWorkItem = DispatchWorkItem { [weak self, weak connection] in
            connection?.cancel()
            self?.stateQueue.sync {
                self?.activeConnections.removeValue(forKey: ip)
                self?.timeoutWorkItems.removeValue(forKey: ip)
            }
            self?.counters.increment("timeout")
            self?.logProbeFailureIfNeeded("Discovery timed out for \(ip):\(self?.port ?? 0)", keySuffix: "timeout_\(ip)")
            finish()
        }
        stateQueue.sync {
            timeoutWorkItems[ip] = timeoutWorkItem
        }
        queue.asyncAfter(deadline: .now() + probeTimeout, execute: timeoutWorkItem)

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                // Only reachable while self is alive: a connection that outlives
                // QuDiscoveryService has already been through stopScan()'s cancel(),
                // and .ready never follows a cancel.
                guard let self else { return }
                self.counters.increment("connectedHost")
                self.log("Connected \(ip):\(self.port)")
                self.rescheduleTimeout(for: ip, seconds: self.responseTimeout, completion: finish)
                let request = self.buildIdentityRequest()
                self.log("Sending Qu identity request to \(ip)")
                connection.send(content: request, completion: .contentProcessed({ _ in }))
                self.receiveIdentity(on: connection, ip: ip, completion: finish)
            case .failed(let error):
                // finish() must run even if self has been deallocated (e.g. the owning
                // view was torn down right after stopScan()) — it's what balances this
                // probe's semaphore.wait() in probeSubnets() with a signal(). Skipping it
                // leaves the semaphore under-signaled and crashes when its last
                // reference is released ("Semaphore object deallocated while in use").
                if let self {
                    self.counters.increment("connectFailure")
                    self.log("Failed \(ip):\(self.port) error=\(error)")
                    self.logProbeFailureIfNeeded("Connection failed to \(ip):\(self.port) — \(error.localizedDescription)", keySuffix: "connect_failed_\(ip)")
                    self.cleanupConnection(for: ip)
                }
                finish()
            case .waiting(let error):
                // A host that refuses the port (or can't be reached) parks the connection
                // in .waiting, where it would retry until the timeout; give up now.
                if let self {
                    self.counters.increment("connectFailure")
                    self.log("Refused \(ip):\(self.port) error=\(error)")
                    self.logProbeFailureIfNeeded("Connection refused by \(ip):\(self.port) — \(error.localizedDescription)", keySuffix: "connect_failed_\(ip)")
                    self.cleanupConnection(for: ip)
                }
                finish()
            case .cancelled:
                // Same reasoning as .failed above — must fire unconditionally.
                if let self {
                    self.cleanupConnection(for: ip)
                }
                finish()
            default:
                break
            }
        }

        connection.start(queue: queue)
    }

    private func receiveIdentity(on connection: NWConnection, ip: String, completion: @escaping () -> Void) {
        var buffer = Data()
        var didLogPreview = false
        var receivedAnyData = false

        func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, _, error in
                guard let self else { return }

                if let data, !data.isEmpty {
                    receivedAnyData = true
                    buffer.append(data)
                    if !didLogPreview {
                        self.log("RX preview from \(ip): \(self.hexPreview(buffer))")
                        didLogPreview = true
                    }
                    if let discovered = self.parseIdentity(from: buffer, ipAddress: ip) {
                        self.counters.increment("identifiedHost")
                        self.log("Identified \(ip) as \(discovered.name)")
                        Task { @MainActor [weak self] in
                            self?.addDiscovered(discovered)
                        }
                        self.cleanupConnection(for: ip)
                        completion()
                        return
                    }
                }

                if let error {
                    if let fallback = self.parseFallbackIdentity(from: buffer, ipAddress: ip, receivedAnyData: receivedAnyData) {
                        self.counters.increment("fallbackIdentification")
                        self.log("Fallback-identified \(ip) as \(fallback.name)")
                        Task { @MainActor [weak self] in
                            self?.addDiscovered(fallback)
                        }
                        self.cleanupConnection(for: ip)
                        completion()
                        return
                    }
                    self.counters.increment("receiveError")
                    self.log("Receive error from \(ip): \(error)")
                    self.logProbeFailureIfNeeded("Receive error from \(ip):\(self.port) — \(error.localizedDescription)", keySuffix: "receive_error_\(ip)")
                    self.cleanupConnection(for: ip)
                    completion()
                    return
                }

                receiveNext()
            }
        }

        receiveNext()
    }

    private func hexPreview(_ data: Data, max: Int = 32) -> String {
        let slice = data.prefix(max)
        return slice.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    @MainActor
    private func addDiscovered(_ discovered: QuDiscoveredConsole) {
        if let existing = devicesByIP[discovered.ipAddress] {
            if existing != discovered {
                devicesByIP[discovered.ipAddress] = discovered
                if let idx = devices.firstIndex(where: { $0.ipAddress == discovered.ipAddress }) {
                    devices[idx] = discovered
                }
            }
        } else {
            devicesByIP[discovered.ipAddress] = discovered
            devices.append(discovered)
        }
    }

    private func cleanupConnection(for ip: String) {
        let workItem = stateQueue.sync { timeoutWorkItems[ip] }
        workItem?.cancel()
        _ = stateQueue.sync {
            timeoutWorkItems.removeValue(forKey: ip)
        }
        let connection = stateQueue.sync { activeConnections[ip] }
        connection?.cancel()
        _ = stateQueue.sync {
            activeConnections.removeValue(forKey: ip)
        }
    }

    private func rescheduleTimeout(for ip: String, seconds: TimeInterval, completion: @escaping () -> Void) {
        stateQueue.sync {
            if let existing = timeoutWorkItems[ip] {
                existing.cancel()
            }

            let workItem = DispatchWorkItem { [weak self] in
                self?.cleanupConnection(for: ip)
                completion()
            }
            timeoutWorkItems[ip] = workItem
            queue.asyncAfter(deadline: .now() + seconds, execute: workItem)
        }
    }

    private func checkForScanCompletion() {
        let isComplete = stateQueue.sync {
            didScheduleAllTargets && outstandingProbeCount == 0
        }
        guard isComplete else { return }
        markSweepFinished()
        let probes = counters.value("probeAttempt")
        let connected = counters.value("connectedHost")
        let identified = counters.value("identifiedHost")
        Task { @MainActor in
            RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
                "qu complete probes=\(probes) connected=\(connected) identified=\(identified) outstanding=0",
                key: "network_scan_qu_complete",
                minInterval: 15
            )
        }
    }

    private func buildIdentityRequest() -> Data {
        // Qu SysEx request: Query All System State (iPad flag = 0)
        let bytes: [UInt8] = [
            0xF0, 0x00, 0x00, 0x1A, 0x50, 0x11, 0x01, 0x00,
            0x7F, 0x10, 0x00, 0xF7
        ]
        return Data(bytes)
    }

    private func parseIdentity(from data: Data, ipAddress: String) -> QuDiscoveredConsole? {
        let sysexMessages = extractSysExMessages(from: data)
        for message in sysexMessages {
            if let identity = parseSysExIdentity(message, ipAddress: ipAddress) {
                return identity
            }
        }
        return nil
    }

    private func parseFallbackIdentity(from data: Data, ipAddress: String, receivedAnyData: Bool) -> QuDiscoveredConsole? {
        let bytes = [UInt8](data)
        let quHeader: [UInt8] = [0xF0, 0x00, 0x00, 0x1A, 0x50, 0x11, 0x01, 0x00]
        let hasQuHeader = bytes.count >= quHeader.count && bytes.indices.contains { start in
            let remaining = bytes.count - start
            guard remaining >= quHeader.count else { return false }
            return Array(bytes[start..<(start + quHeader.count)]) == quHeader
        }

        guard receivedAnyData || hasQuHeader else { return nil }
        return QuDiscoveredConsole(
            ipAddress: ipAddress,
            name: "Qu Console",
            model: nil,
            consoleModelIdentifier: AudioConsoleModel.allenHeathQu.rawValue
        )
    }

    private func parseSysExIdentity(_ message: Data, ipAddress: String) -> QuDiscoveredConsole? {
        let bytes = [UInt8](message)
        guard bytes.count >= 11 else { return nil }

        let header: [UInt8] = [0xF0, 0x00, 0x00, 0x1A, 0x50, 0x11, 0x01, 0x00]
        guard bytes.starts(with: header) else { return nil }

        let metadataEnd = min(bytes.count, 16)
        let metadataSlice = bytes[9..<metadataEnd]
        let model = metadataSlice.compactMap(modelName(for:)).first
        let displayName = model ?? "Qu Console"
        return QuDiscoveredConsole(
            ipAddress: ipAddress,
            name: displayName,
            model: model,
            consoleModelIdentifier: AudioConsoleModel.allenHeathQu.rawValue
        )
    }

    private func modelName(for boxId: UInt8) -> String? {
        switch boxId {
        case 0x01: return "Qu-16"
        case 0x02: return "Qu-24"
        case 0x03: return "Qu-32"
        case 0x04: return "Qu-Pac"
        case 0x05: return "Qu-SB"
        default: return nil
        }
    }

    private func extractSysExMessages(from data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var messages: [Data] = []
        var startIndex: Int? = nil

        for (idx, byte) in bytes.enumerated() {
            if byte == 0xF0 {
                startIndex = idx
            } else if byte == 0xF7, let start = startIndex, start <= idx {
                let msg = Data(bytes[start...idx])
                messages.append(msg)
                startIndex = nil
            }
        }

        return messages
    }

    private func candidateIPv4Targets() -> [String] {
        if let override = preferredTargetIP?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            log("Using preferred target IP: \(override)")
            return [override]
        }

        guard let subnet = LocalSubnets.primary() else {
            log("No current IPv4 subnet available")
            return []
        }

        let targets = subnet.sweepHosts().map(LocalSubnets.string(from:)).filter { !skippedHosts.contains($0) }
        log("target count=\(targets.count) interface=\(subnet.interfaceName) address=\(LocalSubnets.string(from: subnet.address)) netmask=\(LocalSubnets.string(from: subnet.netmask))")
        return targets
    }
}
