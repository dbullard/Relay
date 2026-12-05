import Combine
import Foundation
import Network

/// Reads what a Yamaha console says it is on its remote control port (RCP, TCP 49280).
///
/// RCP is newline-delimited text. `devinfo productname` and `devinfo devicename` are
/// read-only queries; the replies look like `OK devinfo productname "CL5"`. Yamaha documents
/// these for its MCP1/MCP2 and amplifier remote protocols; the console replies match what
/// Bitfocus Companion's Yamaha RCP module reads from CL/QL, RIVAGE PM and DM7.
nonisolated enum YamahaScanIdentity {
    static let rcpPort: UInt16 = 49280
    /// Relay controls DM7 and RIVAGE PM over OSC on this port.
    static let oscPort: UInt16 = 49900

    /// The device name is asked for first: replies come back in order, so by the time the
    /// product name arrives the name (or its error) is already in the buffer.
    static let probe = Data("devinfo devicename\ndevinfo productname\n".utf8)

    /// The console families Relay drives; mapped to `AudioConsoleModel` on the main actor.
    enum Family: Equatable, Sendable {
        case dm7
        case rivage
        case clql
    }

    struct Identity: Equatable, Sendable {
        let family: Family
        let productName: String
        let deviceName: String?

        /// The saved device name: the console's own label when it has one.
        var displayName: String {
            if let deviceName, !deviceName.isEmpty { return deviceName }
            return "Yamaha \(productName)"
        }

        /// DM7 and RIVAGE PM are driven over OSC; CL/QL scenes go over MIDI, so the RCP port
        /// it answered on is kept for it.
        var port: UInt16 {
            family == .clql ? YamahaScanIdentity.rcpPort : YamahaScanIdentity.oscPort
        }
    }

    /// The console once its product name has arrived, or nil while waiting or when the
    /// device isn't a console Relay drives (TF, DM3, Rio, amplifiers, MCP1).
    static func identity(in buffer: Data) -> Identity? {
        let replies = devinfoReplies(in: buffer)
        guard let productName = replies["productname"], let family = family(forProductName: productName) else {
            return nil
        }
        return Identity(family: family, productName: productName, deviceName: replies["devicename"])
    }

    /// True once the product name reply (or an error for it) has arrived, whatever it said.
    static func hasProductNameAnswer(in buffer: Data) -> Bool {
        completeLines(in: buffer).contains { line in
            let fields = fields(in: line)
            return fields.count >= 3 && fields[1] == "devinfo" && fields[2] == "productname"
        }
    }

    static func family(forProductName productName: String) -> Family? {
        let name = productName.uppercased().replacingOccurrences(of: " ", with: "")
        if name.hasPrefix("DM7") || name.hasPrefix("DM5") { return .dm7 }
        if name.hasPrefix("RIVAGE") || name.hasPrefix("PM") || name.hasPrefix("CS-R") || name.hasPrefix("DSP-R") {
            return .rivage
        }
        if let first = name.dropFirst(2).first, first.isNumber, name.hasPrefix("CL") || name.hasPrefix("QL") {
            return .clql
        }
        return nil
    }

    /// Successful `devinfo` replies, keyed by what was asked for.
    static func devinfoReplies(in buffer: Data) -> [String: String] {
        var replies: [String: String] = [:]
        for line in completeLines(in: buffer) {
            let fields = fields(in: line)
            guard fields.count >= 4, fields[0] == "OK", fields[1] == "devinfo" else { continue }
            let value = fields[3].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { replies[fields[2]] = value }
        }
        return replies
    }

    /// Lines that have their newline; a partial last line waits for the next read.
    static func completeLines(in buffer: Data) -> [String] {
        guard let raw = String(data: buffer, encoding: .utf8) ?? String(data: buffer, encoding: .isoLatin1) else {
            return []
        }
        // "\r\n" is one Character in Swift, so it never matches "\n"; normalise it first.
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard let lastNewline = text.lastIndex(of: "\n") else { return [] }
        return text[..<lastNewline]
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
    }

    /// Splits an RCP line on spaces, keeping quoted values whole and without their quotes.
    static func fields(in line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        var hasField = false
        for character in line {
            switch character {
            case "\"":
                inQuotes.toggle()
                hasField = true
            case " " where !inQuotes:
                if hasField { fields.append(current) }
                current = ""
                hasField = false
            default:
                current.append(character)
                hasField = true
            }
        }
        if hasField { fields.append(current) }
        return fields
    }
}

