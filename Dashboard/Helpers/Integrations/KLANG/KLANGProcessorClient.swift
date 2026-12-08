import Foundation
import os

// MARK: - State

nonisolated struct KLANGMix: Equatable, Sendable {
    var number: Int
    var name: String
    var icon: String = ""
    /// The mix's output level setting, from its state.
    var outputLevelDB: Double?
    /// By 1-based input.
    var channels: [Int: KLANGChannel] = [:]
    /// When the mix's whole state last arrived.
    var stateReadAt: Date?

    var sortedChannels: [KLANGChannel] { channels.values.sorted { $0.input < $1.input } }
}

/// What Relay knows about one processor, built from its replies.
nonisolated struct KLANGProcessorState: Equatable, Sendable {
    var unit: KLANGUnitInfo?
    var mixes: [Int: KLANGMix] = [:]

    var sortedMixes: [KLANGMix] { mixes.values.sorted { $0.number < $1.number } }

    /// Mix count the processor reported, or the mixes seen so far.
    var mixCount: Int { max(unit?.mixCount ?? 0, mixes.keys.max() ?? 0) }

    /// Input names from the lowest-numbered mix whose state has arrived (inputs are named
    /// the same in every mix).
    var inputNames: [Int: String] {
        guard let mix = sortedMixes.first(where: { !$0.channels.isEmpty }) else { return [:] }
        var names: [Int: String] = [:]
        for channel in mix.channels.values {
            let name = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[channel.input] = name }
        }
        return names
    }

    enum Effect: Equatable, Sendable {
        /// Ask for the mix's state again.
        case reread(mix: Int)
    }

    /// Folds one event in. `followedMix` is the mix last switched to: state segments carry
    /// no mix number, so they belong to it.
    @discardableResult
    mutating func apply(_ event: KLANGEvent, followedMix: Int?, now: Date) -> Effect? {
        switch event {
        case .userInfo(let number, let name, let icon, let info):
            unit = info
            var mix = mixes[number] ?? KLANGMix(number: number, name: name)
            mix.name = name
            mix.icon = icon
            mixes[number] = mix
        case .stateSegment(let segment):
            guard let number = followedMix, !segment.isRemoteSettings else { return nil }
            var mix = mixes[number] ?? KLANGMix(number: number, name: segment.mixName ?? "Mix \(number)")
            if let name = segment.mixName, !name.isEmpty { mix.name = name }
            if let level = segment.outputLevelDB { mix.outputLevelDB = level }
            for channel in segment.channels { mix.channels[channel.input] = channel }
            if segment.isLastSegment { mix.stateReadAt = now }
            mixes[number] = mix
        case .relayed(let number, let change, _):
            var mix = mixes[number] ?? KLANGMix(number: number, name: "Mix \(number)")
            defer { mixes[number] = mix }
            switch change {
            case .channelGain(let input, let dB):
                mix.channels[input]?.gainDB = dB
            case .channelMute(let input, let on):
                mix.channels[input]?.isMuted = on
            case .channelSolo(let input, let on):
                mix.channels[input]?.isSoloed = on
            case .channelName(let input, let name):
                mix.channels[input]?.name = name
            case .mixName(let name):
                mix.name = name
            case .masterGain:
                return .reread(mix: number)
            case .other:
                break
            }
        case .versionMismatch, .switchedUser, .inputMeters, .outputMeters:
            break
        }
        return nil
    }
}

/// Meter levels from one processor, in dBFS.
nonisolated struct KLANGMeters: Equatable, Sendable {
    /// Processor inputs, input 1 first.
    var inputsDB: [Float] = []
    /// Two per mix, mix 1 left first.
    var outputsDB: [Float] = []
    var inputsAt: Date?
    var outputsAt: Date?

    /// One level per mix: the louder side.
    var mixLevelsDB: [Float] {
        stride(from: 0, to: outputsDB.count - 1, by: 2).map { max(outputsDB[$0], outputsDB[$0 + 1]) }
    }
}

// MARK: - Mix rotation

