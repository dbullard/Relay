//
//  MTCOutputService.swift
//  Relay
//
//  Sends MIDI timecode from a timecode Relay receives (another Relay device over the link,
//  or an LTC input) to a MIDI output or to Relay's own "Relay Timecode" virtual port, so
//  lighting, video and DAW apps can chase it without a Network MIDI session (macOS).
//

import Foundation
import Combine
import CoreMIDI

/// Which timecode MTC out sends.
nonisolated enum MTCOutSource: Hashable, Sendable {
    case off
    /// Another Relay device, followed over the Relay link.
    case link(deviceID: String)
    /// An LTC audio input on this Mac.
    case ltc(LTCInputRef)

    init(storedValue: String?) {
        switch storedValue {
        case let value? where value.hasPrefix("link:") && value.count > "link:".count:
            self = .link(deviceID: String(value.dropFirst("link:".count)))
        case let value? where value.hasPrefix("ltc:"):
            if let ref = LTCInputRef(storedValue: value) { self = .ltc(ref) } else { self = .off }
        default:
            self = .off
        }
    }

    var storedValue: String {
        switch self {
        case .off: return "off"
        case .link(let deviceID): return "link:\(deviceID)"
        case .ltc(let ref): return ref.storedValue
        }
    }
}

/// Where MTC out goes.
nonisolated enum MTCOutDestination: Hashable, Sendable {
    /// Relay's own virtual source, which other apps on this Mac list as an input.
    case virtualPort
    /// A MIDI destination, by CoreMIDI unique ID.
    case midi(Int32)

    init(storedValue: String?) {
        if let value = storedValue, value.hasPrefix("midi:"), let id = Int32(value.dropFirst("midi:".count)) {
            self = .midi(id)
        } else {
            self = .virtualPort
        }
    }

    var storedValue: String {
        switch self {
        case .virtualPort: return "virtual"
        case .midi(let id): return "midi:\(id)"
        }
    }
}

/// A CoreMIDI property on Relay's virtual source, so Relay never reads its own output back
/// in as a timecode input (which could loop between devices).
nonisolated var relayTimecodeOutputProperty: CFString { "RelayTimecodeOutput" as CFString }


/// What `MTCOutputService` drives (a fake in tests, so they never create a MIDI port).
protocol MTCOutputDriving: AnyObject, Sendable {
    func configure(provider: MTCOutputEngine.ReadingProvider?, destination: MTCOutDestination)
    var status: (reading: LinkTimecodeFollowerClock.Reading?, sendFailed: Bool) { get }
}