nonisolated struct YamahaDiscoveredConsole: Identifiable, Hashable, Sendable {
    let id = UUID()
    let ipAddress: String
    let identity: YamahaScanIdentity.Identity

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ipAddress == rhs.ipAddress && lhs.identity == rhs.identity
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ipAddress)
        hasher.combine(identity.productName)
    }
}

/// Lock-protected reply buffer for one probe; reads arrive on a concurrent queue.
private nonisolated final class YamahaProbeState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var settled = false

    /// Appends a read. Returns the buffer when the probe should be evaluated, or nil once settled.
    func append(_ data: Data) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !settled else { return nil }
        buffer.append(data)
        return buffer
    }

    /// True for the first caller only.
    func settle() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !settled else { return false }
        settled = true
        return true
    }
}

/// Sweeps the local subnet for Yamaha consoles on the RCP port and asks each what it is.
final class YamahaDiscoveryService: ObservableObject {
    @Published private(set) var devices: [YamahaDiscoveredConsole] = []
    @Published private(set) var isRunning: Bool = false
    /// True while the subnet sweep has probes outstanding.
    @Published private(set) var isSweeping: Bool = false
    var debugLoggingEnabled: Bool = false

    private let queue = DispatchQueue(label: "YamahaDiscovery.queue", qos: .utility, attributes: .concurrent)
    private let stateQueue = DispatchQueue(label: "YamahaDiscovery.state")
    private let maxConcurrentProbes = 64
    private let probeTimeout: TimeInterval = 2.0
    private let responseTimeout: TimeInterval = 1.5
    private let probeThrottle: TimeInterval = 0.003

    private var activeConnections: [String: NWConnection] = [:]
    private var timeoutWorkItems: [String: DispatchWorkItem] = [:]
    private var isCancelled: Bool = false
    /// Bumped by each startScan so a sweep still winding down from an earlier scan stops
    /// scheduling probes and can't clear `isSweeping` for the new one.
    private var sweepGeneration = 0

    func startScan() {
        guard !isRunning else { return }
        devices.removeAll()
        isCancelled = false
        isRunning = true
        isSweeping = true
        sweepGeneration += 1
        let generation = sweepGeneration
        log("Started scan")

        queue.async { [weak self] in
            self?.probeSubnet(generation: generation)
        }
    }

    func stopScan() {
        isCancelled = true
        let workItems = stateQueue.sync { () -> [DispatchWorkItem] in
            let items = Array(timeoutWorkItems.values)
            timeoutWorkItems.removeAll()
            return items
        }
        workItems.forEach { $0.cancel() }
        let connections = stateQueue.sync { () -> [NWConnection] in
            let items = Array(activeConnections.values)
            activeConnections.removeAll()
            return items
        }
        connections.forEach { $0.cancel() }
        isRunning = false
        isSweeping = false
    }

    private func log(_ message: String) {
        #if DEBUG
        if debugLoggingEnabled {
            print("[YamahaDiscovery] \(message)")
        }
        #endif
    }

