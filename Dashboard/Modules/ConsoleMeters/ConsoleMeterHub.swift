import Combine
import Foundation
import Observation

// MARK: - Source interface

/// One input channel's compressor and gate, as the console reports them.
nonisolated struct ConsoleChannelDynamics: Equatable, Sendable {
    /// dB of compressor gain reduction (0 = none). Nil when the compressor is switched out or
    /// its state isn't known yet: the console stops updating the meter while it's out.
    var gainReductionDB: Float?
    /// dB the gate is turning the signal down (0 = open, `gateShut` = shut). Nil when the gate
    /// is switched out or its state isn't known yet.
    var gateAttenuationDB: Float?

    /// The gate is fully shut, at its range.
    static let gateShut = Float.infinity
    static let none = ConsoleChannelDynamics()
}

/// The newest input levels from one console.
nonisolated struct ConsoleMeterFrame: Equatable, Sendable {
    /// Input channel levels in dBFS, channel 1 first.
    var levelsDB: [Float]
    /// When the console was last heard from.
    var receivedAt: Date
    /// Compressor and gate per channel, channel 1 first. Empty when not read.
    var dynamics: [ConsoleChannelDynamics] = []
}

/// Where a console's meters come from, and how to reach it.
nonisolated enum ConsoleMeterEndpoint: Hashable, Sendable {
    case x32(host: String)
    /// `port` is the console's receive port; `replyPort` is the port on this Mac the console
    /// sends to (its DiGiCo Pad entry's Send port).
    case digico(host: String, port: UInt16, replyPort: UInt16)
    case wing(host: String)
    /// A KLANG processor: one level per in-ear mix, read through `KLANGProcessorHub`.
    case klang(host: String)
}

/// One console's meter reader. The hub creates, configures and reads these on the main
/// actor; each source parses packets off the main thread and keeps only its newest frame.
@MainActor
protocol ConsoleMeterSource: AnyObject {
    var latestFrame: ConsoleMeterFrame? { get }
    /// Why the source can't read meters, or nil.
    var failureReason: String? { get }
    /// No new frame for this long and the meters read stale.
    var staleAfter: TimeInterval { get }
    func start()
    func stop()
    /// The input channels (1-based) something on screen shows. Sources that always read
    /// every channel can ignore this.
    func setChannels(_ channels: [Int])
    /// Whether something on screen shows compressor and gate activity. Sources that can't
    /// read it ignore this.
    func setReadsDynamics(_ readsDynamics: Bool)
}

extension ConsoleMeterSource {
    func setReadsDynamics(_ readsDynamics: Bool) {}
}

/// What a meter bridge shows for one console: levels, peak holds and connection status.
///
/// Views observe this object only, so the rest of the tile never redraws at meter rate.
/// `ConsoleMeterHub` writes it on its display tick, and only when a value the user can see
/// changed (levels are rounded to `resolutionDB` first), so a silent or steady console causes
/// no redraws at all.
@MainActor
@Observable
final class ConsoleMeterDisplay {
    enum Status: Equatable {
        /// Asked for meters; nothing back yet.
        case connecting
        case live
        /// Meters were arriving and stopped.
        case stale
        /// Nothing ever arrived.
        case noData
        case failed(String)
    }

    private(set) var status: Status = .connecting
    /// Displayed input levels in dBFS (channel 1 first), with release applied.
    private(set) var levelsDB: [Float] = []
    /// Peak hold per channel, in dBFS.
    private(set) var peaksDB: [Float] = []
    /// Compressor and gate per channel (channel 1 first); empty when not read or not live.
    private(set) var dynamics: [ConsoleChannelDynamics] = []

    @ObservationIgnored private var peakSetAt: [Date] = []
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var lastFrameAt: Date?

    nonisolated static let floorDB: Float = X32MeterProtocol.floorDB
    /// Fall rate after a peak, in dB per second.
    nonisolated static let releaseDBPerSecond: Float = 24
    nonisolated static let peakHoldSeconds: TimeInterval = 1.5
    /// No new frame for this long: meters drop and the status reads stale (the default;
    /// each source can set its own).
    nonisolated static let staleAfter: TimeInterval = 1.5
    /// Nothing at all for this long after starting: the status reads "no data".
    nonisolated static let noDataAfter: TimeInterval = 4
    nonisolated static let resolutionDB: Float = 0.5

    init() {}

    func reset(now: Date = Date()) {
        startedAt = now
        lastFrameAt = nil
        if status != .connecting { status = .connecting }
        if !levelsDB.isEmpty { levelsDB = [] }
        if !peaksDB.isEmpty { peaksDB = [] }
        if !dynamics.isEmpty { dynamics = [] }
        peakSetAt = []
    }

