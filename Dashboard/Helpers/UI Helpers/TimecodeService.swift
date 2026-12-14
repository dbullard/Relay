//
//  TimecodeService.swift
//  Relay
//
//  Created by David Bullard on 11/22/25.
//

import Foundation
import CoreMIDI
import Combine

/// One MTC source as the Timecode module's settings list it.
struct TimecodeMIDISource: Identifiable, Hashable {
    /// CoreMIDI unique ID, the value a Timecode module stores.
    let id: Int32
    let name: String
}

/// What a Timecode tile reads: one timecode stream (a MIDI source, Automatic, an LTC input
/// or another Relay device), fed by a `TimecodeChannelDriver`.
final class TimecodeChannel: ObservableObject {
    @Published private(set) var timecodeString: String = "--:--:--:--"
    @Published private(set) var isLocked: Bool = false
    /// The stream's rate once known; it stays after lock drops, so settings can still name it.
    @Published private(set) var frameRate: TimecodeRate?
    /// When the last MTC frame arrived. Not published (it changes every frame); tiles read
    /// it when `isLocked` drops, to say how old the frozen value is.
    private(set) var lastFrameAt: Date?

    /// A second line under the digits while locked ("Freewheel", "Stopped").
    @Published private(set) var statusNote: String?
    /// Why the digits are dimmed when lock drops.
    @Published private(set) var unlockedReason: String = "No timecode lock"

    /// Tiles showing this channel right now. Its `TimecodeChannelDriver` only redraws while > 0.
    private(set) var visibleCount = 0
    var onVisibilityChange: (() -> Void)?

    func displayAppeared() {
        visibleCount += 1
        if visibleCount == 1 { onVisibilityChange?() }
    }

    func displayDisappeared() {
        visibleCount = max(0, visibleCount - 1)
        if visibleCount == 0 { onVisibilityChange?() }
    }

    /// Sets everything at once; `TimecodeChannelDriver` decides when lock is lost.
    func applyLink(text: String, isLocked locked: Bool, rate: TimecodeRate?, note: String?,
                   unlockedReason reason: String?, lastFrameAt frameAt: Date?) {
        if timecodeString != text { timecodeString = text }
        if isLocked != locked { isLocked = locked }
        if let rate, frameRate != rate { frameRate = rate }
        if statusNote != note { statusNote = note }
        if let reason, unlockedReason != reason { unlockedReason = reason }
        if let frameAt { lastFrameAt = frameAt }
    }
}

