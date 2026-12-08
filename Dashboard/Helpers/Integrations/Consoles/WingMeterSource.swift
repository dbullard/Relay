import Foundation
import Network
import os

// MARK: - Protocol

/// Behringer WING meter messages, from Patrick-Gilles Maillot's *WING Remote Protocols*
/// (V3.0.5-1, pp. 82–87; unofficial, Behringer-assisted), as summarised and partly checked on a
/// WING (FW 2.0) by RTA in Japan (`wing-routing-monitor`, `docs/wing-protocol.md`).
///
/// - Meters are asked for on the native binary protocol, TCP 2222, logical channel 3
///   (`df d3`): declare a UDP port (`d3 <port>`), then request a report
///   (`d4 <id> dc <type> <0-based indices…> de`). Re-sending `d4 <id>` keeps the report going;
///   it lapses after 5 s, and the TCP link drops after 10 s with no traffic.
/// - The console sends `<id> <int16…>` (big-endian, 1/256 dB) by UDP to the declared port on the
///   requesting machine, about 20 times a second.
/// - Type `0xa0` (channels 1–40) gives 8 values per channel: input L, input R, output L,
///   output R, gate key, gate gain, dynamics key, dynamics gain.
/// - Gate and compressor on/off and gate range are read over OSC (UDP 2223); a read returns
///   the display string, the normalised value and the real value.
///
/// Levels are checked on hardware by RTA in Japan. **The gate and dynamics gain scale is not**:
/// see `reductionDB(fromRaw:)`.
nonisolated enum WingMeterProtocol {
    static let nativePort: UInt16 = 2222
    static let oscPort: UInt16 = 2223
    static let channelCount = 40
    static let valuesPerChannel = 8
    /// Relay's report id ("RELY"). Chosen so no byte is 0xdf.
    static let reportID: UInt32 = 0x5245_4C59
    /// Reports lapse after 5 s; the TCP link after 10 s idle.
    static let renewInterval: TimeInterval = 3
    static let switchPollInterval: TimeInterval = 2
    static let gateRangePollEvery = 4
    /// Levels at or below this read as silence.
    static let floorDB: Float = -90

    static let channelType: UInt8 = 0xa0

    // Native-protocol tokens on channel 3.
    private static let escape: UInt8 = 0xdf
    private static let selectMeterChannel: [UInt8] = [0xdf, 0xd3]
    private static let tokenUDPPort: UInt8 = 0xd3
    private static let tokenReportID: UInt8 = 0xd4
    private static let tokenCollectionStart: UInt8 = 0xdc
    private static let tokenCollectionEnd: UInt8 = 0xde

    /// Escapes channel data: a 0xdf followed by 0xd0–0xde, or at the very end, gets 0xde after
    /// it, so the console doesn't read it as a channel switch.
    static func escaped(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(data.count + 4)
        for (index, byte) in data.enumerated() {
            out.append(byte)
            guard byte == escape else { continue }
            let next = index + 1 < data.count ? data[index + 1] : nil
            if let next, (0xd0...0xde).contains(next) {
                out.append(0xde)
            } else if next == nil {
                out.append(0xde)
            }
        }
        return out
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
    }

    /// Tells the console which UDP port on this machine gets the meters.
    static func declarePortMessage(_ port: UInt16) -> Data {
        Data(selectMeterChannel + escaped([tokenUDPPort, UInt8(port >> 8), UInt8(port & 0xff)]))
    }

    /// Asks for the 8 meter values of each channel in `indices` (0-based) under `reportID`;
    /// by default every channel.
    static func requestMessage(reportID: UInt32 = reportID, indices: [Int] = Array(0..<channelCount)) -> Data {
        var body: [UInt8] = [tokenReportID] + bigEndian(reportID) + [tokenCollectionStart, channelType]
        body += indices.map { UInt8(clamping: $0) }
        body.append(tokenCollectionEnd)
        return Data(selectMeterChannel + escaped(body))
    }

    /// Keeps the report going.
    static func renewMessage(reportID: UInt32 = reportID) -> Data {
        Data(selectMeterChannel + escaped([tokenReportID] + bigEndian(reportID)))
    }

    /// The raw values of a meter report with `reportID`, or nil for any other packet.
    static func parseReport(_ packet: Data, reportID: UInt32 = reportID) -> [Int16]? {
        let bytes = [UInt8](packet)
        guard bytes.count >= 6, bytes[0..<4].elementsEqual(bigEndian(reportID)) else { return nil }
        var values: [Int16] = []
        values.reserveCapacity((bytes.count - 4) / 2)
        var offset = 4
        while offset + 1 < bytes.count {
            values.append(Int16(bitPattern: UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])))
            offset += 2
        }
        return values
    }

    /// 1/256 dB to dBFS, clamped at `floorDB`.
    static func dbfs(fromRaw raw: Int16) -> Float {
        max(floorDB, Float(raw) / 256)
    }

    /// dB of gain reduction from a gate or dynamics gain value. **Unverified:** RTA in Japan's
    /// summary of Maillot's table says these are in 1/256 units with 1.0 (256) meaning 20 dB of
    /// reduction, so 1 raw step is 20/256 dB. Check on a WING before trusting the numbers.
    static func reductionDB(fromRaw raw: Int16) -> Float {
        Float(abs(Int(raw))) / 256 * 20
    }

    // MARK: OSC

    enum Section: String, CaseIterable, Sendable {
        case gate
        case dynamics = "dyn"
    }

    static func switchAddress(channel: Int, section: Section) -> String {
        "/ch/\(channel)/\(section.rawValue)/on"
    }

    static func gateRangeAddress(channel: Int) -> String {
        "/ch/\(channel)/gate/range"
    }

    /// An OSC read: the address and an empty type tag.
    static func queryMessage(_ address: String) -> Data {
        paddedString(address) + paddedString(",")
    }

    enum ParameterReply: Equatable, Sendable {
        case switchState(channel: Int, section: Section, isOn: Bool)
        case gateRange(channel: Int, rangeDB: Float)
    }

    /// Reads `/ch/N/gate/on`, `/ch/N/dyn/on` and `/ch/N/gate/range` replies, in the read form
    /// (`,sfi`/`,sff`: display, normalised, real) or the event form (`,i`/`,f`). Uses the last
    /// number, the real value.
    static func parseParameterReply(_ packet: Data) -> ParameterReply? {
        let bytes = [UInt8](packet)
        guard let (address, afterAddress) = readString(bytes, at: 0), address.hasPrefix("/ch/") else { return nil }
        let parts = address.split(separator: "/")
        guard parts.count == 4, let channel = Int(parts[1]), (1...channelCount).contains(channel),
              let (tags, afterTags) = readString(bytes, at: afterAddress), tags.hasPrefix(",")
        else { return nil }
        var offset = afterTags
        var lastNumber: Float?
        for tag in tags.dropFirst() {
            switch tag {
            case "s":
                guard let (_, next) = readString(bytes, at: offset) else { return nil }
                offset = next
            case "i", "f":
                guard offset + 4 <= bytes.count else { return nil }
                let raw = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                    | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
                lastNumber = tag == "i" ? Float(Int32(bitPattern: raw)) : Float(bitPattern: raw)
                offset += 4
            default:
                return nil
            }
        }
        guard let value = lastNumber else { return nil }
        switch (parts[2], parts[3]) {
        case ("gate", "on"): return .switchState(channel: channel, section: .gate, isOn: value >= 0.5)
        case ("dyn", "on"): return .switchState(channel: channel, section: .dynamics, isOn: value >= 0.5)
        case ("gate", "range"): return .gateRange(channel: channel, rangeDB: value)
        default: return nil
        }
    }

    private static func paddedString(_ string: String) -> Data {
        var data = Data(string.utf8)
        data.append(0)
        while data.count % 4 != 0 { data.append(0) }
        return data
    }

    private static func readString(_ bytes: [UInt8], at offset: Int) -> (String, Int)? {
        guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0) else { return nil }
        return (String(decoding: bytes[offset..<end], as: UTF8.self), (end + 4) & ~3)
    }
}