    /// Applies the newest frame (or its absence) for one display tick of `elapsed` seconds.
    /// Returns whether anything is still moving, so the hub knows if it can idle.
    @discardableResult
    func apply(
        frame: ConsoleMeterFrame?, failure: String?, now: Date, elapsed: TimeInterval,
        staleAfter: TimeInterval = ConsoleMeterDisplay.staleAfter
    ) -> Bool {
        let isFresh: Bool
        if let frame, now.timeIntervalSince(frame.receivedAt) <= staleAfter {
            isFresh = true
            lastFrameAt = frame.receivedAt
        } else {
            isFresh = false
        }

        let nextStatus: Status
        if isFresh {
            nextStatus = .live
        } else if let failure {
            nextStatus = .failed(failure)
        } else if lastFrameAt != nil {
            nextStatus = .stale
        } else if now.timeIntervalSince(startedAt) > Self.noDataAfter {
            nextStatus = .noData
        } else {
            nextStatus = .connecting
        }
        if status != nextStatus { status = nextStatus }

        let targets = isFresh ? (frame?.levelsDB ?? []) : levelsDB.map { _ in Self.floorDB }
        let (nextLevels, nextPeaks, moving) = Self.step(
            levels: levelsDB, peaks: peaksDB, peakSetAt: &peakSetAt,
            targets: targets, now: now, elapsed: elapsed
        )
        if nextLevels != levelsDB { levelsDB = nextLevels }
        if nextPeaks != peaksDB { peaksDB = nextPeaks }
        // The console applies its own attack and release to these, so they're shown as sent.
        let nextDynamics = isFresh ? (frame?.dynamics ?? []) : []
        if nextDynamics != dynamics { dynamics = nextDynamics }
        return moving
    }

    /// One tick of meter ballistics: instant rise, linear release, peak hold. Values are
    /// rounded to `resolutionDB`. Pure apart from `peakSetAt`, so tests can drive it.
    nonisolated static func step(
        levels: [Float], peaks: [Float], peakSetAt: inout [Date],
        targets: [Float], now: Date, elapsed: TimeInterval
    ) -> (levels: [Float], peaks: [Float], moving: Bool) {
        let count = targets.count
        var nextLevels = [Float](repeating: floorDB, count: count)
        var nextPeaks = [Float](repeating: floorDB, count: count)
        if peakSetAt.count != count { peakSetAt = [Date](repeating: now, count: count) }
        let fall = releaseDBPerSecond * Float(max(0, elapsed))
        var moving = false

        for i in 0..<count {
            let target = max(floorDB, targets[i])
            let current = i < levels.count ? levels[i] : floorDB
            var level = target >= current ? target : max(target, current - fall)
            level = quantize(level)
            nextLevels[i] = level

            var peak = i < peaks.count ? peaks[i] : floorDB
            if level >= peak {
                peak = level
                peakSetAt[i] = now
            } else if now.timeIntervalSince(peakSetAt[i]) > peakHoldSeconds {
                peak = quantize(max(level, peak - fall))
            }
            nextPeaks[i] = peak

            if level > floorDB || peak > floorDB { moving = true }
        }
        return (nextLevels, nextPeaks, moving)
    }

    nonisolated static func quantize(_ value: Float) -> Float {
        (value / resolutionDB).rounded() * resolutionDB
    }
}

/// Runs console meter sources for the meter bridges on screen.
///
/// A bridge registers with its console while it's mounted and allowed to work; the hub runs
/// one source per console that something wants, tells it which channels are on screen, and
/// stops it when the last bridge goes. One ~30 Hz main-thread timer copies each source's
/// newest frame into its display, whatever the console's packet rate.
@MainActor
final class ConsoleMeterHub {
    static let shared = ConsoleMeterHub()

    struct Consumer: Equatable {
        var deviceID: UUID
        var endpoint: ConsoleMeterEndpoint
        /// Input channels this bridge shows, 1-based.
        var channels: [Int]
        /// Whether this bridge shows compressor and gate activity.
        var showsDynamics: Bool

        init(deviceID: UUID, endpoint: ConsoleMeterEndpoint, channels: [Int], showsDynamics: Bool = false) {
            self.deviceID = deviceID
            self.endpoint = endpoint
            self.channels = channels
            self.showsDynamics = showsDynamics
        }

        /// An X32/M32 bridge (it reads all 32 inputs whatever is shown).
        init(deviceID: UUID, host: String) {
            self.init(deviceID: deviceID, endpoint: .x32(host: host), channels: Array(1...X32MeterProtocol.inputChannelCount))
        }
    }

    /// What one console's source should read.
    struct Wanted: Equatable {
        var endpoint: ConsoleMeterEndpoint
        /// Every channel any bridge on this console shows, ascending.
        var channels: [Int]
        /// Whether any of those bridges shows compressor and gate activity.
        var dynamics: Bool = false
    }

