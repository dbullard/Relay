import Combine
import Foundation
import Observation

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

    @ObservationIgnored private var peakSetAt: [Date] = []
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var lastFrameAt: Date?

    nonisolated static let floorDB: Float = X32MeterProtocol.floorDB
    /// Fall rate after a peak, in dB per second.
    nonisolated static let releaseDBPerSecond: Float = 24
    nonisolated static let peakHoldSeconds: TimeInterval = 1.5
    /// No new frame for this long: meters drop and the status reads stale.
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
        peakSetAt = []
    }

    /// Applies the newest frame (or its absence) for one display tick of `elapsed` seconds.
    /// Returns whether anything is still moving, so the hub knows if it can idle.
    @discardableResult
    func apply(frame: X32MeterSource.Frame?, failure: String?, now: Date, elapsed: TimeInterval) -> Bool {
        let isFresh: Bool
        if let frame, now.timeIntervalSince(frame.receivedAt) <= Self.staleAfter {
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
/// one source per console that something wants, and stops it when the last bridge goes. One
/// ~30 Hz main-thread timer copies each source's newest frame into its display, whatever the
/// console's packet rate. Today only X32/M32 consoles have a source.
@MainActor
final class ConsoleMeterHub {
    static let shared = ConsoleMeterHub()

    struct Consumer: Equatable {
        var deviceID: UUID
        var host: String
    }

    nonisolated static let tickInterval: TimeInterval = 1.0 / 30.0

    private var consumers: [UUID: Consumer] = [:]
    private var sources: [UUID: X32MeterSource] = [:]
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

    func register(_ consumerID: UUID, deviceID: UUID, host: String) {
        let consumer = Consumer(deviceID: deviceID, host: host.trimmingCharacters(in: .whitespacesAndNewlines))
        guard consumers[consumerID] != consumer else { return }
        consumers[consumerID] = consumer
        reconcile()
    }

    func unregister(_ consumerID: UUID) {
        guard consumers.removeValue(forKey: consumerID) != nil else { return }
        reconcile()
    }

    /// The console (and its address) each wanted source should read. If two bridges name the
    /// same console with different addresses, the first by consumer id wins.
    nonisolated static func wantedSources(consumers: [UUID: Consumer]) -> [UUID: String] {
        var wanted: [UUID: String] = [:]
        for (_, consumer) in consumers.sorted(by: { $0.key.uuidString < $1.key.uuidString })
        where wanted[consumer.deviceID] == nil {
            wanted[consumer.deviceID] = consumer.host
        }
        return wanted
    }

    var runningDeviceIDs: Set<UUID> { Set(sources.keys) }

    private func reconcile() {
        let wanted = Self.wantedSources(consumers: consumers)

        for (deviceID, source) in sources where wanted[deviceID] != source.host {
            source.stop()
            sources.removeValue(forKey: deviceID)
        }
        for (deviceID, host) in wanted where sources[deviceID] == nil {
            let source = X32MeterSource(host: host)
            sources[deviceID] = source
            display(for: deviceID).reset()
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

    private func tick() {
        let now = Date()
        let elapsed = min(0.25, now.timeIntervalSince(lastTickAt))
        lastTickAt = now
        for (deviceID, source) in sources {
            display(for: deviceID).apply(
                frame: source.latestFrame,
                failure: source.failureReason,
                now: now,
                elapsed: elapsed
            )
        }
    }
}
