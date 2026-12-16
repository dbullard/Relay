import Combine
import Foundation
import Network
import os

// MARK: - Protocol

/// DiGiCo input meters, as measured on a Q338 through its DiGiCo Pad entry (2026-12-07,
/// with an oscillator at known levels; DiGiCo publishes no spec for these).
///
/// - Subscribe: `/Meters/request/<slot> ,s <meter address>`. `/Meters/clear` empties the
///   entry's whole table. See `DiGiCoMeterOSC`.
/// - The console then pushes `/Meters/values` to the entry's Send port: every requested slot
///   once, then only the slots that changed, about every 30 ms. A steady meter sends nothing
///   after the first value.
/// - Each value is an int32 made of two 16-bit halves; only the low half is used.
///   - Input level (`post_meter/left`): dB below full scale, rounded to the nearest 3 dB;
///     126 means no signal. The high half is the console's peak hold (the display keeps its own).
///   - Compressor (`GR_meter_1`): dB of gain reduction in 1 dB steps, 0 = none.
///   - Gate (`gate_meter`): dB of attenuation in 3 dB steps, 0 = open, 126 = shut at its range.
/// - A switched-out compressor or gate keeps its last meter value, so whether each is in comes
///   from `Dynamics/comp_in` and `Dynamics/gate_in` (`,f` 0 or 1). The console pushes those on
///   every change and answers `<address>/?` with the current value.
nonisolated enum DiGiCoMeterProtocol {
    /// The low-half value that means no signal (input level) or shut (gate).
    static let silentLevel: UInt32 = 126
    /// Same slot range as the iPad relay gives Relay, so slots don't move when it starts.
    static let slotBase: Int32 = DiGiCoOSCHub.defaultRelayMeterSlotBase
    /// Re-send the requests this often. Meters kept flowing without it on hardware; this
    /// covers a console restart or a dropped packet.
    static let renewInterval: TimeInterval = 5
    /// The console also pushes `/Console/Session/Filename` about every 0.5 s, so a few
    /// seconds without any packet means it's gone.
    static let staleAfter: TimeInterval = 3
    /// Highest input channel number Relay asks for.
    static let maxInputChannel = ConsoleMetersModuleModel.digicoMaxChannel
    /// Ask for every compressor and gate switch again this often (in renewals), in case a
    /// pushed change was lost. Between times only unknown ones are asked for.
    static let switchRefreshRenewals = 6

    enum Meter: Sendable {
        case level, gainReduction, gate
    }

    /// The two dynamics sections with an in/out switch, by their address's last part.
    enum Section: String, Sendable, CaseIterable {
        case compressor = "comp_in"
        case gate = "gate_in"
    }

    static func meterAddress(channel: Int) -> String {
        "/Input_Channels/\(channel)/Channel_Input/post_meter/left"
    }

    static func meterAddress(channel: Int, meter: Meter) -> String {
        switch meter {
        case .level: return meterAddress(channel: channel)
        case .gainReduction: return "/Input_Channels/\(channel)/Dynamics/GR_meter_1"
        case .gate: return "/Input_Channels/\(channel)/Dynamics/gate_meter"
        }
    }

    static func switchAddress(channel: Int, section: Section) -> String {
        "/Input_Channels/\(channel)/Dynamics/\(section.rawValue)"
    }

    /// Raw `/Meters/values` value to dBFS, clamped at the display floor.
    static func dbfs(fromRaw value: Double) -> Float {
        guard let level = lowHalf(value), level < silentLevel else { return X32MeterProtocol.floorDB }
        return max(X32MeterProtocol.floorDB, -Float(level))
    }

    /// Raw compressor meter value to dB of gain reduction.
    static func gainReductionDB(fromRaw value: Double) -> Float {
        guard let level = lowHalf(value), level < silentLevel else { return 0 }
        return Float(level)
    }

    /// Raw gate meter value to dB of attenuation, or `ConsoleChannelDynamics.gateShut`.
    static func gateAttenuationDB(fromRaw value: Double) -> Float {
        guard let level = lowHalf(value) else { return 0 }
        return level >= silentLevel ? ConsoleChannelDynamics.gateShut : Float(level)
    }

    private static func lowHalf(_ value: Double) -> UInt32? {
        guard value.isFinite, value >= 0, value <= Double(UInt32.max) else { return nil }
        return UInt32(value) & 0xFFFF
    }

    /// Asks the console for an address's current value; the reply is the address and value.
    static func encodeQuery(_ address: String) -> Data {
        DiGiCoMeterOSC.paddedString(address + "/?") + DiGiCoMeterOSC.paddedString(",")
    }

    /// `/Input_Channels/<n>/Dynamics/comp_in|gate_in ,f|i <value>`, or nil for anything else.
    static func parseSwitch(_ data: Data) -> (channel: Int, section: Section, isIn: Bool)? {
        let start = data.startIndex
        guard data.count >= 28, data.starts(with: switchPrefix),
              let addressEnd = data[start...].firstIndex(of: 0) else { return nil }
        let parts = String(decoding: data[start..<addressEnd], as: UTF8.self).split(separator: "/")
        guard parts.count == 4, parts[2] == "Dynamics",
              let section = Section(rawValue: String(parts[3])), let channel = Int(parts[1]) else { return nil }
        let tagsStart = start + ((addressEnd - start) / 4 + 1) * 4
        guard tagsStart + 8 <= data.endIndex, data[tagsStart] == UInt8(ascii: ","),
              let tagsEnd = data[tagsStart...].firstIndex(of: 0) else { return nil }
        let valueStart = tagsStart + ((tagsEnd - tagsStart) / 4 + 1) * 4
        guard valueStart + 4 <= data.endIndex else { return nil }
        let bits = data[valueStart..<(valueStart + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let value: Double
        switch data[tagsStart + 1] {
        case UInt8(ascii: "f"): value = Double(Float(bitPattern: bits))
        case UInt8(ascii: "i"): value = Double(Int32(bitPattern: bits))
        default: return nil
        }
        return (channel, section, value >= 0.5)
    }

    private static let switchPrefix = Array("/Input_Channels/".utf8)
}

// MARK: - Store

/// The meter state for one DiGiCo console, written from the OSC receive queue and read by
/// the hub's display tick. Every member is safe to call from any thread.
nonisolated final class DiGiCoMeterStore: @unchecked Sendable {
    private typealias MeterKey = (channel: Int, meter: DiGiCoMeterProtocol.Meter)

    private let lock = NSLock()
    private let hostKey: String
    private let replyPort: UInt16

    // Guarded by `lock`.
    private var meterBySlot: [Int32: MeterKey] = [:]
    private var meterByAddress: [String: MeterKey] = [:]
    private var wantedChannels: Set<Int> = []
    private var maxChannel = 0
    private var readsDynamics = false
    private var levelByChannel: [Int: Float] = [:]
    private var gainReductionByChannel: [Int: Float] = [:]
    private var gateByChannel: [Int: Float] = [:]
    private var compressorInByChannel: [Int: Bool] = [:]
    private var gateInByChannel: [Int: Bool] = [:]
    private var lastHeardAt: Date?
    /// Direct mode reads `/Meters/values` itself; through the iPad relay, the relay picks
    /// out Relay's slots and hands them over by address instead.
    private var readsRawValues = true

    init(host: String, replyPort: UInt16) {
        hostKey = OSCRawPacketTaps.normalizedHost(host)
        self.replyPort = replyPort
    }

    /// Slot and address for each meter, in order from `slotBase`: every channel's level, then
    /// (with `dynamics`) every channel's compressor, then every channel's gate. Keeps the
    /// values of channels still wanted.
    @discardableResult
    func setChannels(_ channels: [Int], dynamics: Bool = false) -> [(slot: Int32, address: String)] {
        let meters: [DiGiCoMeterProtocol.Meter] = dynamics ? [.level, .gainReduction, .gate] : [.level]
        let keys: [MeterKey] = meters.flatMap { meter in channels.map { (channel: $0, meter: meter) } }
        let subscriptions = keys.enumerated().map { index, key in
            (slot: DiGiCoMeterProtocol.slotBase + Int32(index),
             address: DiGiCoMeterProtocol.meterAddress(channel: key.channel, meter: key.meter))
        }
        lock.withLock {
            meterBySlot = [:]
            meterByAddress = [:]
            for (index, key) in keys.enumerated() {
                meterBySlot[subscriptions[index].slot] = key
                meterByAddress[subscriptions[index].address] = key
            }
            maxChannel = channels.max() ?? 0
            readsDynamics = dynamics
            let wanted = Set(channels)
            wantedChannels = wanted
            levelByChannel = levelByChannel.filter { wanted.contains($0.key) }
            gainReductionByChannel = dynamics ? gainReductionByChannel.filter { wanted.contains($0.key) } : [:]
            gateByChannel = dynamics ? gateByChannel.filter { wanted.contains($0.key) } : [:]
            compressorInByChannel = compressorInByChannel.filter { wanted.contains($0.key) }
            gateInByChannel = gateInByChannel.filter { wanted.contains($0.key) }
        }
        return subscriptions
    }

    func setReadsRawValues(_ value: Bool) {
        lock.withLock { readsRawValues = value }
    }

    /// Switch addresses to ask the console about: all of them for the wanted channels, or only
    /// those whose state hasn't arrived yet. Empty when dynamics aren't read.
    func switchQueries(onlyUnknown: Bool) -> [String] {
        lock.withLock {
            guard readsDynamics else { return [] }
            return wantedChannels.sorted().flatMap { channel in
                DiGiCoMeterProtocol.Section.allCases.compactMap { section -> String? in
                    let known = section == .compressor ? compressorInByChannel[channel] : gateInByChannel[channel]
                    guard !onlyUnknown || known == nil else { return nil }
                    return DiGiCoMeterProtocol.switchAddress(channel: channel, section: section)
                }
            }
        }
    }

    /// Any packet the app's OSC listener got. Packets from this console on its reply port
    /// mark it alive, and carry its compressor and gate switches; in direct mode its meter
    /// values are read too. The console sometimes packs several messages into one bundle.
    func ingest(_ data: Data, remoteHost: String, localPort: UInt16, now: Date = Date()) {
        guard localPort == replyPort, OSCRawPacketTaps.normalizedHost(remoteHost) == hostKey else { return }
        let readRaw = lock.withLock {
            lastHeardAt = now
            return readsRawValues
        }
        for message in DiGiCoOSCClient.splitOSCPacket(data) {
            if let change = DiGiCoMeterProtocol.parseSwitch(message) {
                lock.withLock {
                    guard wantedChannels.contains(change.channel) else { return }
                    switch change.section {
                    case .compressor: compressorInByChannel[change.channel] = change.isIn
                    case .gate: gateInByChannel[change.channel] = change.isIn
                    }
                }
                continue
            }
            guard readRaw, DiGiCoMeterOSC.isMeterValues(message),
                  case .values(let pairs)? = DiGiCoMeterOSC.parse(message) else { continue }
            lock.withLock {
                for pair in pairs {
                    if let key = meterBySlot[pair.slot] { store(pair.doubleValue, for: key) }
                }
            }
        }
    }

    /// Relay's meter values from the iPad relay, keyed by meter address.
    func ingestRelayValues(_ values: [String: Double], now: Date = Date()) {
        lock.withLock {
            lastHeardAt = now
            for (address, value) in values {
                if let key = meterByAddress[address] { store(value, for: key) }
            }
        }
    }

    /// Call with `lock` held.
    private func store(_ raw: Double, for key: MeterKey) {
        switch key.meter {
        case .level: levelByChannel[key.channel] = DiGiCoMeterProtocol.dbfs(fromRaw: raw)
        case .gainReduction: gainReductionByChannel[key.channel] = DiGiCoMeterProtocol.gainReductionDB(fromRaw: raw)
        case .gate: gateByChannel[key.channel] = DiGiCoMeterProtocol.gateAttenuationDB(fromRaw: raw)
        }
    }

    /// Levels (and, when read, dynamics) for channels 1 through the highest wanted one; nil
    /// until the console is heard. A compressor or gate shows only once it's known to be in.
    var frame: ConsoleMeterFrame? {
        lock.withLock {
            guard let lastHeardAt else { return nil }
            var levels = [Float](repeating: X32MeterProtocol.floorDB, count: maxChannel)
            for (channel, level) in levelByChannel where channel >= 1 && channel <= maxChannel {
                levels[channel - 1] = level
            }
            var dynamics: [ConsoleChannelDynamics] = []
            if readsDynamics {
                dynamics = [ConsoleChannelDynamics](repeating: .none, count: maxChannel)
                for channel in wantedChannels where channel >= 1 && channel <= maxChannel {
                    dynamics[channel - 1] = ConsoleChannelDynamics(
                        gainReductionDB: compressorInByChannel[channel] == true ? (gainReductionByChannel[channel] ?? 0) : nil,
                        gateAttenuationDB: gateInByChannel[channel] == true ? (gateByChannel[channel] ?? 0) : nil
                    )
                }
            }
            return ConsoleMeterFrame(levelsDB: levels, receivedAt: lastHeardAt, dynamics: dynamics)
        }
    }
}

/// Hands the iPad relay's meter values to the right console's store. The relay controller
/// takes one handler for every console; this is it.
nonisolated final class DiGiCoMeterRouter: @unchecked Sendable {
    static let shared = DiGiCoMeterRouter()

    private let lock = NSLock()
    private var stores: [UUID: DiGiCoMeterStore] = [:]

    func set(_ store: DiGiCoMeterStore?, for deviceID: UUID) {
        lock.withLock { stores[deviceID] = store }
    }

    func deliver(_ values: [String: Double], for deviceID: UUID) {
        let store = lock.withLock { stores[deviceID] }
        store?.ingestRelayValues(values)
    }
}

// MARK: - Source

/// Reads input meters (and, when asked, compressor and gate activity) from one DiGiCo console
/// through its DiGiCo Pad entry.
///
/// The console allows one DiGiCo Pad entry at a time, so there are two ways in:
/// - **Through the iPad relay** (when Relay shares this console with a DiGiCo iPad): the
///   relay owns the meter table. Relay's meters go to it as meter addresses, and it
///   returns their values. The iPad's own meters are untouched.
/// - **Direct** (no relay running): Relay has the entry to itself. It clears the table once,
///   requests its meters from its own UDP socket, and reads `/Meters/values` as the console
///   sends them to this Mac's reply port. On stop it clears the table again so the console
///   stops sending.
///
/// Either way it keeps a listener open on the reply port and asks only for the channels on
/// screen. Compressor and gate switch queries go from its own socket in both modes; the
/// console answers to the reply port (and the relay passes the answers on to the iPad, which
/// already knows them). Nothing it sends changes audio; meter requests change only that
/// entry's meter subscriptions.
@MainActor
final class DiGiCoMeterSource: ConsoleMeterSource {
    let deviceID: UUID
    let host: String
    let port: UInt16
    let replyPort: UInt16

    private let store: DiGiCoMeterStore
    private let queue = DispatchQueue(label: "com.relay.console-meters.digico", qos: .userInitiated)
    private let log = Logger(subsystem: "com.relay.console-meters", category: "DiGiCo")

    private var channels: [Int] = []
    private var readsDynamics = false
    private var subscriptions: [(slot: Int32, address: String)] = []
    private var isRunning = false
    /// nil until the first check after start.
    private var isRelayed: Bool?
    private var tapID: UUID?
    private var connection: NWConnection?
    private var connectionReady = false
    private var renewTimer: Timer?
    private var renewCount = 0
    private var relayObserver: AnyCancellable?
    private var failure: String?

    init(deviceID: UUID, host: String, port: UInt16, replyPort: UInt16) {
        self.deviceID = deviceID
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.replyPort = replyPort
        store = DiGiCoMeterStore(host: self.host, replyPort: replyPort)
    }

    var latestFrame: ConsoleMeterFrame? { store.frame }
    var failureReason: String? { failure }
    var staleAfter: TimeInterval { DiGiCoMeterProtocol.staleAfter }

    private var listenerOwner: String { "console-meters-digico-\(deviceID.uuidString)" }

    func start() {
        guard !isRunning else { return }
        guard !host.isEmpty else {
            failure = "This console has no IP address."
            return
        }
        isRunning = true
        failure = nil

        OSCManager.shared.setAuxiliaryListeningPorts([replyPort], owner: listenerOwner)
        let store = store
        tapID = OSCRawPacketTaps.shared.add { data, remoteHost, _, localPort in
            store.ingest(data, remoteHost: remoteHost, localPort: localPort)
        }
        DiGiCoMeterRouter.shared.set(store, for: deviceID)
        Self.installRelayHandler()

        let relay = DiGiCoIPadShareController.shared
        relay.setRelayMeterAddresses(subscriptions.map(\.address), for: deviceID)
        relayObserver = relay.$revision.sink { [weak self] _ in
            // `$revision` fires during the controller's update; look once it's done.
            Task { @MainActor in self?.updateTransport() }
        }
        openConnection()
        updateTransport()

        let timer = Timer(timeInterval: DiGiCoMeterProtocol.renewInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.renew() }
        }
        RunLoop.main.add(timer, forMode: .common)
        renewTimer = timer
        log.info("DiGiCo meters on for \(self.host, privacy: .public):\(self.port), replies on \(self.replyPort)")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        renewTimer?.invalidate()
        renewTimer = nil
        relayObserver = nil
        if isRelayed == false, connectionReady, let connection {
            // Empty the table so the console stops sending, then close once that's out.
            connection.stateUpdateHandler = nil
            connection.send(content: DiGiCoMeterOSC.encodeClear(), completion: .contentProcessed { _ in
                connection.cancel()
            })
            self.connection = nil
            connectionReady = false
        } else {
            closeConnection()
        }
        isRelayed = nil
        DiGiCoIPadShareController.shared.setRelayMeterAddresses([], for: deviceID)
        DiGiCoMeterRouter.shared.set(nil, for: deviceID)
        if let tapID { OSCRawPacketTaps.shared.remove(tapID) }
        tapID = nil
        OSCManager.shared.setAuxiliaryListeningPorts([], owner: listenerOwner)
    }

    func setChannels(_ channels: [Int]) {
        let channels = channels.filter { (1...DiGiCoMeterProtocol.maxInputChannel).contains($0) }
        guard channels != self.channels else { return }
        self.channels = channels
        resubscribe()
    }

    func setReadsDynamics(_ readsDynamics: Bool) {
        guard readsDynamics != self.readsDynamics else { return }
        self.readsDynamics = readsDynamics
        resubscribe()
    }

    private func resubscribe() {
        subscriptions = store.setChannels(channels, dynamics: readsDynamics)
        guard isRunning else { return }
        DiGiCoIPadShareController.shared.setRelayMeterAddresses(subscriptions.map(\.address), for: deviceID)
        // A fresh table, so meters no longer shown stop coming.
        if isRelayed == false { send([DiGiCoMeterOSC.encodeClear()] + requestPackets()) }
        send(queryPackets(onlyUnknown: false))
    }

    // MARK: Transport

    /// Switch between the iPad relay and the direct meter table when the relay starts or stops.
    private func updateTransport() {
        guard isRunning else { return }
        let relayed = DiGiCoIPadShareController.shared.isRelaying(deviceID)
        guard relayed != isRelayed else { return }
        isRelayed = relayed
        store.setReadsRawValues(!relayed)
        if relayed {
            log.info("DiGiCo meters for \(self.host, privacy: .public) now come through the iPad relay")
        } else {
            // A fresh table: the entry is Relay's alone while no relay runs.
            send([DiGiCoMeterOSC.encodeClear()] + requestPackets())
        }
    }

    private func renew() {
        guard isRunning else { return }
        if connection == nil { openConnection() }
        updateTransport()
        if isRelayed == true {
            DiGiCoIPadShareController.shared.setRelayMeterAddresses(subscriptions.map(\.address), for: deviceID)
        } else {
            send(requestPackets())
        }
        renewCount += 1
        send(queryPackets(onlyUnknown: renewCount % DiGiCoMeterProtocol.switchRefreshRenewals != 0))
    }

    private func requestPackets() -> [Data] {
        subscriptions.map { DiGiCoMeterOSC.encodeRequest(slot: $0.slot, address: $0.address) }
    }

    private func queryPackets(onlyUnknown: Bool) -> [Data] {
        store.switchQueries(onlyUnknown: onlyUnknown).map(DiGiCoMeterProtocol.encodeQuery)
    }

    private func openConnection() {
        closeConnection()
        guard let nwPort = NWEndpoint.Port(rawValue: port), port != 0 else {
            failure = "This console has no receive port."
            return
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection, self.connection === connection else { return }
                switch state {
                case .ready:
                    self.connectionReady = true
                    self.failure = nil
                    if self.isRelayed == false {
                        // A fresh table: the entry is Relay's alone while no relay runs.
                        self.send([DiGiCoMeterOSC.encodeClear()] + self.requestPackets())
                    }
                    self.send(self.queryPackets(onlyUnknown: false))
                case .failed(let error):
                    self.connectionReady = false
                    self.failure = "Couldn't reach \(self.host): \(error.localizedDescription)"
                case .waiting(let error):
                    self.connectionReady = false
                    self.failure = "Waiting for the network: \(error.localizedDescription)"
                default:
                    break
                }
            }
        }
        self.connection = connection
        connectionReady = false
        connection.start(queue: queue)
        discardReplies(on: connection)
    }

    /// Keeps a read waiting, though the console answers on the reply port. Without one,
    /// consoles that refuse the packets can keep Network.framework's shared queue spinning,
    /// which can hold up every other connection in the app (see `OSCManager`).
    private nonisolated func discardReplies(on connection: NWConnection) {
        connection.receiveMessage { [weak self] _, _, _, error in
            if let error {
                Task { @MainActor [weak self] in
                    guard let self, self.connection === connection else { return }
                    self.closeConnection() // The next renewal opens a new one.
                    self.failure = "Couldn't reach \(self.host): \(error.localizedDescription)"
                }
            } else if connection.state == .ready {
                self?.discardReplies(on: connection)
            }
        }
    }

    private func closeConnection() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        connectionReady = false
    }

    private func send(_ packets: [Data]) {
        guard let connection, connectionReady else { return }
        for packet in packets {
            connection.send(content: packet, completion: .contentProcessed { _ in })
        }
    }

    private static var relayHandlerInstalled = false

    private static func installRelayHandler() {
        guard !relayHandlerInstalled else { return }
        relayHandlerInstalled = true
        DiGiCoIPadShareController.shared.setMeterHandler { deviceID, values in
            DiGiCoMeterRouter.shared.deliver(values, for: deviceID)
        }
    }
}