/// One MTC anchor tracker per MIDI source plus one for Automatic (every source merged).
/// Tiles, Share timecode and MTC out all read these. Runs on CoreMIDI's thread, so its state
/// sits behind a lock.
nonisolated final class TimecodeSourceRouter: @unchecked Sendable {
    /// `sourceID` nil is the Automatic stream. Runs on CoreMIDI's thread when a stream starts,
    /// jumps or changes rate.
    typealias EventHandler = @Sendable (_ sourceID: Int32?) -> Void

    private let lock = NSLock()
    private let automatic = MTCAnchorTracker()
    private var trackers: [Int32: MTCAnchorTracker] = [:]
    private let onEvent: EventHandler?

    private var shareSelection: TimecodeShareSelection = .off
    private var onShareEvent: (@Sendable () -> Void)?

    init(onEvent: EventHandler? = nil) {
        self.onEvent = onEvent
    }

    /// Chooses which stream feeds the shared anchor; `onEvent` runs when that stream starts,
    /// jumps, changes rate or stops.
    func setShare(_ selection: TimecodeShareSelection, onEvent: (@Sendable () -> Void)?) {
        lock.lock()
        shareSelection = selection
        onShareEvent = onEvent
        lock.unlock()
    }

    /// The shared stream's anchor, after checking whether it stopped by `nowNs`.
    func shareAnchor(nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool) {
        lock.lock()
        let key: Int32??
        switch shareSelection {
        case .automaticMIDI: key = .some(nil)
        case .midi(let id): key = .some(id)
        case .off, .ltc: key = nil
        }
        lock.unlock()
        guard let key else { return (nil, false) }
        return anchor(forSourceID: key, nowNs: nowNs)
    }

    /// One stream's anchor (nil = Automatic), after checking whether it stopped by `nowNs`.
    /// A stop found here also reaches sharing, whoever asked first.
    func anchor(forSourceID sourceID: Int32?, nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool) {
        lock.lock()
        let tracker = sourceID.map { trackers[$0] } ?? automatic
        let changed = tracker?.tick(nowNs: nowNs) ?? false
        let anchor = tracker?.anchor
        let shareEvent = changed && isShared(sourceID) ? onShareEvent : nil
        lock.unlock()
        shareEvent?()
        return (anchor, changed)
    }

    /// What a tile shows for one stream (nil = Automatic).
    func reading(forSourceID sourceID: Int32?, nowNs: UInt64) -> LinkTimecodeFollowerClock.Reading {
        guard let anchor = anchor(forSourceID: sourceID, nowNs: nowNs).anchor else {
            return LinkTimecodeFollowerClock.Reading(frame: nil, rate: nil, status: .noSignal)
        }
        switch anchor.state {
        case .running:
            let position = anchor.frames(atHostTimeNs: nowNs)
            return LinkTimecodeFollowerClock.Reading(frame: Int(position.rounded(.down)), rate: anchor.rate,
                                                     status: .locked, position: position)
        case .stopped:
            return LinkTimecodeFollowerClock.Reading(frame: Int(anchor.frameCount.rounded(.down)), rate: anchor.rate,
                                                     status: .stopped, position: anchor.frameCount)
        case .noSignal:
            return LinkTimecodeFollowerClock.Reading(frame: nil, rate: nil, status: .noSignal)
        }
    }

    /// Feeds one packet's bytes. A nil `sourceID` (CoreMIDI gave none) reaches only Automatic.
    /// `hostTimeNs` is the packet's CoreMIDI timestamp on `TimecodeHostClock`.
    func handle(bytes: [UInt8], sourceID: Int32?, hostTimeNs: UInt64 = TimecodeHostClock.nowNs()) {
        lock.lock()
        let automaticUrgent = automatic.ingest(bytes: bytes, hostTimeNs: hostTimeNs)
        var sourceUrgent = false
        if let sourceID {
            let tracker: MTCAnchorTracker
            if let existing = trackers[sourceID] {
                tracker = existing
            } else {
                tracker = MTCAnchorTracker()
                trackers[sourceID] = tracker
            }
            sourceUrgent = tracker.ingest(bytes: bytes, hostTimeNs: hostTimeNs)
        }
        let shareEvent = (automaticUrgent && isShared(nil)) || (sourceUrgent && isShared(sourceID)) ? onShareEvent : nil
        lock.unlock()

        shareEvent?()
        if automaticUrgent { onEvent?(nil) }
        if sourceUrgent, let sourceID { onEvent?(sourceID) }
    }

    /// Call with `lock` held.
    private func isShared(_ sourceID: Int32?) -> Bool {
        switch shareSelection {
        case .automaticMIDI: return sourceID == nil
        case .midi(let id): return sourceID == id
        case .off, .ltc: return false
        }
    }
}

/// Listens to every MIDI source for MIDI Timecode and gives each Timecode tile the stream
/// it chose. Sources plugged in after launch are picked up when CoreMIDI reports a setup
/// change.
final class TimecodeService: ObservableObject {
    static let shared = TimecodeService()
    /// True once `shared` exists and listens to MIDI, so readers that shouldn't open MIDI
    /// themselves (shared values) can tell.
    private(set) static var hasStarted = false

    /// Sources currently on the system, sorted by name, for the module's settings.
    @Published private(set) var sources: [TimecodeMIDISource] = []

    /// One driver per stream a tile asked for; key nil is Automatic.
    private var drivers: [Int32?: TimecodeChannelDriver] = [:]

    // CoreMIDI state, touched only on `midiQueue`: client/port calls can block for a long
    // time when a third-party driver misbehaves, so they stay off the main thread.
    private let midiQueue = DispatchQueue(label: "Relay.TimecodeService.MIDI")
    private nonisolated(unsafe) var client = MIDIClientRef()
    private nonisolated(unsafe) var inputPort = MIDIPortRef()
    private nonisolated(unsafe) var connectedSourceIDs: Set<Int32> = []

    /// Read on CoreMIDI's thread by the read proc.
    nonisolated let router: TimecodeSourceRouter