    private func markSweepFinished(generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.sweepGeneration else { return }
            self.isSweeping = false
        }
    }

    private func probeSubnet(generation: Int) {
        guard let subnet = LocalSubnets.primary() else {
            log("No current IPv4 subnet available")
            markSweepFinished(generation: generation)
            return
        }
        let targets = subnet.sweepHosts().map(LocalSubnets.string(from:))
        log("Probing \(targets.count) hosts on \(subnet.interfaceName)")

        let semaphore = DispatchSemaphore(value: maxConcurrentProbes)
        let sweep = DispatchGroup()
        for (index, ip) in targets.enumerated() {
            if isCancelled || generation != sweepGeneration { break }
            semaphore.wait()
            sweep.enter()
            // Every way a probe ends calls this; the gate lets only the first through, so
            // each probe frees exactly one semaphore slot, even after self is gone.
            let gate = ProbeCompletionGate {
                semaphore.signal()
                sweep.leave()
            }
            queue.asyncAfter(deadline: .now() + probeThrottle * Double(index)) { [weak self] in
                guard let self else {
                    gate.fire()
                    return
                }
                self.probeHost(ip, completion: gate.fire)
            }
        }
        sweep.notify(queue: queue) { [weak self] in
            self?.markSweepFinished(generation: generation)
        }
    }

    private func probeHost(_ ip: String, completion: @escaping () -> Void) {
        guard !isCancelled else {
            completion()
            return
        }

        let key = ip
        let connection = NWConnection(
            host: NWEndpoint.Host(ip),
            port: NWEndpoint.Port(rawValue: YamahaScanIdentity.rcpPort) ?? 0,
            using: .tcp
        )
        stateQueue.sync { activeConnections[key] = connection }
        scheduleTimeout(for: key, seconds: probeTimeout, completion: completion)

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self else { return }
                self.log("Connected \(ip)")
                self.scheduleTimeout(for: key, seconds: self.responseTimeout, completion: completion)
                connection.send(content: YamahaScanIdentity.probe, completion: .contentProcessed({ _ in }))
                self.receive(on: connection, ip: ip, state: YamahaProbeState(), completion: completion)
            case .waiting, .failed, .cancelled:
                // A refused port parks the connection in .waiting until the timeout; nothing
                // is listening, so finish now. completion() runs even without self: it is
                // what balances this probe's semaphore slot.
                self?.cleanupConnection(for: key)
                completion()
            default:
                break
            }
        }

        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection,
                         ip: String,
                         state: YamahaProbeState,
                         completion: @escaping () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty, let buffer = state.append(data) {
                if let identity = YamahaScanIdentity.identity(in: buffer) {
                    if state.settle() { self.finish(ip: ip, identity: identity, completion: completion) }
                    return
                }
                if YamahaScanIdentity.hasProductNameAnswer(in: buffer) {
                    // Answered, but not with a console Relay drives.
                    if state.settle() {
                        self.log("Ignored \(ip): not a supported console")
                        self.cleanupConnection(for: ip)
                        completion()
                    }
                    return
                }
            }
            if error != nil || isComplete {
                self.cleanupConnection(for: ip)
                completion()
                return
            }
            self.receive(on: connection, ip: ip, state: state, completion: completion)
        }
    }

    private func finish(ip: String, identity: YamahaScanIdentity.Identity, completion: @escaping () -> Void) {
        log("Identified \(ip) as \(identity.productName)")
        let discovered = YamahaDiscoveredConsole(ipAddress: ip, identity: identity)
        Task { @MainActor [weak self] in
            guard let self, !self.devices.contains(where: { $0.ipAddress == ip }) else { return }
            self.devices.append(discovered)
        }
        cleanupConnection(for: ip)
        completion()
    }

    private func cleanupConnection(for key: String) {
        let (workItem, connection) = stateQueue.sync {
            (timeoutWorkItems.removeValue(forKey: key), activeConnections.removeValue(forKey: key))
        }
        workItem?.cancel()
        connection?.cancel()
    }

    private func scheduleTimeout(for key: String, seconds: TimeInterval, completion: @escaping () -> Void) {
        let workItem = DispatchWorkItem { [weak self] in
            self?.cleanupConnection(for: key)
            completion()
        }
        let previous = stateQueue.sync { () -> DispatchWorkItem? in
            let previous = timeoutWorkItems[key]
            timeoutWorkItems[key] = workItem
            return previous
        }
        previous?.cancel()
        queue.asyncAfter(deadline: .now() + seconds, execute: workItem)
    }
}
