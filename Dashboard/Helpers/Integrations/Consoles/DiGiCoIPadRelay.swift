import Combine
import Foundation
import os

#if canImport(Darwin)
import Darwin
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Settings

/// Per-console settings for sharing the console's DiGiCo Pad connection with a DiGiCo iPad.
///
/// A DiGiCo console enables only one DiGiCo Pad device at a time. Relay holds that slot and
/// passes the iPad's traffic through: the iPad's DiGiCo app connects to this Mac instead of
/// the console. These settings belong to this Mac (they name this network's iPad and this
/// Mac's ports), so they live in UserDefaults keyed by device id, not in the device config
/// that syncs to other computers and dashboard files.
struct DiGiCoIPadShareSettings: Codable, Equatable, Sendable {
    var isEnabled: Bool = false
    /// The iPad's IPv4 address.
    var ipadHost: String = ""
    /// The port Relay listens on; the iPad app sends here.
    var relayListenPort: UInt16 = DiGiCoIPadShareSettings.defaultRelayListenPort
    /// The port the iPad app listens on; Relay sends console traffic here.
    var ipadListenPort: UInt16 = DiGiCoIPadShareSettings.defaultIPadListenPort
    /// Pass the console's discovery announcement on to the iPad with this Mac's address in it,
    /// so the iPad app sees a console at the address it connects to.
    var announcesToIPad: Bool = true

    /// Defaults differ from the console's usual 9000/8000 so a spare "iPad direct" DiGiCo Pad
    /// entry on the console can use these same ports. Then falling back to a direct
    /// connection only means changing the IP in the iPad app.
    static let defaultRelayListenPort: UInt16 = 9001
    static let defaultIPadListenPort: UInt16 = 8001

    init() {}

    private enum CodingKeys: String, CodingKey {
        case isEnabled, ipadHost, relayListenPort, ipadListenPort, announcesToIPad
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        ipadHost = try c.decodeIfPresent(String.self, forKey: .ipadHost) ?? ""
        relayListenPort = try c.decodeIfPresent(UInt16.self, forKey: .relayListenPort) ?? Self.defaultRelayListenPort
        ipadListenPort = try c.decodeIfPresent(UInt16.self, forKey: .ipadListenPort) ?? Self.defaultIPadListenPort
        announcesToIPad = try c.decodeIfPresent(Bool.self, forKey: .announcesToIPad) ?? true
    }

    private static func key(for deviceId: UUID) -> String {
        "digico.ipadShare.\(deviceId.uuidString)"
    }

    static func load(deviceId: UUID, defaults: UserDefaults = .standard) -> DiGiCoIPadShareSettings {
        guard let data = defaults.data(forKey: key(for: deviceId)),
              let settings = try? JSONDecoder().decode(DiGiCoIPadShareSettings.self, from: data)
        else { return DiGiCoIPadShareSettings() }
        return settings
    }

    static func save(_ settings: DiGiCoIPadShareSettings, deviceId: UUID, defaults: UserDefaults = .standard) {
        if settings == DiGiCoIPadShareSettings() {
            defaults.removeObject(forKey: key(for: deviceId))
        } else if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key(for: deviceId))
        }
    }

    /// Why these settings can't run yet, or nil when they can. `consoleReplyPort` is the
    /// port the console sends to (the device's Receive Port), which the relay must not reuse.
    func problem(consoleReplyPort: UInt16) -> String? {
        let host = ipadHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.isEmpty { return "Enter the iPad's IP address." }
        if DiGiCoOSCHub.ipv4Address(host: host, port: 1) == nil {
            return "\"\(host)\" isn't an IPv4 address."
        }
        if relayListenPort == 0 || ipadListenPort == 0 { return "Ports must be between 1 and 65535." }
        if relayListenPort == consoleReplyPort {
            return "Port \(relayListenPort) is already the console's Receive Port. Pick another port for the iPad to send to."
        }
        if relayListenPort == DiGiCoOSCHub.beaconPort {
            return "Port \(relayListenPort) is the console's announcement port. Pick another port for the iPad to send to."
        }
        return nil
    }
}

// MARK: - Meter OSC

