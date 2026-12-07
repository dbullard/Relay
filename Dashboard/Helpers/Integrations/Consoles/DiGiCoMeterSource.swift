import Combine
import Foundation
import Network
import os

// MARK: - Protocol

/// DiGiCo input meters, as found on a Q338 through its DiGiCo Pad entry (2026-12-07).
///
/// - Subscribe: `/Meters/request/<slot> ,s /Input_Channels/<n>/Channel_Input/post_meter/left`.
///   `/Meters/clear` empties the entry's whole table. See `DiGiCoMeterOSC`.
/// - The console then pushes `/Meters/values` to the entry's Send port: every requested slot
///   once, then only the slots that changed, about every 30 ms. A silent channel sends nothing
///   after the first value.
/// - Each value is an int32 made of two 16-bit halves. The low half is the current level,
///   counted down from full scale in steps of 3 (24–126 seen), with 126 meaning no signal.
///   The high half looks like a peak hold and isn't used (the display keeps its own).
/// - The units aren't confirmed. Relay reads the low half as dB below full scale; check
///   with a tone at a known level and change `dbfs(fromRaw:)` if it's off.
nonisolated enum DiGiCoMeterProtocol {
    /// The low-half value that means no signal.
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

    static func meterAddress(channel: Int) -> String {
        "/Input_Channels/\(channel)/Channel_Input/post_meter/left"
    }

    /// Raw `/Meters/values` value to dBFS, clamped at the display floor.
    static func dbfs(fromRaw value: Double) -> Float {
        guard value.isFinite, value >= 0, value <= Double(UInt32.max) else { return X32MeterProtocol.floorDB }
        let level = UInt32(value) & 0xFFFF
        guard level < silentLevel else { return X32MeterProtocol.floorDB }
        return max(X32MeterProtocol.floorDB, -Float(level))
    }
}

// MARK: - Store