/// Runs the generator on its own thread and sends what it produces. Thread-safe.
nonisolated final class MTCOutputEngine: MTCOutputDriving, @unchecked Sendable {
    typealias ReadingProvider = @Sendable (_ nowNs: UInt64) -> LinkTimecodeFollowerClock.Reading?

    static let virtualPortName = "Relay Timecode"
    /// Messages are sent this far ahead of their time; CoreMIDI timestamps carry the exact time.
    static let lookaheadNs: UInt64 = 1_500_000
    /// Longest sleep, so a source that starts is noticed quickly.
    static let idleSleepNs: UInt64 = 20_000_000

    private let lock = NSLock()
    private var provider: ReadingProvider?
    private var destination: MTCOutDestination = .virtualPort
    private var generator = MTCGenerator()
    private var thread: Thread?
    private var generation = 0
    private var lastReading: LinkTimecodeFollowerClock.Reading?
    private var sendFailed = false

    /// One engine thread's CoreMIDI objects; each thread makes and disposes its own.
    private final class MIDIPorts {
        var client = MIDIClientRef()
        var outputPort = MIDIPortRef()
        var virtualSource = MIDIEndpointRef()

        init() {
            RelayMIDIClientSetup.prepare()
            guard MIDIClientCreateWithBlock("RelayMTCOut" as CFString, &client, nil) == noErr else { return }
            MIDIOutputPortCreate(client, "RelayMTCOutPort" as CFString, &outputPort)
            if MIDISourceCreateWithProtocol(client, MTCOutputEngine.virtualPortName as CFString, ._1_0, &virtualSource) == noErr {
                MIDIObjectSetIntegerProperty(virtualSource, relayTimecodeOutputProperty, 1)
            }
        }

        func dispose() {
            if virtualSource != 0 { MIDIEndpointDispose(virtualSource) }
            if outputPort != 0 { MIDIPortDispose(outputPort) }
            if client != 0 { MIDIClientDispose(client) }
            virtualSource = 0
            outputPort = 0
            client = 0
        }
    }

    func configure(provider: ReadingProvider?, destination: MTCOutDestination) {
        lock.lock()
        let destinationChanged = destination != self.destination
        self.provider = provider
        self.destination = destination
        if destinationChanged { generator.reset() }
        let needsThread = provider != nil && thread == nil
        if provider == nil {
            generation += 1
            thread = nil
            generator.reset()
            lastReading = nil
        }
        var started: Thread?
        if needsThread {
            generation += 1
            let myGeneration = generation
            let thread = Thread { [weak self] in self?.runLoop(generation: myGeneration) }
            thread.name = "Relay.MTCOut"
            thread.qualityOfService = .userInteractive
            self.thread = thread
            started = thread
        }
        lock.unlock()
        started?.start()
    }

    /// The last reading the engine sent from, and whether the last send failed (for status).
    var status: (reading: LinkTimecodeFollowerClock.Reading?, sendFailed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (lastReading, sendFailed)
    }

    // MARK: - Thread

    private func runLoop(generation myGeneration: Int) {
        let ports = MIDIPorts()
        defer { ports.dispose() }
        while true {
            lock.lock()
            guard generation == myGeneration, let provider else {
                lock.unlock()
                break
            }
            let destination = self.destination
            lock.unlock()

            let now = TimecodeHostClock.nowNs()
            let reading = provider(now)
            lock.lock()
            let step = generator.step(reading: reading, nowNs: now, horizonNs: now + Self.lookaheadNs)
            lastReading = reading
            lock.unlock()

            var failed = false
            for message in step.messages where !send(message, to: destination, ports: ports) { failed = true }
            if !step.messages.isEmpty {
                lock.lock()
                sendFailed = failed
                lock.unlock()
            }

            let after = TimecodeHostClock.nowNs()
            var wake = after + Self.idleSleepNs
            if let due = step.nextDueNs { wake = min(wake, due > Self.lookaheadNs ? due - Self.lookaheadNs : due) }
            if wake > after { Thread.sleep(forTimeInterval: Double(wake - after) / 1e9) }
        }
    }

    private func send(_ message: MTCGenerator.Message, to destination: MTCOutDestination, ports: MIDIPorts) -> Bool {
        let packets = MTCGenerator.universalPackets(for: message.bytes)
        guard !packets.isEmpty else { return false }
        let timestamp = TimecodeHostClock.machTicks(fromNanoseconds: message.timeNs)
        let size = 256
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIEventList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIEventList.self, capacity: 1)
        var packet: UnsafeMutablePointer<MIDIEventPacket>? = MIDIEventListInit(list, ._1_0)
        for words in packets {
            guard let current = packet else { return false }
            packet = words.withUnsafeBufferPointer { buffer in
                MIDIEventListAdd(list, size, current, timestamp, buffer.count, buffer.baseAddress!)
            }
        }
        guard packet != nil else { return false }

        switch destination {
        case .virtualPort:
            guard ports.virtualSource != 0 else { return false }
            return MIDIReceivedEventList(ports.virtualSource, list) == noErr
        case .midi(let uniqueID):
            guard ports.outputPort != 0, let endpoint = Self.destination(uniqueID: uniqueID) else { return false }
            return MIDISendEventList(ports.outputPort, endpoint, list) == noErr
        }
    }

    private static func destination(uniqueID: Int32) -> MIDIEndpointRef? {
        var object = MIDIObjectRef()
        var type = MIDIObjectType.other
        guard MIDIObjectFindByUniqueID(uniqueID, &object, &type) == noErr,
              type == .destination || type == .externalDestination else { return nil }
        return object
    }
}

/// The MTC out setting: which timecode to send and where, saved in defaults.
final class MTCOutputService: ObservableObject {
    static let shared = MTCOutputService()
    static let sourceDefaultsKey = "timecode_mtc_out_source"
    static let sourceNameDefaultsKey = "timecode_mtc_out_source_name"
    static let destinationDefaultsKey = "timecode_mtc_out_destination"