/// Which mix to follow. Relayed changes and the state dump only come for the followed mix,
/// so Relay walks through the mixes: quickly until each has been read once, then slowly.
nonisolated struct KLANGMixRotation: Equatable, Sendable {
    /// Wait this long for a mix's state before moving on anyway.
    static let readTimeout: TimeInterval = 4
    /// Stay on a mix this long once every mix has been read.
    static let dwell: TimeInterval = 3
    /// After the last segment, wait this long for the rest of the dump.
    static let settle: TimeInterval = 0.4

    private(set) var followed: Int?
    private(set) var switchedAt: Date?
    private(set) var readAt: Date?

    mutating func reset() {
        followed = nil
        switchedAt = nil
        readAt = nil
    }

    /// The mix to switch to now, or nil to stay.
    mutating func next(state: KLANGProcessorState, now: Date) -> Int? {
        let count = state.mixCount
        guard count > 0 else { return nil }
        if let followed, let switchedAt {
            let everyMixRead = (1...count).allSatisfy { state.mixes[$0]?.stateReadAt != nil }
            let elapsed = now.timeIntervalSince(switchedAt)
            let thisRead = state.mixes[followed]?.stateReadAt.map { $0 >= switchedAt } ?? false
            if thisRead, readAt == nil { readAt = now }
            if count == 1 { return nil }
            if everyMixRead {
                guard elapsed >= Self.dwell else { return nil }
            } else if let readAt {
                guard now.timeIntervalSince(readAt) >= Self.settle else { return nil }
            } else {
                guard elapsed >= Self.readTimeout else { return nil }
            }
        }
        // Next unread mix first, else the next in order.
        let start = followed ?? 0
        let order = (1...count).map { ((start + $0 - 1) % count) + 1 }
        let pick = order.first { state.mixes[$0]?.stateReadAt == nil } ?? order.first ?? 1
        if pick == followed, followed != nil { return nil }
        followed = pick
        switchedAt = now
        readAt = nil
        return pick
    }

    /// Re-read the followed mix now (after a master fader move).
    mutating func restartRead(now: Date) {
        switchedAt = now
        readAt = nil
    }

    /// Follow `mix` now, out of turn (to check a change Relay made).
    mutating func follow(_ mix: Int, now: Date) {
        followed = mix
        switchedAt = now
        readAt = nil
    }

    /// False while the followed mix's state may still be arriving: state segments carry no
    /// mix number, so switching then would file the rest under the wrong mix.
    func canSwitch(state: KLANGProcessorState, now: Date) -> Bool {
        guard let followed, let switchedAt else { return true }
        if let read = state.mixes[followed]?.stateReadAt, read >= switchedAt {
            return now.timeIntervalSince(read) >= Self.settle
        }
        return now.timeIntervalSince(switchedAt) >= Self.readTimeout
    }
}

// MARK: - Client