/// The meter state for one DiGiCo console, written from the OSC receive queue and read by
/// the hub's display tick. Every member is safe to call from any thread.
nonisolated final class DiGiCoMeterStore: @unchecked Sendable {
    private let lock = NSLock()
    private let hostKey: String
    private let replyPort: UInt16

    // Guarded by `lock`.
    private var channelBySlot: [Int32: Int] = [:]
    private var channelByAddress: [String: Int] = [:]
    private var maxChannel = 0
    private var levelByChannel: [Int: Float] = [:]
    private var lastHeardAt: Date?
    /// Direct mode reads `/Meters/values` itself; through the iPad relay, the relay picks
    /// out Relay's slots and hands them over by address instead.
    private var readsRawValues = true

    init(host: String, replyPort: UInt16) {
        hostKey = OSCRawPacketTaps.normalizedHost(host)
        self.replyPort = replyPort
    }

    /// Slot and address for each channel, in order from `slotBase`. Keeps levels of channels
    /// still wanted.
    @discardableResult
    func setChannels(_ channels: [Int]) -> [(slot: Int32, address: String)] {
        let subscriptions = channels.enumerated().map { index, channel in
            (slot: DiGiCoMeterProtocol.slotBase + Int32(index), address: DiGiCoMeterProtocol.meterAddress(channel: channel))
        }
        lock.withLock {
            channelBySlot = [:]
            channelByAddress = [:]
            for (index, channel) in channels.enumerated() {
                channelBySlot[subscriptions[index].slot] = channel
                channelByAddress[subscriptions[index].address] = channel
            }
            maxChannel = channels.max() ?? 0
            let wanted = Set(channels)
            levelByChannel = levelByChannel.filter { wanted.contains($0.key) }
        }
        return subscriptions
    }

    func setReadsRawValues(_ value: Bool) {
        lock.withLock { readsRawValues = value }
    }

    /// Any packet the app's OSC listener got. Packets from this console on its reply port
    /// mark it alive; in direct mode its meter values are read too.
    func ingest(_ data: Data, remoteHost: String, localPort: UInt16, now: Date = Date()) {
        guard localPort == replyPort, OSCRawPacketTaps.normalizedHost(remoteHost) == hostKey else { return }
        let readRaw = lock.withLock {
            lastHeardAt = now
            return readsRawValues
        }
        guard readRaw, DiGiCoMeterOSC.isMeterValues(data),
              case .values(let pairs)? = DiGiCoMeterOSC.parse(data) else { return }
        lock.withLock {
            for pair in pairs {
                if let channel = channelBySlot[pair.slot] {
                    levelByChannel[channel] = DiGiCoMeterProtocol.dbfs(fromRaw: pair.doubleValue)
                }
            }
        }
    }

    /// Relay's meter values from the iPad relay, keyed by meter address.
    func ingestRelayValues(_ values: [String: Double], now: Date = Date()) {
        lock.withLock {
            lastHeardAt = now
            for (address, value) in values {
                if let channel = channelByAddress[address] {
                    levelByChannel[channel] = DiGiCoMeterProtocol.dbfs(fromRaw: value)
                }
            }
        }
    }

    /// Levels for channels 1 through the highest wanted one; nil until the console is heard.
    var frame: ConsoleMeterFrame? {
        lock.withLock {
            guard let lastHeardAt else { return nil }
            var levels = [Float](repeating: X32MeterProtocol.floorDB, count: maxChannel)
            for (channel, level) in levelByChannel where channel >= 1 && channel <= maxChannel {
                levels[channel - 1] = level
            }
            return ConsoleMeterFrame(levelsDB: levels, receivedAt: lastHeardAt)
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

/// Reads input meters from one DiGiCo console through its DiGiCo Pad entry.
///
/// The console allows one DiGiCo Pad entry at a time, so there are two ways in:
/// - **Through the iPad relay** (when Relay shares this console with a DiGiCo iPad): the
///   relay owns the meter table. Relay's channels go to it as meter addresses, and it
///   returns their values. The iPad's own meters are untouched.
/// - **Direct** (no relay running): Relay has the entry to itself. It clears the table once,
///   requests its channels from its own UDP socket, and reads `/Meters/values` as the console
///   sends them to this Mac's reply port. On stop it clears the table again so the console
///   stops sending.
///
/// Either way it keeps a listener open on the reply port and asks only for the channels on
/// screen. Nothing it sends changes audio; it changes only that entry's meter subscriptions.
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
    private var subscriptions: [(slot: Int32, address: String)] = []
    private var isRunning = false
    /// nil until the first check after start.
    private var isRelayed: Bool?
    private var tapID: UUID?
    private var connection: NWConnection?
    private var connectionReady = false
    private var renewTimer: Timer?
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
            closeDirect()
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
        subscriptions = store.setChannels(channels)
        guard isRunning else { return }
        DiGiCoIPadShareController.shared.setRelayMeterAddresses(subscriptions.map(\.address), for: deviceID)
        if isRelayed == false { sendDirect(requestPackets()) }
    }

    // MARK: Transport

    /// Switch between the iPad relay and the direct socket when the relay starts or stops.
    private func updateTransport() {
        guard isRunning else { return }
        let relayed = DiGiCoIPadShareController.shared.isRelaying(deviceID)
        guard relayed != isRelayed else { return }
        isRelayed = relayed
        store.setReadsRawValues(!relayed)
        if relayed {
            closeDirect()
            log.info("DiGiCo meters for \(self.host, privacy: .public) now come through the iPad relay")
        } else {
            openDirect()
        }
    }

    private func renew() {
        guard isRunning else { return }
        updateTransport()
        if isRelayed == true {
            DiGiCoIPadShareController.shared.setRelayMeterAddresses(subscriptions.map(\.address), for: deviceID)
        } else {
            sendDirect(requestPackets())
        }
    }

    private func requestPackets() -> [Data] {
        subscriptions.map { DiGiCoMeterOSC.encodeRequest(slot: $0.slot, address: $0.address) }
    }

    private func openDirect() {
        closeDirect()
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
                    // A fresh table: the entry is Relay's alone while no relay runs.
                    self.sendDirect([DiGiCoMeterOSC.encodeClear()] + self.requestPackets())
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
    }

    private func closeDirect() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        connectionReady = false
    }

    private func sendDirect(_ packets: [Data]) {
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