/// The DiGiCo Pad meter messages, as the console-meters session found them on hardware
/// (2026-12-07):
/// - `/Meters/clear` (no arguments) empties the entry's meter table.
/// - `/Meters/request/<slot> ,s <meter address>` subscribes a slot, e.g.
///   `/Meters/request/16 ,s /Input_Channels/1/Channel_Input/post_meter/left`.
/// - The console then pushes `/Meters/values` with `[slot, value, slot, value, …]`: a full
///   dump first, then about every 30 ms with changed slots only.
nonisolated enum DiGiCoMeterOSC {

    /// One `/Meters/values` argument pair. The value keeps its OSC type tag so a rewritten
    /// message carries exactly what the console sent.
    struct Pair: Equatable, Sendable {
        var slot: Int32
        var valueTag: UInt8      // "i" or "f"
        var valueBits: UInt32    // big-endian payload, as received

        var doubleValue: Double {
            valueTag == UInt8(ascii: "f")
                ? Double(Float(bitPattern: valueBits))
                : Double(Int32(bitPattern: valueBits))
        }
    }

    enum Message: Equatable, Sendable {
        case clear
        case request(slot: Int32, address: String)
        case values([Pair])
    }

    static func isMeterValues(_ data: Data) -> Bool {
        data.count >= 16 && data.prefix(15).elementsEqual("/Meters/values\0".utf8)
    }

    /// Parse a meter message. Returns nil for anything else (and for malformed meter
    /// messages, which are then forwarded untouched).
    static func parse(_ data: Data) -> Message? {
        guard data.first == UInt8(ascii: "/"),
              let (address, afterAddress) = readString(data, at: data.startIndex) else { return nil }
        let lower = address.lowercased()
        guard lower.hasPrefix("/meters/") else { return nil }

        let tags: String
        var offset: Int
        if let (t, afterTags) = readString(data, at: afterAddress), t.hasPrefix(",") {
            tags = String(t.dropFirst())
            offset = afterTags
        } else {
            tags = ""
            offset = afterAddress
        }

        if lower == "/meters/clear" { return .clear }

        if lower.hasPrefix("/meters/request/") {
            guard let slot = Int32(address.dropFirst("/meters/request/".count)),
                  tags.first == "s",
                  let (meterAddress, _) = readString(data, at: offset) else { return nil }
            return .request(slot: slot, address: meterAddress)
        }

        if lower == "/meters/values" {
            let tagBytes = Array(tags.utf8)
            guard tagBytes.count % 2 == 0 else { return nil }
            var pairs: [Pair] = []
            var i = 0
            while i < tagBytes.count {
                guard tagBytes[i] == UInt8(ascii: "i"),
                      tagBytes[i + 1] == UInt8(ascii: "i") || tagBytes[i + 1] == UInt8(ascii: "f"),
                      offset + 8 <= data.endIndex else { return nil }
                let slot = Int32(bitPattern: readUInt32(data, at: offset))
                let bits = readUInt32(data, at: offset + 4)
                pairs.append(Pair(slot: slot, valueTag: tagBytes[i + 1], valueBits: bits))
                offset += 8
                i += 2
            }
            return .values(pairs)
        }
        return nil
    }

    static func encodeValues(_ pairs: [Pair]) -> Data {
        var tags = ","
        var args = Data()
        for pair in pairs {
            tags += "i" + String(UnicodeScalar(pair.valueTag))
            appendUInt32(&args, UInt32(bitPattern: pair.slot))
            appendUInt32(&args, pair.valueBits)
        }
        return paddedString("/Meters/values") + paddedString(tags) + args
    }

    static func encodeRequest(slot: Int32, address: String) -> Data {
        paddedString("/Meters/request/\(slot)") + paddedString(",s") + paddedString(address)
    }

    static func encodeClear() -> Data {
        paddedString("/Meters/clear") + paddedString(",")
    }

    static func paddedString(_ s: String) -> Data {
        var bytes = Array(s.utf8)
        bytes.append(0)
        while bytes.count % 4 != 0 { bytes.append(0) }
        return Data(bytes)
    }

    private static func readString(_ data: Data, at start: Int) -> (String, Int)? {
        guard start < data.endIndex else { return nil }
        guard let end = data[start...].firstIndex(of: 0) else { return nil }
        let s = String(decoding: data[start..<end], as: UTF8.self)
        let padded = start + ((end - start + 1 + 3) / 4) * 4
        return (s, min(padded, data.endIndex))
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        data.append(Data(bytes: &be, count: 4))
    }
}

// MARK: - Hub

