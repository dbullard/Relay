import Foundation
import Network
import os

// MARK: - Protocol

/// X32/M32 meter messages, from Patrick-Gilles Maillot's *Unofficial X32/M32 OSC Remote
/// Protocol* (v4.02, pp. 16–19).
///
/// - Request: `/meters ,siii /meters/1 0 0 <time_factor>`. The console then sends `/meters/1`
///   every 50 ms × time_factor for about 10 s, to the IP and port the request came from.
///   Re-sending the request before then keeps it going. Nothing on the console changes.
///   Checked on a real X32 (Choir Room, 2026-12-07): `,si /meters/1 2` ignores the 2 and runs
///   at 20 Hz; `,siii /meters/1 0 0 2` runs at 10 Hz.
/// - Reply: `/meters/1 ,b <blob>`. Inside the blob: a little-endian int32 count, then that
///   many little-endian float32 levels (linear, 1.0 = 0 dBFS). `/meters/1` holds 32 input
///   levels, then 32 gate and 32 dynamics gain-reduction values.
nonisolated enum X32MeterProtocol {
    static let consolePort: UInt16 = 10023
    /// `/meters/1`: inputs 1–32, gate GR 1–32, dynamics GR 1–32.
    static let inputBank = 1
    static let inputChannelCount = 32
    /// 2 → one reply every 100 ms (10 Hz).
    static let defaultTimeFactor: Int32 = 2
    /// The console stops after about 10 s, so renew well before that.
    static let renewInterval: TimeInterval = 8
    /// Levels at or below this read as silence.
    static let floorDB: Float = -90
    /// Without `/xremote` the console doesn't push changes, so Relay asks for each shown
    /// channel's gate and compressor on/off this often while compressor and gate are shown.
    static let switchPollInterval: TimeInterval = 2
    /// Gate ranges are asked for on every this-many-th poll: they rarely change.
    static let gateRangePollEvery = 4

    /// A channel's gate or compressor (the X32 calls it "dyn").
    enum Section: String, CaseIterable, Sendable {
        case gate
        case dynamics = "dyn"
    }

    /// `/ch/NN/gate/on` or `/ch/NN/dyn/on` (`,i` 0/1).
    static func switchAddress(channel: Int, section: Section) -> String {
        String(format: "/ch/%02d/%@/on", channel, section.rawValue)
    }

    /// `/ch/NN/gate/range` (`,f` 0–1 for 3–60 dB).
    static func gateRangeAddress(channel: Int) -> String {
        String(format: "/ch/%02d/gate/range", channel)
    }

    /// A query: the address alone. The console answers with its current value.
    static func queryMessage(_ address: String) -> Data {
        paddedString(address)
    }

    /// What a parameter reply says, or nil for anything else.
    enum ParameterReply: Equatable, Sendable {
        case switchState(channel: Int, section: Section, isOn: Bool)
        case gateRange(channel: Int, rangeDB: Float)
    }

    static func parseParameterReply(_ packet: Data) -> ParameterReply? {
        let bytes = [UInt8](packet)
        guard let (address, afterAddress) = readString(bytes, at: 0), address.hasPrefix("/ch/") else { return nil }
        let parts = address.split(separator: "/")
        guard parts.count == 4, let channel = Int(parts[1]), (1...inputChannelCount).contains(channel),
              let (tags, afterTags) = readString(bytes, at: afterAddress), afterTags + 4 <= bytes.count
        else { return nil }
        let raw = readUInt32(bytes, at: afterTags, bigEndian: true)
        let value: Float
        switch tags {
        case ",i": value = Float(Int32(bitPattern: raw))
        case ",f": value = Float(bitPattern: raw)
        default: return nil
        }
        switch (parts[2], parts[3]) {
        case ("gate", "on"): return .switchState(channel: channel, section: .gate, isOn: value >= 0.5)
        case ("dyn", "on"): return .switchState(channel: channel, section: .dynamics, isOn: value >= 0.5)
        case ("gate", "range"):
            guard tags == ",f" else { return nil }
            return .gateRange(channel: channel, rangeDB: 3 + 57 * min(1, max(0, value)))
        default: return nil
        }
    }

    /// dB of gain reduction from a `/meters/1` gate or dynamics value, read as a linear gain
    /// (1.0 = no reduction).
    static func reductionDB(fromLinearGain value: Float) -> Float {
        guard value.isFinite, value > 0 else { return 120 }
        return max(0, -20 * log10(min(1, value)))
    }

    static func subscribeMessage(bank: Int = inputBank, timeFactor: Int32 = defaultTimeFactor) -> Data {
        var data = Data()
        data.append(paddedString("/meters"))
        data.append(paddedString(",siii"))
        data.append(paddedString("/meters/\(bank)"))
        for value in [Int32(0), Int32(0), timeFactor] {
            var bigEndian = value.bigEndian
            withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// The bank number and levels of a `/meters/N` reply, or nil for any other packet.
    static func parseReply(_ packet: Data) -> (bank: Int, levels: [Float])? {
        let bytes = [UInt8](packet)
        guard let (address, afterAddress) = readString(bytes, at: 0),
              address.hasPrefix("/meters/"),
              let bank = Int(address.dropFirst("/meters/".count)),
              let (tags, afterTags) = readString(bytes, at: afterAddress),
              tags.hasPrefix(",b"),
              afterTags + 4 <= bytes.count
        else { return nil }

        let blobSize = Int(readUInt32(bytes, at: afterTags, bigEndian: true))
        let blobStart = afterTags + 4
        guard blobSize >= 4, blobStart + blobSize <= bytes.count else { return nil }

        let declared = Int(readUInt32(bytes, at: blobStart, bigEndian: false))
        let available = (blobSize - 4) / 4
        let count = min(declared, available)
        var levels: [Float] = []
        levels.reserveCapacity(count)
        var offset = blobStart + 4
        for _ in 0..<count {
            levels.append(Float(bitPattern: readUInt32(bytes, at: offset, bigEndian: false)))
            offset += 4
        }
        return (bank, levels)
    }

    /// Linear level (1.0 = 0 dBFS) to dBFS, clamped at `floorDB`.
    static func dbfs(fromLinear value: Float) -> Float {
        guard value.isFinite, value > 0 else { return floorDB }
        return max(floorDB, 20 * log10(value))
    }

    private static func paddedString(_ string: String) -> Data {
        var data = Data(string.utf8)
        data.append(0)
        while data.count % 4 != 0 { data.append(0) }
        return data
    }

    /// An OSC string at `offset`, and the offset after its padding.
    private static func readString(_ bytes: [UInt8], at offset: Int) -> (String, Int)? {
        guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0) else { return nil }
        let string = String(decoding: bytes[offset..<end], as: UTF8.self)
        return (string, (end + 4) & ~3)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int, bigEndian: Bool) -> UInt32 {
        let b0 = UInt32(bytes[offset]), b1 = UInt32(bytes[offset + 1])
        let b2 = UInt32(bytes[offset + 2]), b3 = UInt32(bytes[offset + 3])
        return bigEndian
            ? (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
            : (b3 << 24) | (b2 << 16) | (b1 << 8) | b0
    }
}

// MARK: - Source

/// Reads input meters from one X32/M32.
///
/// It owns its own UDP socket (an ephemeral local port), so meter replies never reach the
/// command client's socket or its name-sync receive loop. It sends the `/meters` request,
/// renewed every 8 s, and, while compressor and gate are shown, read-only queries for each
/// shown channel's gate and compressor on/off every 2 s (and gate range every 8 s). It
/// doesn't use `/xremote` (the console allows only a few `/xremote` clients), so it can't
/// rely on the console pushing changes. Packets are parsed on its own queue; the newest frame
/// overwrites the last one, and `ConsoleMeterHub` reads it at display rate.
nonisolated final class X32MeterSource: @unchecked Sendable {
    typealias Frame = ConsoleMeterFrame

    let host: String

    private let log = Logger(subsystem: "com.relay.console-meters", category: "X32")
    private let queue = DispatchQueue(label: "com.relay.console-meters.x32", qos: .userInitiated)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var frame: Frame?
    private var failure: String?
    private var wantedChannels: [Int] = Array(1...X32MeterProtocol.inputChannelCount)
    private var readsDynamics = false
    private var dynamicsOnByChannel: [Int: Bool] = [:]
    private var gateOnByChannel: [Int: Bool] = [:]
    private var gateRangeByChannel: [Int: Float] = [:]

    // Only used on `queue`.
    private var connection: NWConnection?
    private var renewTimer: DispatchSourceTimer?
    private var switchTimer: DispatchSourceTimer?
    private var switchPollCount = 0

    init(host: String) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    deinit {
        connection?.cancel()
        renewTimer?.cancel()
        switchTimer?.cancel()
    }

    var latestFrame: Frame? { lock.withLock { frame } }
    /// Why the socket couldn't be used, or nil.
    var failureReason: String? { lock.withLock { failure } }

    func start() {
        queue.async { self.startOnQueue() }
    }

    func stop() {
        queue.async { self.stopOnQueue() }
    }

    private func startOnQueue() {
        stopOnQueue()
        guard !host.isEmpty, let port = NWEndpoint.Port(rawValue: X32MeterProtocol.consolePort) else {
            lock.withLock { failure = "This console has no IP address." }
            return
        }
        lock.withLock { failure = nil }

        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .udp)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.withLock { self.failure = nil }
                self.sendSubscribe()
                self.sendSwitchQueries(includingRanges: true)
            case .failed(let error):
                self.lock.withLock { self.failure = "Couldn't reach \(self.host): \(error.localizedDescription)" }
                self.log.error("X32 meter socket failed: \(error.localizedDescription, privacy: .public)")
            case .waiting(let error):
                self.lock.withLock { self.failure = "Waiting for the network: \(error.localizedDescription)" }
            default:
                break
            }
        }
        self.connection = connection
        receive(on: connection)
        connection.start(queue: queue)

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + X32MeterProtocol.renewInterval,
            repeating: X32MeterProtocol.renewInterval,
            leeway: .milliseconds(250)
        )
        timer.setEventHandler { [weak self] in self?.sendSubscribe() }
        timer.resume()
        renewTimer = timer

        let switchTimer = DispatchSource.makeTimerSource(queue: queue)
        switchTimer.schedule(
            deadline: .now() + X32MeterProtocol.switchPollInterval,
            repeating: X32MeterProtocol.switchPollInterval,
            leeway: .milliseconds(100)
        )
        switchTimer.setEventHandler { [weak self] in
            guard let self else { return }
            self.switchPollCount += 1
            self.sendSwitchQueries(includingRanges: self.switchPollCount % X32MeterProtocol.gateRangePollEvery == 0)
        }
        switchTimer.resume()
        self.switchTimer = switchTimer
    }

    private func stopOnQueue() {
        renewTimer?.cancel()
        renewTimer = nil
        switchTimer?.cancel()
        switchTimer = nil
        switchPollCount = 0
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        lock.withLock {
            frame = nil
            dynamicsOnByChannel = [:]
            gateOnByChannel = [:]
            gateRangeByChannel = [:]
        }
    }

    private func sendSubscribe() {
        guard let connection, connection.state == .ready else { return }
        connection.send(content: X32MeterProtocol.subscribeMessage(), completion: .contentProcessed { _ in })
    }

    /// Asks for the gate and compressor on/off of every shown channel, and every few polls
    /// their gate ranges. Nothing is sent while compressor and gate aren't shown.
    private func sendSwitchQueries(includingRanges: Bool) {
        guard let connection, connection.state == .ready else { return }
        let (channels, reads) = lock.withLock { (wantedChannels, readsDynamics) }
        guard reads else { return }
        var addresses: [String] = []
        for channel in channels {
            for section in X32MeterProtocol.Section.allCases {
                addresses.append(X32MeterProtocol.switchAddress(channel: channel, section: section))
            }
            if includingRanges { addresses.append(X32MeterProtocol.gateRangeAddress(channel: channel)) }
        }
        connection.batch {
            for address in addresses {
                connection.send(content: X32MeterProtocol.queryMessage(address), completion: .contentProcessed { _ in })
            }
        }
    }

    /// Takes in one packet from the console. Internal so tests can feed it.
    func ingest(_ data: Data, at date: Date = Date()) {
        if let reply = X32MeterProtocol.parseReply(data) {
            guard reply.bank == X32MeterProtocol.inputBank else { return }
            lock.withLock { frame = makeFrame(from: reply.levels, at: date) }
            return
        }
        guard let reply = X32MeterProtocol.parseParameterReply(data) else { return }
        lock.withLock {
            switch reply {
            case .switchState(let channel, .dynamics, let isOn): dynamicsOnByChannel[channel] = isOn
            case .switchState(let channel, .gate, let isOn): gateOnByChannel[channel] = isOn
            case .gateRange(let channel, let rangeDB): gateRangeByChannel[channel] = rangeDB
            }
        }
    }

    /// Call with `lock` held.
    private func makeFrame(from values: [Float], at date: Date) -> Frame {
        let count = X32MeterProtocol.inputChannelCount
        let levels = values.prefix(count).map(X32MeterProtocol.dbfs(fromLinear:))
        guard readsDynamics, values.count >= count * 3 else { return Frame(levelsDB: levels, receivedAt: date) }
        let dynamics = (1...count).map { channel -> ConsoleChannelDynamics in
            var result = ConsoleChannelDynamics()
            if dynamicsOnByChannel[channel] == true {
                result.gainReductionDB = X32MeterProtocol.reductionDB(fromLinearGain: values[count * 2 + channel - 1])
            }
            if gateOnByChannel[channel] == true {
                let attenuation = X32MeterProtocol.reductionDB(fromLinearGain: values[count + channel - 1])
                let range = gateRangeByChannel[channel] ?? 60
                result.gateAttenuationDB = attenuation >= range - 1 ? ConsoleChannelDynamics.gateShut : attenuation
            }
            return result
        }
        return Frame(levelsDB: levels, receivedAt: date, dynamics: dynamics)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.connection === connection else { return }
            if let data { self.ingest(data) }
            if error == nil {
                self.receive(on: connection)
            }
        }
    }
}

extension X32MeterSource: ConsoleMeterSource {
    var staleAfter: TimeInterval { ConsoleMeterDisplay.staleAfter }
    /// `/meters/1` always carries all 32 inputs; the channels only limit the on/off queries.
    func setChannels(_ channels: [Int]) {
        let valid = channels.filter { (1...X32MeterProtocol.inputChannelCount).contains($0) }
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
