//
//  KLANGDiscoveryService.swift
//  Relay
//
//  Finds KLANG processors (KLANG:vokal, :konductor, :fabrik, DMI-KLANG) for Scan Network.
//
//  KLANG processors don't advertise over Bonjour. KLANG's documented discovery is a broadcast
//  `/KLANGfabrik/control/ConnectRequest` to UDP 9110: every processor answers with one
//  `/KLANGapp/control/UserInfo` per mix, which carries the unit name, product, KOS version
//  and serial. That's the only thing the scan sends, and it changes nothing on the processor:
//  without a following `SwitchUser` no meters or state flow, and the processor forgets the
//  scan once it stops hearing from it. The scan uses its own UID, never the one Relay's
//  processor connection uses, so a scan can't steal that connection's replies.
//
//  Checked against a KLANG:vokal+ on KOS 6.1.3 (2026-12-10).
//

import Foundation
import Combine

#if canImport(Darwin)
import Darwin
#endif

/// One processor that answered the scan.
nonisolated struct KLANGDiscoveredProcessor: Hashable, Sendable {
    /// Where the reply came from, which is where Relay can reach it.
    var ipAddress: String
    /// The name set on the processor ("FBR unit(2)").
    var unitName: String
    /// "KLANG:vokal+"
    var product: String
    /// KLANG OS version, "6.1.3".
    var kos: String
    var serial: String
    /// The address the processor says it has. It can differ from `ipAddress` when the reply
    /// came over another interface.
    var reportedAddress: String
    var mixCount: Int
    /// The processor answered "Version Mismatch": it's a KLANG processor, but it didn't say
    /// which one.
    var isVersionMismatch: Bool = false

    static let fallbackName = "KLANG Processor"

    var displayName: String {
        let name = unitName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let model = product.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? Self.fallbackName : model
    }

    /// "KLANG:vokal+ · KOS 6.1.3", or nil when the processor didn't say.
    var modelDescription: String? {
        let model = product.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = kos.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (model.isEmpty, version.isEmpty) {
        case (false, false): return "\(model) · KOS \(version)"
        case (false, true): return model
        case (true, false): return "KOS \(version)"
        case (true, true): return nil
        }
    }

    /// Whether the name is one the processor reported, rather than a stand-in.
    var hasReportedName: Bool {
        !unitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The scan's request and how replies become processors. Kept free of sockets so tests can
/// check both.
nonisolated enum KLANGScanIdentity {
    /// The name the processor's device list shows while a scan runs.
    static let clientName = "Relay Scan"
    static let uidDefaultsKey = "klang_scan_uid_v1"
    /// Each scan sends its request this many times, `resendInterval` apart, in case one is
    /// lost. Every send goes to each local broadcast address once; there's no per-host sweep.
    static let sendRounds = 2
    static let resendInterval: TimeInterval = 1.5

    /// The request: KLANG's documented discovery broadcast. Built from `KLANGRequest`, so it
    /// stays inside `KLANGProtocol.readOnlyAddresses`.
    static func probe(replyPort: UInt16, uid: String) -> KLANGRequest {
        .connect(replyPort: replyPort, clientName: clientName, uid: uid)
    }

    /// The processor a reply describes, or nil when it isn't a KLANG processor's answer.
    /// KLANG:app (on an iPad or a computer) answers the request too, as product "KLANG:app"
    /// with one mix. It isn't a processor Relay can read, so it's left out.
    static func processor(fromDatagram datagram: Data, sourceIP: String) -> KLANGDiscoveredProcessor? {
        let ip = sourceIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return nil }
        var sawMismatch = false
        for event in KLANGProtocol.events(from: datagram) {
            switch event {
            case .userInfo(_, _, _, let unit):
                guard !isKLANGApp(product: unit.product) else { return nil }
                return KLANGDiscoveredProcessor(
                    ipAddress: ip,
                    unitName: unit.unitName,
                    product: unit.product,
                    kos: unit.kos,
                    serial: unit.serial,
                    reportedAddress: unit.address,
                    mixCount: unit.mixCount
                )
            case .versionMismatch:
                sawMismatch = true
            default:
                continue
            }
        }
        guard sawMismatch else { return nil }
        return KLANGDiscoveredProcessor(
            ipAddress: ip, unitName: "", product: "", kos: "", serial: "",
            reportedAddress: "", mixCount: 0, isVersionMismatch: true
        )
    }

    /// "KLANG:app", the remote-control app, as opposed to a processor ("KLANG:vokal+").
    static func isKLANGApp(product: String) -> Bool {
        product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("klang:app")
    }

    /// Adds `found` to `list`, one entry per processor. A processor answers once per mix and
    /// once per broadcast address, and may answer over two interfaces (its LAN address and a
    /// self-assigned 169.254 one), so entries are matched by serial, then by address.
    static func merging(_ found: KLANGDiscoveredProcessor, into list: [KLANGDiscoveredProcessor]) -> [KLANGDiscoveredProcessor] {
        var list = list
        let serial = found.serial.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = list.firstIndex { existing in
            if !serial.isEmpty, existing.serial.trimmingCharacters(in: .whitespacesAndNewlines) == serial { return true }
            return existing.ipAddress == found.ipAddress
        }
        guard let index else {
            list.append(found)
            return list
        }
        let existing = list[index]
        // Keep whichever entry says more about the processor, then the better address.
        var merged = existing.isVersionMismatch && !found.isVersionMismatch ? found : existing
        merged.ipAddress = preferredAddress(existing.ipAddress, found.ipAddress, reported: [existing.reportedAddress, found.reportedAddress])
        if merged != existing {
            list[index] = merged
        }
        return list
    }

    /// The address to keep when a processor answered from two: the one it reports as its
    /// own, then one that isn't self-assigned (169.254), then the first seen.
    static func preferredAddress(_ first: String, _ second: String, reported: [String]) -> String {
        guard first != second else { return first }
        let reportedSet = Set(reported.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let firstReported = reportedSet.contains(first)
        let secondReported = reportedSet.contains(second)
        if firstReported != secondReported { return firstReported ? first : second }
        let firstLinkLocal = LocalSubnets.value(from: first).map(LocalSubnets.isLinkLocal) ?? false
        let secondLinkLocal = LocalSubnets.value(from: second).map(LocalSubnets.isLinkLocal) ?? false
        if firstLinkLocal != secondLinkLocal { return firstLinkLocal ? second : first }
        return first
    }

    /// Where the scan sends: each local network's broadcast address, plus 255.255.255.255.
    static func broadcastTargets(for subnets: [LocalIPv4Subnet]) -> [String] {
        var targets: [String] = []
        for subnet in subnets where subnet.broadcast > subnet.network {
            let ip = LocalSubnets.string(from: subnet.broadcast)
            if !targets.contains(ip) { targets.append(ip) }
        }
        if !targets.contains("255.255.255.255") { targets.append("255.255.255.255") }
        return targets
    }

    /// The scan's UID: four hex digits, made once per install, never the same as the UID
    /// Relay's processor connection uses (`KLANGClientIdentity`). Reusing one UID means the
    /// processor's device list shows at most one "Relay Scan" entry however often you scan.
    static func uid(defaults: UserDefaults = .standard) -> String {
        let clientUID = defaults.string(forKey: KLANGClientIdentity.defaultsKey)?.lowercased()
        if let saved = defaults.string(forKey: uidDefaultsKey), KLANGClientIdentity.isValid(saved),
           saved.lowercased() != clientUID {
            return saved
        }
        var uid: String
        repeat {
            uid = String(format: "%04x", UInt16.random(in: 0x1000...0xFFFF))
        } while uid == clientUID
        defaults.set(uid, forKey: uidDefaultsKey)
        return uid
    }
}

/// Runs the scan: one UDP socket on a free port, the request sent to each broadcast address
/// `KLANGScanIdentity.sendRounds` times, and the replies turned into `devices`.
@MainActor
final class KLANGDiscoveryService: ObservableObject {
    @Published private(set) var devices: [KLANGDiscoveredProcessor] = []
    @Published private(set) var isRunning: Bool = false
    var debugLoggingEnabled: Bool = false

    private let socketQueue = DispatchQueue(label: "KLANGDiscovery.socket", qos: .utility)
    private var socketFD: Int32 = -1
    private var localPort: UInt16 = 0
    private var readSource: DispatchSourceRead?
    private var resendWorkItem: DispatchWorkItem?
    private var probeCount = 0
    /// Touched from `readPackets()` on `socketQueue`; see `X32M32DiscoveryService`.
    private nonisolated(unsafe) let counters = DiscoveryScanCounters()

    func startScan() {
        guard !isRunning else { return }
        guard openSocket() else {
            RelayDiagnosticsStore.shared.recordThrottledError(
                "Failed to open UDP socket for discovery", tag: "KLANG",
                key: "klang_scan_socket_open_failed", minInterval: 60
            )
            return
        }
        devices.removeAll()
        isRunning = true
        probeCount = 0
        counters.reset()
        let uid = KLANGScanIdentity.uid()
        sendProbes(uid: uid, roundsLeft: KLANGScanIdentity.sendRounds)
    }

    func stopScan() {
        resendWorkItem?.cancel()
        resendWorkItem = nil
        // The read source's cancel handler closes the socket, on socketQueue.
        readSource?.cancel()
        readSource = nil
        guard isRunning else { return }
        isRunning = false
        RelayDiagnosticsStore.shared.recordNetworkScannerTrace(
            "klang scan probes=\(probeCount) replies=\(counters.value("replyPacket")) identified=\(counters.value("identifiedDevice")) processors=\(devices.count)",
            key: "network_scan_klang_summary",
            minInterval: 30
        )
    }

    private func sendProbes(uid: String, roundsLeft: Int) {
        guard isRunning, roundsLeft > 0, socketFD >= 0 else { return }
        let probe = KLANGScanIdentity.probe(replyPort: localPort, uid: uid).encoded
        for target in KLANGScanIdentity.broadcastTargets(for: LocalSubnets.current()) {
            probeCount += 1
            send(probe, to: target)
        }
        #if DEBUG
        if debugLoggingEnabled {
            print("[KLANGDiscovery] sent probes=\(probeCount) replyPort=\(localPort)")
        }
        #endif
        guard roundsLeft > 1 else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.sendProbes(uid: uid, roundsLeft: roundsLeft - 1)
        }
        resendWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + KLANGScanIdentity.resendInterval, execute: work)
    }

    private func openSocket() -> Bool {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        NetworkUtils.makeSocketNonBlocking(fd)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout.size(ofValue: on)))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &boundLen) }
        }
        guard bound == 0, named == 0 else {
            close(fd)
            return false
        }
        socketFD = fd
        localPort = UInt16(bigEndian: boundAddr.sin_port)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: socketQueue)
        source.setEventHandler { [weak self] in
            self?.readPackets(fd: fd)
        }
        source.setCancelHandler { [weak self] in
            close(fd)
            Task { @MainActor [weak self] in
                guard let self, self.socketFD == fd else { return }
                self.socketFD = -1
            }
        }
        readSource = source
        source.resume()
        return true
        #else
        return false
        #endif
    }

    private func send(_ data: Data, to ip: String) {
        #if canImport(Darwin)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = KLANGProtocol.processorPort.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return }
        let fd = socketFD
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, base, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        #endif
    }

    private nonisolated func readPackets(fd: Int32) {
        #if canImport(Darwin)
        // A reply with 12 mixes is about 1.1 KB; allow for bigger processors.
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            var addr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, 0, $0, &addrLen)
                }
            }
            if received <= 0 { break }
            counters.increment("replyPacket")
            var ipBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &addr.sin_addr, &ipBuffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(cString: ipBuffer)
            guard let found = KLANGScanIdentity.processor(fromDatagram: Data(buffer.prefix(received)), sourceIP: ip) else { continue }
            counters.increment("identifiedDevice")
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                let merged = KLANGScanIdentity.merging(found, into: self.devices)
                if merged != self.devices {
                    self.devices = merged
                }
            }
        }
        #endif
    }
}