    /// `startsMIDI` false is for tests, which feed bytes with `ingest(bytes:sourceID:)`.
    init(startsMIDI: Bool = true) {
        let owner = TimecodeServiceRef()
        router = TimecodeSourceRouter { sourceID in
            // A stream started, jumped or changed rate: redraw its tiles now rather than at
            // the next idle tick.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { owner.service?.streamChanged(sourceID) }
            }
        }
        owner.service = self
        if startsMIDI {
            Self.hasStarted = true
            let refCon = Unmanaged.passUnretained(self).toOpaque()
            midiQueue.async { [weak self] in
                self?.setUpMIDI(refCon: refCon)
            }
        }
    }

    /// The stream for a module's stored source: -1 (or any value CoreMIDI can't use) is
    /// Automatic, which merges every source.
    func channel(forStoredSourceID storedID: Int) -> TimecodeChannel {
        let key: Int32? = storedID == -1 ? nil : Int32(exactly: storedID)
        if let existing = drivers[key] { return existing.channel }
        let router = self.router
        let driver = TimecodeChannelDriver(kind: .midi, sourceName: sourceName(for: key)) {
            router.reading(forSourceID: key, nowNs: TimecodeHostClock.nowNs())
        }
        drivers[key] = driver
        driver.refresh()
        return driver.channel
    }

    private func sourceName(for key: Int32?) -> String {
        guard let key else { return "any MIDI input" }
        if DAWHUIVirtualPorts.isVirtualInput(key) { return DAWHUIVirtualPorts.inputName }
        return sources.first { $0.id == key }?.name ?? "the saved MIDI input"
    }

    /// Re-reads the source list and connects any new source (the settings Refresh button).
    nonisolated func refreshSources() {
        midiQueue.async { [weak self] in
            self?.connectNewSources()
        }
    }

    /// Test hook: feed bytes as if they came from `sourceID`.
    func ingest(bytes: [UInt8], sourceID: Int32?, hostTimeNs: UInt64 = TimecodeHostClock.nowNs()) {
        router.handle(bytes: bytes, sourceID: sourceID, hostTimeNs: hostTimeNs)
    }

    // MARK: - Delivery (main)

    fileprivate func streamChanged(_ sourceID: Int32?) {
        drivers[sourceID]?.refresh()
    }

    private func renameDrivers() {
        for (key, driver) in drivers { driver.sourceName = sourceName(for: key) }
    }

    // MARK: - CoreMIDI (midiQueue)

    private nonisolated func setUpMIDI(refCon: UnsafeMutableRawPointer) {
        RelayMIDIClientSetup.prepare()
        MIDIClientCreateWithBlock("RelayTimecodeClient" as CFString, &client) { [weak self] notification in
            // Runs on a CoreMIDI thread. A device was added, removed or renamed.
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            self?.refreshSources()
        }
        MIDIInputPortCreate(client, "TimecodeIn" as CFString, timecodeMIDIReadProc, refCon, &inputPort)
        connectNewSources()
    }

    private nonisolated func connectNewSources() {
        guard inputPort != 0 else { return }
        var present: Set<Int32> = []
        var listed: [TimecodeMIDISource] = []

        for index in 0..<MIDIGetNumberOfSources() {
            let endpoint = MIDIGetSource(index)
            guard endpoint != 0 else { continue }
            // Relay's own MTC out and HUI out ports: reading them back could loop timecode
            // between devices. ("Relay HUI In" feeds the router directly.)
            if RelayOwnMIDIEndpoint.isOwn(endpoint) {
                continue
            }
            var uniqueID: Int32 = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)
            var nameRef: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &nameRef)
            let name = (nameRef?.takeRetainedValue() as String?) ?? "MIDI Source \(index + 1)"
            listed.append(TimecodeMIDISource(id: uniqueID, name: name))
            present.insert(uniqueID)

            guard !connectedSourceIDs.contains(uniqueID) else { continue }
            // The unique ID rides along as the connection refCon so packets can be routed
            // to the right source's parser.
            MIDIPortConnectSource(inputPort, endpoint, UnsafeMutableRawPointer(bitPattern: Int(uniqueID)))
            connectedSourceIDs.insert(uniqueID)
        }
        // A removed source is disconnected by CoreMIDI; forget it so a re-plug reconnects.
        connectedSourceIDs.formIntersection(present)

        let sorted = listed.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sources != sorted else { return }
                self.sources = sorted
                self.renameDrivers()
            }
        }
    }
}

/// Lets the router's CoreMIDI-thread callback reach the service on the main actor without
/// keeping it alive.
nonisolated private final class TimecodeServiceRef: @unchecked Sendable {
    weak var service: TimecodeService?
}

// MARK: - CoreMIDI read callback

private nonisolated func timecodeMIDIReadProc(
    pktList: UnsafePointer<MIDIPacketList>,
    readProcRefCon: UnsafeMutableRawPointer?,
    srcConnRefCon: UnsafeMutableRawPointer?
) {
    guard let readProcRefCon else { return }
    let service = Unmanaged<TimecodeService>.fromOpaque(readProcRefCon).takeUnretainedValue()
    let sourceID: Int32? = srcConnRefCon.flatMap { Int32(truncatingIfNeeded: Int(bitPattern: $0)) }
    MIDIPacketListParser.forEachPacket(in: pktList) { packet in
        let bytes = MIDIPacketListParser.extractBytes(packet: packet.pointee)
        guard !bytes.isEmpty else { return }
        let hostTimeNs = TimecodeHostClock.nanoseconds(fromMachTicks: packet.pointee.timeStamp)
        service.router.handle(bytes: bytes, sourceID: sourceID, hostTimeNs: hostTimeNs)
    }
}
