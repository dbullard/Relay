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

/// What a Timecode tile reads: one MTC stream, either from a chosen source or from every
/// source at once (Automatic).
final class TimecodeChannel: ObservableObject {
    @Published private(set) var timecodeString: String = "--:--:--:--"
    @Published private(set) var isLocked: Bool = false
    @Published private(set) var frameRateLabel: String = "Unknown"
    /// When the last MTC frame arrived. Not published (it changes every frame); tiles read
    /// it when `isLocked` drops, to say how old the frozen value is.
    private(set) var lastFrameAt: Date?

    /// Lock drops this long after the last quarter frame.
    static let lockTimeout: TimeInterval = 0.5

    private var lockTimer: Timer?

    func apply(_ update: MIDITimecodeUpdate, at date: Date = Date()) {
        lastFrameAt = date
        if timecodeString != update.formatted { timecodeString = update.formatted }
        if !isLocked { isLocked = true }
        if let label = update.frameRateLabel, frameRateLabel != label {
            frameRateLabel = label
        }
        lockTimer?.invalidate()
        lockTimer = Timer.scheduledTimer(withTimeInterval: Self.lockTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.isLocked = false }
        }
    }
}

/// Sends incoming MIDI bytes to one MTC parser per source plus one shared parser for
/// Automatic. Runs on CoreMIDI's thread, so its state sits behind a lock.
nonisolated final class TimecodeSourceRouter: @unchecked Sendable {
    /// `sourceID` nil is the Automatic stream.
    typealias UpdateHandler = (_ sourceID: Int32?, _ update: MIDITimecodeUpdate) -> Void

    private let lock = NSLock()
    private let automaticParser = MIDITimecodeParser()
    private var sourceParsers: [Int32: MIDITimecodeParser] = [:]
    private let onUpdate: UpdateHandler

    init(onUpdate: @escaping UpdateHandler) {
        self.onUpdate = onUpdate
        automaticParser.onUpdate = { update in onUpdate(nil, update) }
    }

    /// Feeds one packet's bytes. A nil `sourceID` (CoreMIDI gave none) reaches only Automatic.
    func handle(bytes: [UInt8], sourceID: Int32?) {
        lock.lock()
        defer { lock.unlock() }
        automaticParser.handle(bytes: bytes)
        guard let sourceID else { return }
        let parser: MIDITimecodeParser
        if let existing = sourceParsers[sourceID] {
            parser = existing
        } else {
            parser = MIDITimecodeParser()
            let onUpdate = self.onUpdate
            parser.onUpdate = { update in onUpdate(sourceID, update) }
            sourceParsers[sourceID] = parser
        }
        parser.handle(bytes: bytes)
    }
}

/// Listens to every MIDI source for MIDI Timecode and gives each Timecode tile the stream
/// it chose. Sources plugged in after launch are picked up when CoreMIDI reports a setup
/// change.
final class TimecodeService: ObservableObject {
    static let shared = TimecodeService()

    /// Sources currently on the system, sorted by name, for the module's settings.
    @Published private(set) var sources: [TimecodeMIDISource] = []

    private let automaticChannel = TimecodeChannel()
    private var sourceChannels: [Int32: TimecodeChannel] = [:]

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
        var deliver: ((Int32?, MIDITimecodeUpdate) -> Void)?
        router = TimecodeSourceRouter { sourceID, update in
            deliver?(sourceID, update)
        }
        deliver = { [weak self] sourceID, update in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.deliver(update, from: sourceID)
                }
            }
        }
        if startsMIDI {
            let refCon = Unmanaged.passUnretained(self).toOpaque()
            midiQueue.async { [weak self] in
                self?.setUpMIDI(refCon: refCon)
            }
        }
    }

    /// The stream for a module's stored source: -1 (or any value CoreMIDI can't use) is
    /// Automatic, which merges every source.
    func channel(forStoredSourceID storedID: Int) -> TimecodeChannel {
        guard storedID != -1, let sourceID = Int32(exactly: storedID) else {
            return automaticChannel
        }
        if let existing = sourceChannels[sourceID] { return existing }
        let channel = TimecodeChannel()
        sourceChannels[sourceID] = channel
        return channel
    }

    /// Re-reads the source list and connects any new source (the settings Refresh button).
    nonisolated func refreshSources() {
        midiQueue.async { [weak self] in
            self?.connectNewSources()
        }
    }

    /// Test hook: feed bytes as if they came from `sourceID`.
    func ingest(bytes: [UInt8], sourceID: Int32?) {
        router.handle(bytes: bytes, sourceID: sourceID)
    }

    // MARK: - Delivery (main)

    private func deliver(_ update: MIDITimecodeUpdate, from sourceID: Int32?) {
        if let sourceID {
            // Only sources a tile asked for get a channel; others still reach Automatic.
            sourceChannels[sourceID]?.apply(update)
        } else {
            automaticChannel.apply(update)
        }
    }

    // MARK: - CoreMIDI (midiQueue)

    private nonisolated func setUpMIDI(refCon: UnsafeMutableRawPointer) {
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
            }
        }
    }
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
        service.router.handle(bytes: bytes, sourceID: sourceID)
    }
}
