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
/// command client's socket or its name-sync receive loop. It sends nothing but the
/// `/meters` request, renewed every 8 s, and doesn't use `/xremote` (the console allows only
/// a few `/xremote` clients). Packets are parsed on its own queue; the newest frame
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

    // Only used on `queue`.
    private var connection: NWConnection?
    private var renewTimer: DispatchSourceTimer?

    init(host: String) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    deinit {
        connection?.cancel()
        renewTimer?.cancel()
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
    }

    private func stopOnQueue() {
        renewTimer?.cancel()
        renewTimer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        lock.withLock { frame = nil }
    }

    private func sendSubscribe() {
        guard let connection, connection.state == .ready else { return }
        connection.send(content: X32MeterProtocol.subscribeMessage(), completion: .contentProcessed { _ in })
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.connection === connection else { return }
            if let data, let reply = X32MeterProtocol.parseReply(data), reply.bank == X32MeterProtocol.inputBank {
                let inputs = reply.levels.prefix(X32MeterProtocol.inputChannelCount)
                let next = Frame(levelsDB: inputs.map(X32MeterProtocol.dbfs(fromLinear:)), receivedAt: Date())
                self.lock.withLock { self.frame = next }
            }
            if error == nil {
                self.receive(on: connection)
            }
        }
    }
}

extension X32MeterSource: ConsoleMeterSource {
    var staleAfter: TimeInterval { ConsoleMeterDisplay.staleAfter }
    /// `/meters/1` always carries all 32 inputs.
    func setChannels(_ channels: [Int]) {}
}