    nonisolated static let tickInterval: TimeInterval = 1.0 / 30.0

    private var consumers: [UUID: Consumer] = [:]
    private var sources: [UUID: (endpoint: ConsoleMeterEndpoint, source: any ConsoleMeterSource)] = [:]
    private var displays: [UUID: ConsoleMeterDisplay] = [:]
    private var timer: Timer?
    private var lastTickAt = Date()

    init() {}

    /// The display a bridge for `deviceID` observes. Stays the same object for the device.
    func display(for deviceID: UUID) -> ConsoleMeterDisplay {
        if let display = displays[deviceID] { return display }
        let display = ConsoleMeterDisplay()
        displays[deviceID] = display
        return display
    }

    func register(_ consumerID: UUID, _ consumer: Consumer) {
        guard consumers[consumerID] != consumer else { return }
        consumers[consumerID] = consumer
        reconcile()
    }

    func register(_ consumerID: UUID, deviceID: UUID, host: String) {
        register(consumerID, Consumer(deviceID: deviceID, host: host.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func unregister(_ consumerID: UUID) {
        guard consumers.removeValue(forKey: consumerID) != nil else { return }
        reconcile()
    }

    /// The endpoint and channels each wanted source should read. If two bridges name the
    /// same console with different addresses, the first by consumer id wins, and only the
    /// bridges using that address add channels.
    nonisolated static func wantedSources(consumers: [UUID: Consumer]) -> [UUID: Wanted] {
        var endpoints: [UUID: ConsoleMeterEndpoint] = [:]
        var channels: [UUID: Set<Int>] = [:]
        var dynamics: Set<UUID> = []
        for (_, consumer) in consumers.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let endpoint = endpoints[consumer.deviceID] ?? consumer.endpoint
            endpoints[consumer.deviceID] = endpoint
            guard endpoint == consumer.endpoint else { continue }
            channels[consumer.deviceID, default: []].formUnion(consumer.channels)
            if consumer.showsDynamics { dynamics.insert(consumer.deviceID) }
        }
        var wanted: [UUID: Wanted] = [:]
        for (deviceID, endpoint) in endpoints {
            wanted[deviceID] = Wanted(
                endpoint: endpoint, channels: (channels[deviceID] ?? []).sorted(), dynamics: dynamics.contains(deviceID)
            )
        }
        return wanted
    }

    var runningDeviceIDs: Set<UUID> { Set(sources.keys) }

    private func reconcile() {
        let wanted = Self.wantedSources(consumers: consumers)

        for (deviceID, running) in sources where wanted[deviceID]?.endpoint != running.endpoint {
            running.source.stop()
            sources.removeValue(forKey: deviceID)
        }
        for (deviceID, want) in wanted {
            if let running = sources[deviceID] {
                running.source.setReadsDynamics(want.dynamics)
                running.source.setChannels(want.channels)
                continue
            }
            let source = Self.makeSource(deviceID: deviceID, endpoint: want.endpoint)
            sources[deviceID] = (want.endpoint, source)
            display(for: deviceID).reset()
            source.setReadsDynamics(want.dynamics)
            source.setChannels(want.channels)
            source.start()
        }

        if sources.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            lastTickAt = Date()
            let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private static func makeSource(deviceID: UUID, endpoint: ConsoleMeterEndpoint) -> any ConsoleMeterSource {
        switch endpoint {
        case .x32(let host):
            return X32MeterSource(host: host)
        case .digico(let host, let port, let replyPort):
            #if os(macOS)
            return DiGiCoMeterSource(deviceID: deviceID, host: host, port: port, replyPort: replyPort)
            #else
            return UnavailableMeterSource(reason: "DiGiCo meters work in Relay on the Mac.")
            #endif
        case .wing(let host):
            return WingMeterSource(host: host)
        case .klang:
            return KLANGMeterSource(deviceID: deviceID)
        }
    }

    private func tick() {
        let now = Date()
        let elapsed = min(0.25, now.timeIntervalSince(lastTickAt))
        lastTickAt = now
        for (deviceID, running) in sources {
            display(for: deviceID).apply(
                frame: running.source.latestFrame,
                failure: running.source.failureReason,
                now: now,
                elapsed: elapsed,
                staleAfter: running.source.staleAfter
            )
        }
    }
}

/// A source for a console this build can't read; it only reports why.
@MainActor
final class UnavailableMeterSource: ConsoleMeterSource {
    let failureReason: String?
    init(reason: String) { failureReason = reason }
    var latestFrame: ConsoleMeterFrame? { nil }
    var staleAfter: TimeInterval { ConsoleMeterDisplay.staleAfter }
    func start() {}
    func stop() {}
    func setChannels(_ channels: [Int]) {}
}