    @Published private(set) var source: MTCOutSource
    /// The followed device's (or LTC input's) name when it was chosen.
    @Published private(set) var sourceName: String?
    @Published private(set) var destination: MTCOutDestination
    @Published private(set) var destinations: [MIDIDestinationOption] = []

    private let defaults: UserDefaults
    private let engine: MTCOutputDriving
    private let linkReader: (_ deviceID: String, _ name: String?) -> MTCOutputEngine.ReadingProvider
    private let ltcReader: (_ ref: LTCInputRef) -> (provider: MTCOutputEngine.ReadingProvider, release: () -> Void)
    private var releaseSource: (() -> Void)?

    init(
        defaults: UserDefaults = .standard,
        engine: MTCOutputDriving = MTCOutputEngine(),
        linkReader: ((_ deviceID: String, _ name: String?) -> MTCOutputEngine.ReadingProvider)? = nil,
        ltcReader: ((_ ref: LTCInputRef) -> (provider: MTCOutputEngine.ReadingProvider, release: () -> Void))? = nil
    ) {
        self.defaults = defaults
        self.engine = engine
        self.linkReader = linkReader ?? { deviceID, name in
            LinkTimecodeHub.shared.outputReader(forDeviceID: deviceID, name: name)
        }
        self.ltcReader = ltcReader ?? { ref in
            let capture = LTCInputService.shared.capture(for: ref)
            capture.addUser("mtc-out")
            return ({ now in capture.reading(nowNs: now) }, { capture.removeUser("mtc-out") })
        }
        source = MTCOutSource(storedValue: defaults.string(forKey: Self.sourceDefaultsKey))
        sourceName = defaults.string(forKey: Self.sourceNameDefaultsKey)
        destination = MTCOutDestination(storedValue: defaults.string(forKey: Self.destinationDefaultsKey))
        apply()
    }

    func setSource(_ newSource: MTCOutSource, name: String?) {
        guard newSource != source || name != sourceName else { return }
        let sourceChanged = newSource != source
        source = newSource
        sourceName = name
        defaults.set(newSource.storedValue, forKey: Self.sourceDefaultsKey)
        defaults.set(name, forKey: Self.sourceNameDefaultsKey)
        if sourceChanged { apply() }
    }

    func setDestination(_ newDestination: MTCOutDestination) {
        guard newDestination != destination else { return }
        destination = newDestination
        defaults.set(newDestination.storedValue, forKey: Self.destinationDefaultsKey)
        apply()
    }

    func refreshDestinations() {
        let list = MIDIDestinationDiscovery.currentDestinations()
        if list != destinations { destinations = list }
    }

    /// One line for the settings: what MTC out is doing right now.
    func statusLine() -> String? {
        guard source != .off else { return nil }
        if Self.needsChosenOutput(destination) { return "Choose a MIDI output to send timecode" }
        let (reading, failed) = engine.status
        if failed {
            return destination == .virtualPort ? "Can't send on the Relay Timecode port" : "Can't send to that MIDI output"
        }
        let name = sourceName ?? "the source"
        switch reading?.status {
        case .locked?, .freewheel?:
            let rate = reading?.rate.map { " at \($0.displayName)" } ?? ""
            return "Sending MTC\(rate)"
        case .stopped?: return "Stopped (sent the stop position)"
        case .noSignal?: return "No timecode from \(name)"
        case .lost?: return "Link to \(name) lost; MTC stopped"
        case .ended?: return "\(name) stopped sharing"
        case .waiting?, nil: return "Waiting for \(name)"
        }
    }

    /// True on iPad until a real MIDI output is chosen: iPadOS doesn't let Relay make its
    /// own port (that needs background audio, which Relay doesn't use).
    nonisolated static func needsChosenOutput(_ destination: MTCOutDestination) -> Bool {
        #if os(iOS)
        return destination == .virtualPort
        #else
        return false
        #endif
    }

    private func apply() {
        releaseSource?()
        releaseSource = nil
        let provider: MTCOutputEngine.ReadingProvider?
        switch source {
        case _ where Self.needsChosenOutput(destination):
            provider = nil
        case .off:
            provider = nil
        case .link(let deviceID):
            provider = linkReader(deviceID, sourceName)
        case .ltc(let ref):
            let reader = ltcReader(ref)
            provider = reader.provider
            releaseSource = reader.release
        }
        engine.configure(provider: provider, destination: destination)
    }
}