// MARK: - Source

/// Reads input meters, and compressor and gate activity, from one WING.
///
/// Holds one TCP connection to the native port for the meter request (renewed every 3 s, which
/// also keeps the link alive) and one UDP socket on an ephemeral port. The console sends the
/// meters to that port, and the source sends its read-only OSC queries (gate and compressor
/// on/off every 2 s, gate range every 8 s, only for shown channels and only while compressor
/// and gate are shown) from it, so the replies arrive there too. It doesn't use OSC event
/// subscriptions: the console allows only one subscriber at a time.
nonisolated final class WingMeterSource: @unchecked Sendable {
    typealias Frame = ConsoleMeterFrame

    let host: String

    private let log = Logger(subsystem: "com.relay.console-meters", category: "WING")
    private let queue = DispatchQueue(label: "com.relay.console-meters.wing", qos: .userInitiated)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var frame: Frame?
    private var failure: String?
    private var wantedChannels: [Int] = Array(1...WingMeterProtocol.channelCount)
    private var readsDynamics = false
    private var dynamicsOnByChannel: [Int: Bool] = [:]
    private var gateOnByChannel: [Int: Bool] = [:]
    private var gateRangeByChannel: [Int: Float] = [:]

    // Only used on `queue`.
    private var running = false
    private var tcp: NWConnection?
    private var udpSocket: Int32 = -1
    private var udpReadSource: DispatchSourceRead?
    private var udpPort: UInt16 = 0
    private var consoleAddress: sockaddr_in?
    private var renewTimer: DispatchSourceTimer?
    private var switchTimer: DispatchSourceTimer?
    private var switchPollCount = 0
    private var reconnect: DispatchWorkItem?

    init(host: String) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    deinit {
        tcp?.cancel()
        renewTimer?.cancel()
        switchTimer?.cancel()
        udpReadSource?.cancel()
    }

    var latestFrame: Frame? { lock.withLock { frame } }
    var failureReason: String? { lock.withLock { failure } }

    func start() {
        queue.async { self.startOnQueue() }
    }

    func stop() {
        queue.async { self.stopOnQueue() }
    }

    private func setFailure(_ message: String?) {
        lock.withLock { failure = message }
    }

    private func startOnQueue() {
        stopOnQueue()
        running = true
        guard !host.isEmpty else {
            setFailure("This console has no IP address.")
            return
        }
        guard let address = Self.resolveIPv4(host) else {
            setFailure("Couldn't find \(host) on the network.")
            scheduleReconnect()
            return
        }
        consoleAddress = address
        guard openUDPSocket() else {
            setFailure("Couldn't open a port for WING meters.")
            return
        }
        setFailure(nil)
        connectTCP()

        let renew = DispatchSource.makeTimerSource(queue: queue)
        renew.schedule(
            deadline: .now() + WingMeterProtocol.renewInterval,
            repeating: WingMeterProtocol.renewInterval,
            leeway: .milliseconds(200)
        )
        renew.setEventHandler { [weak self] in self?.sendTCP(WingMeterProtocol.renewMessage()) }
        renew.resume()
        renewTimer = renew

        let poll = DispatchSource.makeTimerSource(queue: queue)
        poll.schedule(
            deadline: .now() + WingMeterProtocol.switchPollInterval,
            repeating: WingMeterProtocol.switchPollInterval,
            leeway: .milliseconds(100)
        )
        poll.setEventHandler { [weak self] in
            guard let self else { return }
            self.switchPollCount += 1
            self.sendSwitchQueries(includingRanges: self.switchPollCount % WingMeterProtocol.gateRangePollEvery == 0)
        }
        poll.resume()
        switchTimer = poll
        sendSwitchQueries(includingRanges: true)
    }

    private func stopOnQueue() {
        running = false
        reconnect?.cancel()
        reconnect = nil
        renewTimer?.cancel()
        renewTimer = nil
        switchTimer?.cancel()
        switchTimer = nil
        switchPollCount = 0
        tcp?.stateUpdateHandler = nil
        tcp?.cancel()
        tcp = nil
        udpReadSource?.cancel()  // closes the socket
        udpReadSource = nil
        udpSocket = -1
        udpPort = 0
        consoleAddress = nil
        lock.withLock {
            frame = nil
            dynamicsOnByChannel = [:]
            gateOnByChannel = [:]
            gateRangeByChannel = [:]
        }
    }

    /// Tries again in 3 s after the console goes away (reboot, cable).
    private func scheduleReconnect() {
        guard running, reconnect == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.reconnect = nil
            self.startOnQueue()
        }
        reconnect = work
        queue.asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: TCP

    private func connectTCP() {
        guard let port = NWEndpoint.Port(rawValue: WingMeterProtocol.nativePort) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.tcp === connection else { return }
            switch state {
            case .ready:
                self.setFailure(nil)
                self.sendTCP(WingMeterProtocol.declarePortMessage(self.udpPort))
                self.sendTCP(WingMeterProtocol.requestMessage())
            case .failed(let error):
                self.setFailure("Couldn't reach \(self.host): \(error.localizedDescription)")
                self.log.error("WING meter link failed: \(error.localizedDescription, privacy: .public)")
                self.scheduleReconnect()
            case .waiting(let error):
                self.setFailure("Waiting for the network: \(error.localizedDescription)")
            default:
                break
            }
        }
        tcp = connection
        drain(connection)
        connection.start(queue: queue)
    }

    /// Reads and drops whatever the console sends on the native link, so its buffer never fills.
    private func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, isComplete, error in
            guard let self, self.tcp === connection else { return }
            if isComplete || error != nil {
                self.setFailure("\(self.host) closed the meter link.")
                self.scheduleReconnect()
                return
            }
            self.drain(connection)
        }
    }

    private func sendTCP(_ data: Data) {
        guard let tcp, tcp.state == .ready else { return }
        tcp.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: UDP

    private func openUDPSocket() -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard bound == 0, named == 0 else {
            close(fd)
            return false
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        udpSocket = fd
        udpPort = UInt16(bigEndian: local.sin_port)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readUDP() }
        source.setCancelHandler { close(fd) }
        source.resume()
        udpReadSource = source
        return true
    }

    private func readUDP() {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(udpSocket, raw.baseAddress, raw.count, 0, $0, &length)
                    }
                }
            }
            guard count > 0 else { return }
            // Only packets from the console.
            guard from.sin_addr.s_addr == consoleAddress?.sin_addr.s_addr else { continue }
            ingest(Data(buffer[0..<count]))
        }
    }

    private func sendUDP(_ data: Data) {
        guard udpSocket >= 0, var destination = consoleAddress else { return }
        destination.sin_port = WingMeterProtocol.oscPort.bigEndian
        _ = data.withUnsafeBytes { raw in
            withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(udpSocket, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// Sends the OSC reads for every shown channel, 8 at a time every 2 ms: the console can
    /// drop a large burst.
    private func sendSwitchQueries(includingRanges: Bool) {
        let (channels, reads) = lock.withLock { (wantedChannels, readsDynamics) }
        guard reads, udpSocket >= 0 else { return }
        var messages: [Data] = []
        for channel in channels {
            for section in WingMeterProtocol.Section.allCases {
                messages.append(WingMeterProtocol.queryMessage(WingMeterProtocol.switchAddress(channel: channel, section: section)))
            }
            if includingRanges {
                messages.append(WingMeterProtocol.queryMessage(WingMeterProtocol.gateRangeAddress(channel: channel)))
            }
        }
        sendPaced(messages, from: 0)
    }

    private func sendPaced(_ messages: [Data], from start: Int) {
        guard start < messages.count, udpSocket >= 0 else { return }
        let end = min(messages.count, start + 8)
        for message in messages[start..<end] { sendUDP(message) }
        guard end < messages.count else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in self?.sendPaced(messages, from: end) }
    }

    // MARK: Parsing

    /// Takes in one UDP packet from the console. Internal so tests can feed it.
    func ingest(_ data: Data, at date: Date = Date()) {
        if let values = WingMeterProtocol.parseReport(data) {
            lock.withLock { frame = makeFrame(from: values, at: date) }
            return
        }
        guard let reply = WingMeterProtocol.parseParameterReply(data) else { return }
        lock.withLock {
            switch reply {
            case .switchState(let channel, .dynamics, let isOn): dynamicsOnByChannel[channel] = isOn
            case .switchState(let channel, .gate, let isOn): gateOnByChannel[channel] = isOn
            case .gateRange(let channel, let rangeDB): gateRangeByChannel[channel] = rangeDB
            }
        }
    }

    /// Call with `lock` held.
    private func makeFrame(from values: [Int16], at date: Date) -> Frame {
        let stride = WingMeterProtocol.valuesPerChannel
        let count = min(WingMeterProtocol.channelCount, values.count / stride)
        var levels: [Float] = []
        var dynamics: [ConsoleChannelDynamics] = []
        levels.reserveCapacity(count)
        for index in 0..<count {
            let base = index * stride
            let channel = index + 1
            levels.append(max(WingMeterProtocol.dbfs(fromRaw: values[base]), WingMeterProtocol.dbfs(fromRaw: values[base + 1])))
            guard readsDynamics else { continue }
            var result = ConsoleChannelDynamics()
            if dynamicsOnByChannel[channel] == true {
                result.gainReductionDB = WingMeterProtocol.reductionDB(fromRaw: values[base + 7])
            }
            if gateOnByChannel[channel] == true {
                let attenuation = WingMeterProtocol.reductionDB(fromRaw: values[base + 5])
                let range = gateRangeByChannel[channel] ?? 60
                result.gateAttenuationDB = attenuation >= range - 1 ? ConsoleChannelDynamics.gateShut : attenuation
            }
            dynamics.append(result)
        }
        return Frame(levelsDB: levels, receivedAt: date, dynamics: dynamics)
    }

    private static func resolveIPv4(_ host: String) -> sockaddr_in? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }
        guard let address = first.pointee.ai_addr else { return nil }
        return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
    }
}

extension WingMeterSource: ConsoleMeterSource {
    var staleAfter: TimeInterval { ConsoleMeterDisplay.staleAfter }

    /// Every channel's meters always come; the channels only limit the OSC reads.
    func setChannels(_ channels: [Int]) {
        let valid = channels.filter { (1...WingMeterProtocol.channelCount).contains($0) }
        let changed = lock.withLock { () -> Bool in
            guard valid != wantedChannels else { return false }
            wantedChannels = valid
            return true
        }
        if changed { queue.async { self.sendSwitchQueries(includingRanges: true) } }
    }

    func setReadsDynamics(_ reads: Bool) {
        let changed = lock.withLock { () -> Bool in
            guard reads != readsDynamics else { return false }
            readsDynamics = reads
            if !reads {
                dynamicsOnByChannel = [:]
                gateOnByChannel = [:]
                gateRangeByChannel = [:]
            }
            return true
        }
        if changed && reads { queue.async { self.sendSwitchQueries(includingRanges: true) } }
    }
}