/// Passes OSC between a DiGiCo console and one DiGiCo iPad while Relay keeps talking to the
/// console itself.
///
/// - iPad → console: one UDP socket bound to `relayListenPort` receives the iPad's packets.
///   Packets from any other address are dropped. Accepted packets go to the console's
///   receive port from that same socket, unchanged.
/// - Console → iPad: the console sends to this Mac's Receive Port, which the app's OSC
///   listener owns. `DiGiCoIPadShareController` taps that listener and hands each console
///   packet to `ingestConsolePacket`, which sends it on to the iPad from the same socket.
///   Every console packet goes to the iPad unchanged (including replies to Relay's own
///   queries, which the iPad app treats as state updates), except meter values.
/// - Meters: the console keeps one meter table for the DiGiCo Pad entry, shared by Relay and
///   the iPad. The hub owns it. Relay's meters get slots from `relayMeterSlotBase` up; the
///   iPad keeps its own requests. `/Meters/values` is split by slot, Relay's pairs go to the
///   meter handler, and the rest go to the iPad. The iPad app clears the table often (about
///   55 times on connect and before every bank change), so after the iPad's clears settle
///   the hub requests Relay's slots again. If the iPad requests a slot Relay holds, the iPad
///   wins and Relay loses that meter until the next clear.
/// - Announcement: the console broadcasts a 22-byte discovery packet on UDP 2029 that holds
///   its IP address. The hub can copy it to the iPad, with this Mac's address in place of the
///   console's, so the app sees a console where it connects. Only ever sent to the configured
///   iPad, never broadcast, so other DiGiCo iPads on the network don't see a second console.
///
/// Nothing here touches the main actor. Packets are handled inline on the receiving queue.
nonisolated final class DiGiCoOSCHub: @unchecked Sendable {

    /// The console's discovery broadcast port.
    static let beaconPort: UInt16 = 2029
    /// First meter slot handed to Relay. The iPad uses low slots (0–15 seen); slot 16 is
    /// confirmed to work, higher slots weren't tested on hardware yet.
    static let defaultRelayMeterSlotBase: Int32 = 32

    struct Configuration: Equatable, Sendable {
        var consoleHost: String
        /// The console's Rcv port (what Relay sends to).
        var consolePort: UInt16
        var ipadHost: String
        /// Port this hub binds; the iPad sends here.
        var relayListenPort: UInt16
        /// Port the iPad listens on.
        var ipadListenPort: UInt16
        var announcesToIPad: Bool = true
        /// Where the hub listens for the console's announcement (2029; tests use others).
        var beaconListenPort: UInt16 = DiGiCoOSCHub.beaconPort
        /// Where the iPad listens for it (2029; tests use others).
        var ipadBeaconPort: UInt16 = DiGiCoOSCHub.beaconPort
        var relayMeterSlotBase: Int32 = DiGiCoOSCHub.defaultRelayMeterSlotBase
        /// How long after the iPad's last `/Meters/clear` to re-request Relay's meters.
        var meterRerequestDelay: TimeInterval = 0.15
    }

    enum State: Equatable, Sendable {
        case stopped
        case running
        case failed(String)
    }

    struct Stats: Equatable, Sendable {
        var state: State = .stopped
        var packetsFromConsole: Int = 0
        var packetsFromIPad: Int = 0
        var packetsFromOtherHosts: Int = 0
        var lastFromConsoleAt: Date?
        var lastFromIPadAt: Date?
        var lastOtherHost: String?
        var announcementsForwarded: Int = 0
        /// Set when the announcement port couldn't be opened; relaying still works.
        var announcementProblem: String?
        var relayMeterSlots: Int = 0
        var meterSlotConflicts: Int = 0
    }

    /// Relay's meter values, keyed by meter address. Called on the OSC receive queue.
    typealias MeterHandler = @Sendable ([String: Double]) -> Void

    let configuration: Configuration

    private let log = Logger(subsystem: "com.relay.digico-sync", category: "IPadRelay")
    private let queue = DispatchQueue(label: "com.relay.digico.ipad-relay", qos: .userInteractive)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var beaconSource: DispatchSourceRead?
    private var beaconFD: Int32 = -1
    private var consoleAddress: sockaddr_in?
    private var ipadAddress: sockaddr_in?
    private var consoleHostKeys: Set<String> = []
    private var stats = Stats()
    private var relayMeterAddresses: [String] = []
    private var relaySlots: [Int32: String] = [:]
    private var meterHandler: MeterHandler?
    private var rerequestWork: DispatchWorkItem?

    // Only used on `queue`.
    private var receiveBuffer = [UInt8](repeating: 0, count: 65_536)

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    deinit {
        stop()
    }

    var currentStats: Stats {
        lock.withLock { stats }
    }

    // MARK: Lifecycle

    /// Binds the iPad-facing socket and starts relaying. Synchronous: when it returns,
    /// `currentStats.state` is `.running` or `.failed`.
    func start() {
        stop()

        guard let console = Self.ipv4Address(host: configuration.consoleHost, port: configuration.consolePort) else {
            setState(.failed("The console address \"\(configuration.consoleHost)\" isn't an IPv4 address."))
            return
        }
        guard let ipad = Self.ipv4Address(host: configuration.ipadHost, port: configuration.ipadListenPort) else {
            setState(.failed("The iPad address \"\(configuration.ipadHost)\" isn't an IPv4 address."))
            return
        }

        let fd: Int32
        switch Self.openUDPSocket(port: configuration.relayListenPort, sharedPort: false) {
        case .success(let opened): fd = opened
        case .failure(let reason):
            setState(.failed(reason.message))
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drainIPadSocket(fd) }
        source.setCancelHandler { close(fd) }

        // The announcement is optional: a busy port 2029 only costs the announcement.
        var beacon: (fd: Int32, source: DispatchSourceRead)?
        var announcementProblem: String?
        if configuration.announcesToIPad {
            switch Self.openUDPSocket(port: configuration.beaconListenPort, sharedPort: true) {
            case .success(let bfd):
                let bsource = DispatchSource.makeReadSource(fileDescriptor: bfd, queue: queue)
                bsource.setEventHandler { [weak self] in self?.drainBeaconSocket(bfd) }
                bsource.setCancelHandler { close(bfd) }
                beacon = (bfd, bsource)
            case .failure(let reason):
                announcementProblem = "The console announcement isn't passed on: \(reason.message)"
            }
        }

        let pending: [Data] = lock.withLock {
            socketFD = fd
            readSource = source
            beaconFD = beacon?.fd ?? -1
            beaconSource = beacon?.source
            consoleAddress = console
            ipadAddress = ipad
            consoleHostKeys = [
                OSCRawPacketTaps.normalizedHost(configuration.consoleHost),
                Self.string(for: console.sin_addr),
            ]
            stats = Stats(state: .running)
            stats.announcementProblem = announcementProblem
            return rebuildRelaySlotsLocked()
        }
        source.resume()
        beacon?.source.resume()
        for packet in pending { Self.send(packet, fd: fd, to: console) }
        log.info("Relaying iPad \(self.configuration.ipadHost, privacy: .public) on UDP \(self.configuration.relayListenPort) to console \(self.configuration.consoleHost, privacy: .public):\(self.configuration.consolePort)")
    }

    func stop() {
        let sources: [DispatchSourceRead] = lock.withLock {
            let s = [readSource, beaconSource].compactMap { $0 }
            readSource = nil
            beaconSource = nil
            socketFD = -1
            beaconFD = -1
            rerequestWork?.cancel()
            rerequestWork = nil
            if stats.state == .running { stats.state = .stopped }
            return s
        }
        sources.forEach { $0.cancel() }  // the cancel handlers close the sockets
    }

    // MARK: Relay's meters

    /// Subscribe Relay to these meter addresses through the relay. Slots are assigned from
    /// `relayMeterSlotBase` in order. Replaces the previous set; slots no longer wanted are
    /// simply ignored (the console has no per-slot unsubscribe, and a clear would wipe the
    /// iPad's meters too).
    func setRelayMeterAddresses(_ addresses: [String]) {
        let send: (fd: Int32, console: sockaddr_in, packets: [Data])? = lock.withLock {
            relayMeterAddresses = addresses
            let packets = rebuildRelaySlotsLocked()
            guard socketFD >= 0, let console = consoleAddress else { return nil }
            return (socketFD, console, packets)
        }
        if let send {
            for packet in send.packets { Self.send(packet, fd: send.fd, to: send.console) }
        }
    }

    func setMeterHandler(_ handler: MeterHandler?) {
        lock.withLock { meterHandler = handler }
    }

    /// Slot → meter address for Relay's current subscriptions (for tests and status).
    var relayMeterSlots: [Int32: String] {
        lock.withLock { relaySlots }
    }

    // MARK: Console → iPad

    /// A packet the app's OSC listener received. When it came from this hub's console it goes
    /// on to the iPad (meter values split first). Called on the OSC receive queue.
    func ingestConsolePacket(_ data: Data, fromHost host: String) {
        let target: (fd: Int32, address: sockaddr_in, slots: [Int32: String], handler: MeterHandler?)? = lock.withLock {
            guard socketFD >= 0, let ipad = ipadAddress,
                  consoleHostKeys.contains(OSCRawPacketTaps.normalizedHost(host)) else { return nil }
            stats.packetsFromConsole += 1
            stats.lastFromConsoleAt = Date()
            return (socketFD, ipad, relaySlots, meterHandler)
        }
        guard let target else { return }

        // Fast path: anything that isn't meter values, or no Relay meters to pick out.
        guard !target.slots.isEmpty, DiGiCoMeterOSC.isMeterValues(data),
              case .values(let pairs)? = DiGiCoMeterOSC.parse(data) else {
            Self.send(data, fd: target.fd, to: target.address)
            return
        }

        var forIPad: [DiGiCoMeterOSC.Pair] = []
        var forRelay: [String: Double] = [:]
        for pair in pairs {
            if let address = target.slots[pair.slot] {
                forRelay[address] = pair.doubleValue
            } else {
                forIPad.append(pair)
            }
        }
        if forRelay.isEmpty {
            Self.send(data, fd: target.fd, to: target.address)
        } else {
            if !forIPad.isEmpty {
                Self.send(DiGiCoMeterOSC.encodeValues(forIPad), fd: target.fd, to: target.address)
            }
            target.handler?(forRelay)
        }
    }

    // MARK: - Private

    /// Re-derive slot assignments from `relayMeterAddresses` and return the request packets.
    /// Call with `lock` held.
    private func rebuildRelaySlotsLocked() -> [Data] {
        relaySlots = [:]
        var packets: [Data] = []
        for (index, address) in relayMeterAddresses.enumerated() {
            let slot = configuration.relayMeterSlotBase + Int32(index)
            relaySlots[slot] = address
            packets.append(DiGiCoMeterOSC.encodeRequest(slot: slot, address: address))
        }
        stats.relayMeterSlots = relaySlots.count
        return packets
    }

    private func drainIPadSocket(_ fd: Int32) {
        while true {
            var from = sockaddr_in()
            guard let data = receive(fd, from: &from) else { break }

            let console: sockaddr_in? = lock.withLock {
                guard socketFD == fd, let ipad = ipadAddress, let console = consoleAddress else { return nil }
                guard from.sin_addr.s_addr == ipad.sin_addr.s_addr else {
                    stats.packetsFromOtherHosts += 1
                    stats.lastOtherHost = Self.string(for: from.sin_addr)
                    return nil
                }
                stats.packetsFromIPad += 1
                stats.lastFromIPadAt = Date()
                return console
            }
            guard let console else { continue }

            // Every iPad packet still reaches the console unchanged; meter messages only
            // update the hub's view of the table.
            for message in DiGiCoOSCClient.splitOSCPacket(data) {
                switch DiGiCoMeterOSC.parse(message) {
                case .clear?:
                    scheduleRelayRerequest()
                case .request(let slot, _)?:
                    lock.withLock {
                        if relaySlots.removeValue(forKey: slot) != nil {
                            stats.meterSlotConflicts += 1
                            stats.relayMeterSlots = relaySlots.count
                        }
                    }
                default:
                    break
                }
            }
            Self.send(data, fd: fd, to: console)
        }
    }

    /// After the iPad clears the table (it sends dozens of clears in a burst), wait for the
    /// burst to end, then subscribe Relay's meters again.
    private func scheduleRelayRerequest() {
        let work = DispatchWorkItem { [weak self] in self?.rerequestRelayMeters() }
        let shouldSchedule: Bool = lock.withLock {
            rerequestWork?.cancel()
            guard !relayMeterAddresses.isEmpty else {
                rerequestWork = nil
                return false
            }
            rerequestWork = work
            return true
        }
        if shouldSchedule {
            queue.asyncAfter(deadline: .now() + configuration.meterRerequestDelay, execute: work)
        }
    }

    private func rerequestRelayMeters() {
        let send: (fd: Int32, console: sockaddr_in, packets: [Data])? = lock.withLock {
            rerequestWork = nil
            let packets = rebuildRelaySlotsLocked()
            guard socketFD >= 0, let console = consoleAddress, !packets.isEmpty else { return nil }
            return (socketFD, console, packets)
        }
        if let send {
            for packet in send.packets { Self.send(packet, fd: send.fd, to: send.console) }
        }
    }

    private func drainBeaconSocket(_ fd: Int32) {
        while true {
            var from = sockaddr_in()
            guard let data = receive(fd, from: &from) else { break }

            let target: (console: in_addr, ipad: sockaddr_in)? = lock.withLock {
                guard beaconFD == fd, let console = consoleAddress, var ipad = ipadAddress,
                      from.sin_addr.s_addr == console.sin_addr.s_addr else { return nil }
                ipad.sin_port = configuration.ipadBeaconPort.bigEndian
                return (console.sin_addr, ipad)
            }
            guard let target,
                  let local = Self.localAddress(toward: target.ipad),
                  let rewritten = Self.rewriteAnnouncement(data, consoleIP: target.console, localIP: local)
            else { continue }

            Self.send(rewritten, fd: fd, to: target.ipad)
            lock.withLock { stats.announcementsForwarded += 1 }
        }
    }

    /// Replace every copy of the console's IPv4 address (network byte order) in an
    /// announcement with `localIP`. Nil when the packet doesn't hold the console's address.
    static func rewriteAnnouncement(_ data: Data, consoleIP: in_addr, localIP: in_addr) -> Data? {
        let needle = withUnsafeBytes(of: consoleIP.s_addr) { Array($0) }
        let replacement = withUnsafeBytes(of: localIP.s_addr) { Array($0) }
        var bytes = Array(data)
        var found = false
        var i = 0
        while i + 4 <= bytes.count {
            if Array(bytes[i..<(i + 4)]) == needle {
                bytes.replaceSubrange(i..<(i + 4), with: replacement)
                found = true
                i += 4
            } else {
                i += 1
            }
        }
        return found ? Data(bytes) : nil
    }

    /// The address this Mac uses to reach `destination` (no packet is sent).
    static func localAddress(toward destination: sockaddr_in) -> in_addr? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var dest = destination
        let connected = withUnsafePointer(to: &dest) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard ok == 0, local.sin_addr.s_addr != 0 else { return nil }
        return local.sin_addr
    }

    /// The IPv4 address this Mac uses to reach `host`, as text. On a Mac with both wired and
    /// Wi-Fi on the same network this is the one the route picks, not just the first interface.
    /// `nil` when `host` isn't an IPv4 literal or isn't reachable.
    static func localIPv4String(toward host: String) -> String? {
        guard let destination = ipv4Address(host: host, port: beaconPort),
              let local = localAddress(toward: destination) else { return nil }
        let text = string(for: local)
        return text.isEmpty ? nil : text
    }

    private func receive(_ fd: Int32, from: inout sockaddr_in) -> Data? {
        var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = receiveBuffer.withUnsafeMutableBytes { buffer in
            withUnsafeMutablePointer(to: &from) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, buffer.baseAddress, buffer.count, 0, $0, &fromLength)
                }
            }
        }
        guard count > 0 else { return nil }
        return Data(receiveBuffer[0..<count])
    }

    private func setState(_ state: State) {
        lock.withLock { stats = Stats(state: state) }
        if case .failed(let reason) = state {
            log.error("iPad relay not started: \(reason, privacy: .public)")
        }
    }

    private struct SocketFailure: Error { let message: String }

    /// A non-blocking UDP socket bound to `port` on all interfaces. `sharedPort` lets other
    /// apps bind the same port too (needed for the console's broadcast announcement port,
    /// which DiGiCo's own software may also listen on).
    private static func openUDPSocket(port: UInt16, sharedPort: Bool) -> Result<Int32, SocketFailure> {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            return .failure(SocketFailure(message: "Couldn't open a UDP socket (\(String(cString: strerror(errno))))."))
        }
        if sharedPort {
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = port.bigEndian
        local.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &local) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let reason = errno == EADDRINUSE
                ? "Port \(port) is already in use on this \(DiGiCoIPadShareController.thisDevice)."
                : "Couldn't listen on port \(port) (\(String(cString: strerror(errno))))."
            close(fd)
            return .failure(SocketFailure(message: reason))
        }
        // Non-blocking, so the drain loop returns when the queue is empty instead of
        // parking the relay queue in recvfrom().
        let flags = fcntl(fd, F_GETFL, 0)
        if flags != -1 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        return .success(fd)
    }

    private static func send(_ data: Data, fd: Int32, to address: sockaddr_in) {
        var address = address
        _ = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// An IPv4 literal (no DNS lookups: console and iPad addresses are typed as IPs).
    static func ipv4Address(host: String, port: UInt16) -> sockaddr_in? {
        let trimmed = OSCRawPacketTaps.normalizedHost(host)
        var addr = in_addr()
        guard !trimmed.isEmpty, inet_pton(AF_INET, trimmed, &addr) == 1 else { return nil }
        var result = sockaddr_in()
        result.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        result.sin_family = sa_family_t(AF_INET)
        result.sin_port = port.bigEndian
        result.sin_addr = addr
        return result
    }

    static func string(for address: in_addr) -> String {
        var address = address
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else { return "" }
        return String(cString: buffer)
    }
}