/// Reads one KLANG processor: handshake, keep-alive, mix rotation, state and meters. On its
/// own it sends only `KLANGRequest`s; `send(_:id:)` sends a `KLANGWrite` the hub has checked.
/// Parses on its own queue; every public member is thread-safe.
nonisolated final class KLANGProcessorClient: @unchecked Sendable {
    struct Configuration: Equatable, Sendable {
        var host: String
        var port: UInt16 = KLANGProtocol.processorPort
        /// The name KLANG shows in its device list.
        var clientName: String = "Relay"
        var uid: String
    }

    enum Phase: Equatable, Sendable {
        case connecting
        case online
        case notAnswering
        case versionMismatch
        case failed(String)
    }

    /// A change Relay sent, and whether reading the mix again showed it.
    struct WriteRecord: Equatable, Sendable, Identifiable {
        enum Status: Equatable, Sendable {
            /// Sent; waiting to read the mix again.
            case sent
            /// The mix, read again, shows the change.
            case confirmed
            /// The mix, read again, doesn't show it.
            case notApplied
            /// The mix couldn't be read again in time.
            case unconfirmed
            /// Sent, but the processor reports nothing that could show it (cue, snapshots).
            case delivered
            case notSent(String)
        }
        var id: UUID
        var write: KLANGWrite
        var sentAt: Date
        var status: Status
        /// When Relay asked for the mix again; a read that finishes after this settles it.
        var checkStartedAt: Date?
    }

    struct Snapshot: Equatable, Sendable {
        var phase: Phase = .connecting
        var state = KLANGProcessorState()
        var followedMix: Int?
        var lastHeardAt: Date?
        /// The newest changes Relay sent, oldest first.
        var writes: [WriteRecord] = []
        /// The port Relay listens on for this processor.
        var localPort: UInt16?
    }

    let configuration: Configuration
    private let queue: DispatchQueue
    private let lock = NSLock()
    private let log = Logger(subsystem: "app.relay.Relay", category: "KLANG")

    // Guarded by `lock`; written only on `queue`.
    private var snapshotStorage = Snapshot()
    private var metersStorage = KLANGMeters()

    // Only touched on `queue`.
    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var processorAddress = sockaddr_in()
    private var lastConnectSentAt: Date?
    private var rotation = KLANGMixRotation()
    private var wasOnline = false
    /// A master fader move asks for the mix again once the fader rests this long (a drag
    /// sends a burst of moves; each re-read is a full state dump).
    private var pendingRereadAt: Date?
    static let rereadDelay: TimeInterval = 0.6
    /// Mixes to read again, by when, after Relay changed them.
    private var pendingChecks: [Int: Date] = [:]
    /// Read a changed mix again this long after the last change to it.
    static let checkDelay: TimeInterval = 0.5
    /// A change still unchecked after this is marked unconfirmed.
    static let checkTimeout: TimeInterval = 10
    static let keptWrites = 20
    private var receiveBuffer = [UInt8](repeating: 0, count: 65_536)

    init(configuration: Configuration) {
        self.configuration = configuration
        queue = DispatchQueue(label: "app.relay.klang.\(configuration.host)", qos: .userInitiated)
    }

    deinit {
        timer?.cancel()
        readSource?.cancel()
    }

    var snapshot: Snapshot { lock.withLock { snapshotStorage } }
    var meters: KLANGMeters { lock.withLock { metersStorage } }

    func start() {
        queue.async { [weak self] in self?.open() }
    }

    func stop() {
        queue.async { [weak self] in self?.close() }
    }

    /// Sends a change the hub has already checked, then reads its mix again (if it has one) to
    /// see it land.
    /// Follow it in `snapshot.writes` under `id`.
    func send(_ write: KLANGWrite, id: UUID) {
        queue.async { [weak self] in self?.perform(write, id: id, now: Date()) }
    }

    // MARK: Socket

    private func open() {
        guard socketFD < 0 else { return }
        guard let address = Self.ipv4Address(host: configuration.host, port: configuration.port) else {
            setPhase(.failed("Enter the processor's IPv4 address."))
            return
        }
        processorAddress = address
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            setPhase(.failed("Couldn't open a network socket (\(String(cString: strerror(errno))))."))
            return
        }
        // Any free port: it's announced in ConnectRequest. Never 9111, KLANG:app's port.
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard bound == 0, named == 0 else {
            let reason = String(cString: strerror(errno))
            Darwin.close(fd)
            setPhase(.failed("Couldn't listen for the processor (\(reason))."))
            return
        }
        let flags = fcntl(fd, F_GETFL, 0)
        if flags != -1 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        socketFD = fd
        let port = UInt16(bigEndian: local.sin_port)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { Darwin.close(fd) }
        readSource = source
        source.resume()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.5, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()

        rotation.reset()
        pendingRereadAt = nil
        pendingChecks = [:]
        lastConnectSentAt = nil
        wasOnline = false
        lock.withLock {
            snapshotStorage = Snapshot(phase: .connecting, localPort: port)
            metersStorage = KLANGMeters()
        }
    }

    private func close() {
        timer?.cancel()
        timer = nil
        readSource?.cancel()
        readSource = nil
        socketFD = -1
    }

    private func send(_ request: KLANGRequest) {
        _ = sendDatagram(request.encoded)
    }

    /// nil once sent, else why not.
    private func sendDatagram(_ data: Data) -> String? {
        guard socketFD >= 0 else { return "Relay isn\u{2019}t connected to the processor." }
        var address = processorAddress
        let sent = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socketFD, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent < 0 ? String(cString: strerror(errno)) : nil
    }

    private func perform(_ write: KLANGWrite, id: UUID, now: Date) {
        let failure = wasOnline ? sendDatagram(write.encoded(uid: configuration.uid))
                                : "The processor isn\u{2019}t answering."
        lock.withLock {
            var record = WriteRecord(id: id, write: write, sentAt: now, status: write.isCheckable ? .sent : .delivered)
            if let failure {
                record.status = .notSent(failure)
            } else {
                // Show it now; the check read replaces it with what the processor says.
                switch write {
                case .channelMute(let mix, let input, let on):
                    snapshotStorage.state.mixes[mix]?.channels[input]?.isMuted = on
                case .channelGain(let mix, let input, let dB):
                    snapshotStorage.state.mixes[mix]?.channels[input]?.gainDB = dB
                case .mixOutput(let mix, let dB):
                    snapshotStorage.state.mixes[mix]?.outputLevelDB = dB
                case .recallSnapshot:
                    // Every mix may have changed: read them all again, quickly.
                    for number in snapshotStorage.state.mixes.keys { snapshotStorage.state.mixes[number]?.stateReadAt = nil }
                case .engineerCue:
                    break
                }
            }
            snapshotStorage.writes.append(record)
            if snapshotStorage.writes.count > Self.keptWrites {
                snapshotStorage.writes.removeFirst(snapshotStorage.writes.count - Self.keptWrites)
            }
        }
        if failure == nil {
            log.info("KLANG sent \(write.address, privacy: .public) to \(self.configuration.host, privacy: .public)")
            if let mix = write.mix { pendingChecks[mix] = now.addingTimeInterval(Self.checkDelay) }
        }
    }

    /// Settles sent changes whose mix has been read again since the check began. Call with
    /// `lock` held.
    private func settleWrites(now: Date) {
        for index in snapshotStorage.writes.indices where snapshotStorage.writes[index].status == .sent {
            let record = snapshotStorage.writes[index]
            if let started = record.checkStartedAt, let number = record.write.mix,
               let mix = snapshotStorage.state.mixes[number],
               let read = mix.stateReadAt, read >= started {
                switch record.write.isApplied(in: mix) {
                case true?: snapshotStorage.writes[index].status = .confirmed
                case false?: snapshotStorage.writes[index].status = .notApplied
                case nil: snapshotStorage.writes[index].status = .unconfirmed
                }
            } else if now.timeIntervalSince(record.sentAt) >= Self.checkTimeout {
                snapshotStorage.writes[index].status = .unconfirmed
            }
        }
    }

    private func drain() {
        while socketFD >= 0 {
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = receiveBuffer.withUnsafeMutableBytes { buffer in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(socketFD, buffer.baseAddress, buffer.count, 0, $0, &fromLength)
                    }
                }
            }
            guard count > 0 else { return }
            // Replies come from another source port, so match the address only.
            guard from.sin_addr.s_addr == processorAddress.sin_addr.s_addr else { continue }
            handle(Data(receiveBuffer[0..<count]), now: Date())
        }
    }

    // MARK: Protocol

    private func handle(_ datagram: Data, now: Date) {
        let events = KLANGProtocol.events(from: datagram)
        var rereads: [Int] = []
        var mismatch = false
        lock.withLock {
            snapshotStorage.lastHeardAt = now
            for event in events {
                switch event {
                case .inputMeters(let bytes):
                    metersStorage.inputsDB = bytes.map { KLANGProtocol.levelDB(meterByte: $0) }
                    metersStorage.inputsAt = now
                case .outputMeters(let bytes):
                    metersStorage.outputsDB = bytes.map { KLANGProtocol.levelDB(meterByte: $0) }
                    metersStorage.outputsAt = now
                case .versionMismatch:
                    mismatch = true
                default:
                    if case .reread(let mix)? = snapshotStorage.state.apply(event, followedMix: rotation.followed, now: now) {
                        rereads.append(mix)
                    }
                }
            }
            settleWrites(now: now)
            if mismatch {
                snapshotStorage.phase = .versionMismatch
            } else if snapshotStorage.phase != .online, snapshotStorage.state.unit != nil {
                snapshotStorage.phase = .online
            }
        }
        if mismatch, wasOnline == false {
            log.error("KLANG processor \(self.configuration.host, privacy: .public) refused Relay's version")
        }
        if rereads.contains(where: { $0 == rotation.followed }) {
            pendingRereadAt = now.addingTimeInterval(Self.rereadDelay)
        }
    }

    private func tick() {
        let now = Date()
        let (heardAt, state, phase) = lock.withLock {
            (snapshotStorage.lastHeardAt, snapshotStorage.state, snapshotStorage.phase)
        }
        let online = heardAt.map { now.timeIntervalSince($0) < KLANGProtocol.offlineAfter } ?? false
        if !online, wasOnline {
            // Start over when it comes back: its mixes may have changed.
            rotation.reset()
            pendingRereadAt = nil
            pendingChecks = [:]
        }
        wasOnline = online
        lock.withLock { settleWrites(now: now) }

        let connectEvery = online ? KLANGProtocol.keepAliveInterval : KLANGProtocol.retryInterval
        if lastConnectSentAt.map({ now.timeIntervalSince($0) >= connectEvery }) ?? true {
            lastConnectSentAt = now
            send(.connect(replyPort: lock.withLock { snapshotStorage.localPort } ?? 0,
                          clientName: configuration.clientName, uid: configuration.uid))
        }

        if !online {
            if phase == .online || (phase == .connecting && heardAt != nil) {
                setPhase(.notAnswering)
            }
            return
        }
        guard phase != .versionMismatch else { return }
        if let (mix, _) = pendingChecks.filter({ now >= $0.value }).min(by: { $0.value < $1.value }),
           rotation.canSwitch(state: state, now: now) {
            pendingChecks.removeValue(forKey: mix)
            if mix == rotation.followed { pendingRereadAt = nil }
            rotation.follow(mix, now: now)
            lock.withLock {
                for index in snapshotStorage.writes.indices
                where snapshotStorage.writes[index].write.mix == mix && snapshotStorage.writes[index].status == .sent {
                    snapshotStorage.writes[index].checkStartedAt = now
                }
            }
            send(.switchUser(mix: mix, uid: configuration.uid))
            send(.wantRelayed(uid: configuration.uid))
        } else if let due = pendingRereadAt, now >= due, let mix = rotation.followed {
            pendingRereadAt = nil
            rotation.restartRead(now: now)
            send(.switchUser(mix: mix, uid: configuration.uid))
        } else if pendingRereadAt == nil, let mix = rotation.next(state: state, now: now) {
            send(.switchUser(mix: mix, uid: configuration.uid))
            // Untested whether the request survives a switch, so ask each time.
            send(.wantRelayed(uid: configuration.uid))
        }
        lock.withLock { snapshotStorage.followedMix = rotation.followed }
    }

    private func setPhase(_ phase: Phase) {
        lock.withLock { snapshotStorage.phase = phase }
    }

    /// An IPv4 literal (processor addresses are typed as IPs; no DNS).
    static func ipv4Address(host: String, port: UInt16) -> sockaddr_in? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        var addr = in_addr()
        guard !trimmed.isEmpty, inet_pton(AF_INET, trimmed, &addr) == 1 else { return nil }
        guard addr.s_addr != INADDR_BROADCAST, addr.s_addr != INADDR_ANY else { return nil }
        var result = sockaddr_in()
        result.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        result.sin_family = sa_family_t(AF_INET)
        result.sin_port = port.bigEndian
        result.sin_addr = addr
        return result
    }
}

// MARK: - Identity

/// The UID Relay sends to KLANG processors: four hex digits, made once per install and kept,
/// so the processor's device list shows Relay as one device across launches.
nonisolated enum KLANGClientIdentity {
    static let defaultsKey = "klang_client_uid_v1"

    static func uid(defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: defaultsKey), isValid(saved) { return saved }
        let uid = String(format: "%04x", UInt16.random(in: 0x1000...0xFFFF))
        defaults.set(uid, forKey: defaultsKey)
        return uid
    }

    static func isValid(_ uid: String) -> Bool {
        (uid.count == 4 || uid.count == 32) && uid.allSatisfy(\.isHexDigit)
    }
}