// MARK: - Controller

/// Runs one `DiGiCoOSCHub` for each enabled DiGiCo console whose iPad sharing is on, keeps a
/// listener open on each console's Receive Port, and keeps this Mac from idle-sleeping while
/// any relay runs (an asleep Mac would cut the iPad off from the console).
///
/// Meter code subscribes through `setRelayMeterAddresses(_:for:)` and gets values from
/// `setMeterHandler(_:)`. Both only apply while that console's relay runs
/// (`isRelaying(_:)`); without a relay, Relay owns the Pad slot alone and can request meters
/// from the console directly.
@MainActor
final class DiGiCoIPadShareController: ObservableObject {
    static let shared = DiGiCoIPadShareController()

    /// Bumped whenever settings or running relays change, so views refresh.
    @Published private(set) var revision = 0

    /// Relay's meter values for a console, keyed by meter address. Called on the OSC receive
    /// queue, never the main thread.
    typealias MeterHandler = @Sendable (_ deviceId: UUID, _ values: [String: Double]) -> Void

    private let defaults: UserDefaults
    private let registry = HubRegistry()
    private var hubs: [UUID: DiGiCoOSCHub] = [:]
    private var meterAddresses: [UUID: [String]] = [:]
    private var meterHandler: MeterHandler?
    private var devicesCancellable: AnyCancellable?
    private var foregroundCancellable: AnyCancellable?
    /// True while this relay has turned the iPad’s idle timer off.
    private var keepsScreenAwake = false
    private var tapID: UUID?
    private var sleepActivity: NSObjectProtocol?
    private static let listenerOwner = "digico-ipad-share"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Start following the device list. Safe to call more than once.
    func start() {
        guard devicesCancellable == nil else { return }
        devicesCancellable = ExternalDevicesStore.shared.$devices
            .sink { [weak self] devices in
                // `$devices` publishes before the property changes; use the new value given.
                self?.reconcile(devices: devices)
            }
        #if os(iOS)
        // iPadOS pauses Relay in the background and can take its sockets back, so the
        // relay starts again from scratch when Relay returns to the front.
        foregroundCancellable = NotificationCenter.default
            .publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.restartAll() }
            }
        #endif
    }

    /// "Mac" or "iPad", for text about the computer Relay runs on.
    nonisolated static var thisDevice: String {
        #if os(iOS)
        "iPad"
        #else
        "Mac"
        #endif
    }

    /// Stops every running relay and starts the ones still wanted again.
    func restartAll() {
        guard !hubs.isEmpty else { return }
        for hub in hubs.values { hub.stop() }
        hubs.removeAll()
        reconcile(devices: ExternalDevicesStore.shared.devices)
    }

    func settings(for deviceId: UUID) -> DiGiCoIPadShareSettings {
        DiGiCoIPadShareSettings.load(deviceId: deviceId, defaults: defaults)
    }

    func setSettings(_ settings: DiGiCoIPadShareSettings, for deviceId: UUID) {
        DiGiCoIPadShareSettings.save(settings, deviceId: deviceId, defaults: defaults)
        reconcile(devices: ExternalDevicesStore.shared.devices)
    }

    func stats(for deviceId: UUID) -> DiGiCoOSCHub.Stats? {
        hubs[deviceId]?.currentStats
    }

    func isRelaying(_ deviceId: UUID) -> Bool {
        hubs[deviceId]?.currentStats.state == .running
    }

    /// Names of the consoles whose iPad relay is running, sorted, for the quit warning.
    func relayingConsoleNames(devices: [ExternalDeviceConfig]? = nil) -> [String] {
        (devices ?? ExternalDevicesStore.shared.devices)
            .filter { isRelaying($0.id) }
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { $0.isEmpty ? "DiGiCo console" : $0 }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Title and message for the alert shown when quitting Relay cuts off a shared iPad, or
    /// nil when nothing is shared.
    static func quitWarning(consoleNames: [String]) -> (title: String, message: String)? {
        guard !consoleNames.isEmpty else { return nil }
        let consoles: String
        switch consoleNames.count {
        case 1: consoles = consoleNames[0]
        case 2: consoles = "\(consoleNames[0]) and \(consoleNames[1])"
        default: consoles = consoleNames.dropLast().joined(separator: ", ") + ", and " + consoleNames.last!
        }
        let ipads = consoleNames.count == 1 ? "The DiGiCo iPad" : "Each DiGiCo iPad"
        return (
            title: "Quit Relay while sharing \(consoles) with a DiGiCo iPad?",
            message: "\(ipads) connects to the console through this Mac. If Relay quits, the iPad loses the console until it's switched back to a direct connection."
        )
    }

    func setRelayMeterAddresses(_ addresses: [String], for deviceId: UUID) {
        meterAddresses[deviceId] = addresses.isEmpty ? nil : addresses
        hubs[deviceId]?.setRelayMeterAddresses(addresses)
    }

    func setMeterHandler(_ handler: MeterHandler?) {
        meterHandler = handler
        for (id, hub) in hubs { attachMeterHandler(to: hub, deviceId: id) }
    }

    static func isDiGiCoConsole(_ device: ExternalDeviceConfig) -> Bool {
        guard device.kind == .audioConsole, let id = device.consoleModelIdentifier else { return false }
        return AudioConsoleModel.from(identifier: id) == .digico
    }

    /// The hub configuration a device should run with, or nil when it shouldn't relay.
    func desiredConfiguration(for device: ExternalDeviceConfig) -> DiGiCoOSCHub.Configuration? {
        guard Self.isDiGiCoConsole(device), device.isEnabled else { return nil }
        let host = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        let settings = settings(for: device.id)
        guard settings.isEnabled,
              settings.problem(consoleReplyPort: DiGiCoConsoleSyncService.consoleReplyPort(for: device)) == nil
        else { return nil }
        return DiGiCoOSCHub.Configuration(
            consoleHost: host,
            consolePort: device.port > 0 ? device.port : 9000,
            ipadHost: settings.ipadHost.trimmingCharacters(in: .whitespacesAndNewlines),
            relayListenPort: settings.relayListenPort,
            ipadListenPort: settings.ipadListenPort,
            announcesToIPad: settings.announcesToIPad
        )
    }

    func reconcile(devices: [ExternalDeviceConfig]) {
        var desired: [UUID: DiGiCoOSCHub.Configuration] = [:]
        var replyPorts: Set<UInt16> = []
        for device in devices {
            if let config = desiredConfiguration(for: device) {
                desired[device.id] = config
                replyPorts.insert(DiGiCoConsoleSyncService.consoleReplyPort(for: device))
            }
        }

        for (id, hub) in hubs where desired[id] != hub.configuration {
            hub.stop()
            hubs.removeValue(forKey: id)
        }
        for (id, config) in desired where hubs[id] == nil {
            let hub = DiGiCoOSCHub(configuration: config)
            attachMeterHandler(to: hub, deviceId: id)
            hub.setRelayMeterAddresses(meterAddresses[id] ?? [])
            hub.start()
            hubs[id] = hub
        }

        registry.set(Array(hubs.values))
        OSCManager.shared.setAuxiliaryListeningPorts(replyPorts, owner: Self.listenerOwner)

        let anyRunning = hubs.values.contains { $0.currentStats.state == .running }
        if !anyRunning {
            if let id = tapID {
                OSCRawPacketTaps.shared.remove(id)
                tapID = nil
            }
            if let activity = sleepActivity {
                ProcessInfo.processInfo.endActivity(activity)
                sleepActivity = nil
            }
            #if os(iOS)
            if keepsScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = false
                keepsScreenAwake = false
            }
            #endif
        } else {
            if tapID == nil {
                let registry = self.registry
                tapID = OSCRawPacketTaps.shared.add { data, remoteHost, _, _ in
                    registry.ingest(data, fromHost: remoteHost)
                }
            }
            if sleepActivity == nil {
                sleepActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.idleSystemSleepDisabled],
                    reason: "Relaying a DiGiCo iPad to the console"
                )
            }
            #if os(iOS)
            // The idle timer would lock the screen, and iPadOS then pauses Relay.
            if !keepsScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = true
                keepsScreenAwake = true
            }
            #endif
        }
        revision += 1
    }

    private func attachMeterHandler(to hub: DiGiCoOSCHub, deviceId: UUID) {
        guard let handler = meterHandler else {
            hub.setMeterHandler(nil)
            return
        }
        hub.setMeterHandler { values in handler(deviceId, values) }
    }

    /// Thread-safe list of running hubs for the OSC receive queue.
    private nonisolated final class HubRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var hubs: [DiGiCoOSCHub] = []

        func set(_ hubs: [DiGiCoOSCHub]) {
            lock.withLock { self.hubs = hubs }
        }

        func ingest(_ data: Data, fromHost host: String) {
            let current = lock.withLock { hubs }
            for hub in current {
                hub.ingestConsolePacket(data, fromHost: host)
            }
        }
    }
}
