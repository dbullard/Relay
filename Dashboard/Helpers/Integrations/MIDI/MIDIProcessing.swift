//
//  MIDIProcessing.swift
//  Relay
//
//  Shared MIDI parsing/sending helpers (Yamaha + timecode)
//

import Foundation
import CoreMIDI

extension Notification.Name {
    nonisolated static let midiReceiveMessageDidArrive = Notification.Name("midiReceiveMessageDidArrive")
    nonisolated static let midiReceiveProgramChangeDidArrive = Notification.Name("midiReceiveProgramChangeDidArrive")
}

enum MIDIMessageKind: String, Codable, CaseIterable {
    case noteOn
    case noteOff
    case programChange
    case controlChange
    case sysex
}

struct MIDIMessageEvent {
    var kind: MIDIMessageKind
    var channel: Int?
    var program: Int?
    var note: Int?
    var velocity: Int?
    var control: Int?
    var value: Int?
    var sysex: [UInt8]?
    var rawBytes: [UInt8]
    var sourceID: Int32?
}

struct MIDIProgramChangeEvent {
    var program: Int
    var channel: Int
    var sourceID: Int32?
}

struct MIDIDestinationOption: Identifiable, Hashable {
    var id: Int32
    var name: String
}

enum MIDIDestinationDiscovery {
    static func currentDestinations() -> [MIDIDestinationOption] {
        let count = MIDIGetNumberOfDestinations()
        var result: [MIDIDestinationOption] = []

        for i in 0..<count {
            let endpoint = MIDIGetDestination(i)
            // Relay's own "Relay HUI In": sending there would loop back into Relay.
            guard endpoint != 0, !RelayOwnMIDIEndpoint.isOwn(endpoint) else { continue }

            var uniqueID: Int32 = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)

            var nameRef: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &nameRef)
            let name = (nameRef?.takeRetainedValue() as String?) ?? "MIDI Destination \(i)"

            result.append(MIDIDestinationOption(id: uniqueID, name: name))
        }

        return result
    }
}

/// CoreMIDI sends every client's change notices (device added, removed, renamed) to the run
/// loop of the thread that created the process's *first* MIDI client. Relay makes its
/// clients on GCD queues so a hung driver can't freeze the UI, but a GCD thread never runs
/// its run loop: if one of those came first, no client in Relay ever heard a device plugged
/// in. Calling `prepare()` before any `MIDIClientCreate*` makes the first client on a
/// dedicated thread that keeps its run loop running, so notices always arrive.
nonisolated enum RelayMIDIClientSetup {
    static func prepare() {
        _ = started
    }

    private static let started: Bool = {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            var client = MIDIClientRef()
            MIDIClientCreateWithBlock("RelayMIDINotices" as CFString, &client) { _ in }
            ready.signal()
            // A timer keeps the run loop alive even if CoreMIDI hasn't added its source yet.
            let keepAlive = Timer(timeInterval: 3600, repeats: true) { _ in }
            RunLoop.current.add(keepAlive, forMode: .default)
            while true {
                RunLoop.current.run(mode: .default, before: .distantFuture)
            }
        }
        thread.name = "Relay CoreMIDI notices"
        thread.qualityOfService = .userInitiated
        thread.start()
        // A misbehaving MIDI driver can stall client creation; don't hold callers forever.
        return ready.wait(timeout: .now() + 10) == .success
    }()
}

/// Not on the main actor: sends come from the automation executor and tiles, and CoreMIDI's
/// change notice arrives on its own thread. The destination cache is guarded by `cacheLock`.
nonisolated final class MIDISendManager: @unchecked Sendable {
    static let shared = MIDISendManager()

    private var client = MIDIClientRef()
    private var outputPort = MIDIPortRef()

    private var destinationsByID: [Int32: MIDIEndpointRef] = [:]
    private var destinationOrder: [Int32] = []
    /// Guards the destination cache: CoreMIDI's change notice arrives on its own thread.
    private let cacheLock = NSLock()
    private struct RecentSend {
        let timestamp: TimeInterval
        let destinationID: Int32?
    }
    private var recentSignatures: [String: RecentSend] = [:]
    private let signatureWindow: TimeInterval = 2.0
    private let signatureQueue = DispatchQueue(label: "Relay.MIDISendManager.Signatures")

    private init() {
        // When a device is added, removed or comes back, the cached endpoints may be stale
        // (a re-plugged interface can return as a new endpoint): rescan on the next send.
        RelayMIDIClientSetup.prepare()
        MIDIClientCreateWithBlock("RelayMIDISend" as CFString, &client) { [weak self] notification in
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            self?.invalidateDestinations()
        }
        MIDIOutputPortCreate(client, "RelayMIDISendOut" as CFString, &outputPort)
        refreshDestinations()
    }

    private func invalidateDestinations() {
        cacheLock.lock()
        destinationsByID.removeAll()
        destinationOrder.removeAll()
        cacheLock.unlock()
    }

    func refreshDestinations() {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        refreshDestinationsLocked()
    }

    private func refreshDestinationsLocked() {
        destinationsByID.removeAll()
        destinationOrder.removeAll()

        let count = MIDIGetNumberOfDestinations()
        for i in 0..<count {
            let endpoint = MIDIGetDestination(i)
            guard endpoint != 0, !RelayOwnMIDIEndpoint.isOwn(endpoint) else { continue }

            var uniqueID: Int32 = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)

            destinationsByID[uniqueID] = endpoint
            destinationOrder.append(uniqueID)
        }
    }

    func destination(for uniqueID: Int32?) -> MIDIEndpointRef? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if destinationsByID.isEmpty {
            refreshDestinationsLocked()
        }

        if let uniqueID {
            if let cached = destinationsByID[uniqueID] {
                return cached
            }
            // A device connected after the last scan isn't cached yet: rescan once.
            refreshDestinationsLocked()
            return destinationsByID[uniqueID]
        }

        if let firstId = destinationOrder.first {
            return destinationsByID[firstId]
        }

        return nil
    }

    @discardableResult
    func send(bytes: [UInt8], to uniqueID: Int32?) -> Bool {
        guard !bytes.isEmpty else { return false }
        guard let destination = destination(for: uniqueID) else { return false }

        registerOutgoing(bytes, destinationID: uniqueID)

        let listSize = MemoryLayout<MIDIPacketList>.size + bytes.count
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { rawPtr.deallocate() }

        let packetListPtr = rawPtr.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(packetListPtr)

        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            _ = MIDIPacketListAdd(packetListPtr, listSize, packet, 0, buffer.count, base)
        }

        var status = MIDISend(outputPort, destination, packetListPtr)
        if status != noErr {
            // The cached endpoint may have gone away between the change notice and this send.
            refreshDestinations()
            if let fresh = self.destination(for: uniqueID), fresh != destination {
                status = MIDISend(outputPort, fresh, packetListPtr)
            }
        }
        return status == noErr
    }

    func shouldSuppressIncoming(_ bytes: [UInt8], sourceID: Int32? = nil) -> Bool {
        let signature = midiSignature(bytes)
        let now = Date().timeIntervalSince1970
        return signatureQueue.sync {
            if let last = recentSignatures[signature], (now - last.timestamp) <= signatureWindow {
                return true
            }
            if let sourceID {
                if recentSignatures.values.contains(where: { send in
                    send.destinationID == sourceID && (now - send.timestamp) <= signatureWindow
                }) {
                    return true
                }
            }
            return false
        }
    }

    private func registerOutgoing(_ bytes: [UInt8], destinationID: Int32?) {
        let signature = midiSignature(bytes)
        let now = Date().timeIntervalSince1970
        signatureQueue.async {
            self.recentSignatures[signature] = RecentSend(timestamp: now, destinationID: destinationID)
            self.recentSignatures = self.recentSignatures.filter { (_, send) in
                (now - send.timestamp) <= self.signatureWindow
            }
        }
    }

    private func midiSignature(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

final class YamahaMIDIBridge {
    var onProgramChange: ((MIDIProgramChangeEvent) -> Void)?

    private var programChangeMappings: [Int: YamahaSceneRef] = [:]
    private var preferredMIDISourceID: Int32?
    private var preferredMIDIDestinationID: Int32?

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var outputPort = MIDIPortRef()
    private var connectedSources: [MIDIEndpointRef] = []
    private var outputDestination: MIDIEndpointRef?
    /// False once the console service stops listening, so a setup change doesn't reconnect.
    private var wantsInput = false

    init() {
        setupMIDI()
    }

    func updateMappings(_ mappings: [Int: YamahaSceneRef]) {
        programChangeMappings = mappings
    }

    func updatePreferredSource(_ uniqueID: Int32?) {
        preferredMIDISourceID = uniqueID
        refreshConnections()
    }

    func updatePreferredDestination(_ uniqueID: Int32?) {
        preferredMIDIDestinationID = uniqueID
        refreshDestination()
    }

    func refreshConnections() {
        guard inputPort != 0 else { return }
        wantsInput = true
        disconnectAllSources()

        let sourceCount = MIDIGetNumberOfSources()
        for i in 0..<sourceCount {
            let source = MIDIGetSource(i)
            guard source != 0, !RelayOwnMIDIEndpoint.isOwn(source) else { continue }

            if let preferred = preferredMIDISourceID {
                var uniqueID: Int32 = 0
                MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &uniqueID)
                if uniqueID != preferred { continue }
            }

            MIDIPortConnectSource(inputPort, source, nil)
            connectedSources.append(source)
        }
    }

    func refreshDestination() {
        guard outputPort != 0 else { return }
        outputDestination = nil

        let destCount = MIDIGetNumberOfDestinations()
        for i in 0..<destCount {
            let dest = MIDIGetDestination(i)
            guard dest != 0, !RelayOwnMIDIEndpoint.isOwn(dest) else { continue }

            if let preferred = preferredMIDIDestinationID {
                var uniqueID: Int32 = 0
                MIDIObjectGetIntegerProperty(dest, kMIDIPropertyUniqueID, &uniqueID)
                if uniqueID != preferred { continue }
            }

            outputDestination = dest
            break
        }
    }

    func sendProgramChange(_ program: Int) {
        guard let destination = outputDestination else { return }

        let pc = UInt8(max(0, min(127, program)))
        let status: UInt8 = 0xC0
        var packetList = MIDIPacketList()
        let bytes: [UInt8] = [status, pc]
        withUnsafeMutablePointer(to: &packetList) { pktListPtr in
            var packet = MIDIPacketListInit(pktListPtr)
            bytes.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    packet = MIDIPacketListAdd(pktListPtr, 1024, packet, 0, buffer.count, base)
                }
            }
            MIDISend(outputPort, destination, pktListPtr)
        }
    }

    func resolvedScene(for program: Int) -> YamahaSceneRef? {
        programChangeMappings[program]
    }

    func disconnectSources() {
        wantsInput = false
        disconnectAllSources()
    }

    private func disconnectAllSources() {
        guard inputPort != 0 else { return }
        for src in connectedSources {
            MIDIPortDisconnectSource(inputPort, src)
        }
        connectedSources.removeAll()
    }

    private func setupMIDI() {
        // A console's MIDI interface plugged in (or a network session started) after this
        // bridge was set up is picked up when CoreMIDI reports the change.
        let box = YamahaMIDIBridgeRef(self)
        RelayMIDIClientSetup.prepare()
        MIDIClientCreateWithBlock("RelayYamahaClient" as CFString, &client, Self.makeSetupChangeBlock(box))
        MIDIInputPortCreate(client, "YamahaIn" as CFString, yamahaMidiReadProc, Unmanaged.passUnretained(self).toOpaque(), &inputPort)
        MIDIOutputPortCreate(client, "YamahaOut" as CFString, &outputPort)
    }

    /// Built outside the main actor: CoreMIDI calls it on its own thread, and the work hops
    /// to the main thread where the bridge lives.
    private nonisolated static func makeSetupChangeBlock(_ box: YamahaMIDIBridgeRef) -> MIDINotifyBlock {
        { notification in
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let bridge = box.bridge else { return }
                    if bridge.wantsInput { bridge.refreshConnections() }
                    bridge.refreshDestination()
                }
            }
        }
    }

    fileprivate func handlePacketList(_ pktList: UnsafePointer<MIDIPacketList>) {
        MIDIPacketListParser.forEachPacket(in: pktList) { packet in
            let length = Int(packet.pointee.length)
            if length > 0 {
                let bytes = MIDIPacketListParser.extractBytes(packet: packet.pointee)
                MIDIMessageParser.parseMessages(bytes: bytes) { event in
                    if event.kind == .programChange, let program = event.program, let channel = event.channel {
                        onProgramChange?(MIDIProgramChangeEvent(program: program, channel: channel, sourceID: nil))
                    }
                }
            }
        }
    }
}

nonisolated private final class YamahaMIDIBridgeRef: @unchecked Sendable {
    weak var bridge: YamahaMIDIBridge?
    init(_ bridge: YamahaMIDIBridge) { self.bridge = bridge }
}

private let yamahaMidiReadProc: MIDIReadProc = { pktList, readProcRefCon, srcConnRefCon in
    guard let readProcRefCon else { return }
    let bridge = Unmanaged<YamahaMIDIBridge>.fromOpaque(readProcRefCon).takeUnretainedValue()
    bridge.handlePacketList(pktList)
}

/// Not on the main actor: CoreMIDI calls its change notice and read proc on its own
/// threads, and all of its state lives on `midiQueue`. (A main-actor notice block was
/// never run when CoreMIDI called it off the main thread.)
nonisolated final class MIDIGlobalReceiveManager: @unchecked Sendable {
    static let shared = MIDIGlobalReceiveManager()

    /// All CoreMIDI calls (client/port setup, connect/disconnect) happen on this serial
    /// queue. CoreMIDI calls can block for tens of seconds if a third-party CoreMIDI
    /// driver/agent is misbehaving, so keeping them off the main thread prevents that
    /// from freezing the UI (setGlobalListening is called while applying a document's
    /// settings snapshot during file open).
    private let midiQueue = DispatchQueue(label: "Relay.MIDIGlobalReceiveManager")

    private var isEnabled: Bool = false
    private var preferredSourceID: Int32?

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    /// What this port is connected to now, by CoreMIDI unique ID.
    private var connectedSources: [Int32: MIDIEndpointRef] = [:]

    private init() {
        midiQueue.async { [self] in
            setupMIDI()
        }
    }

    func setGlobalListening(enabled: Bool, preferredSourceID: Int32?) {
        midiQueue.async { [self] in
            isEnabled = enabled
            self.preferredSourceID = preferredSourceID
            refreshConnections()
        }
    }

    /// The unique IDs of the sources MIDI Receive triggers hear right now. For tests.
    func connectedSourceIDs() -> Set<Int32> {
        midiQueue.sync { Set(connectedSources.keys) }
    }

    /// The listening settings last applied. For tests, to put them back.
    func listeningState() -> (enabled: Bool, preferredSourceID: Int32?) {
        midiQueue.sync { (isEnabled, preferredSourceID) }
    }

    private func setupMIDI() {
        // The notify block runs when a device or network session is added, removed or
        // changed. Without it a MIDI interface plugged in (or a network session started)
        // after listening began was never heard until Relay relaunched or Settings changed.
        RelayMIDIClientSetup.prepare()
        MIDIClientCreateWithBlock("RelayGlobalMIDI" as CFString, &client) { [weak self] notification in
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            guard let self else { return }
            self.midiQueue.async { self.refreshConnections() }
        }
        MIDIInputPortCreate(client, "RelayGlobalIn" as CFString, midiGlobalReadProc, Unmanaged.passUnretained(self).toOpaque(), &inputPort)
    }

    /// Brings the port's connections in line with the sources present now. Sources already
    /// connected stay connected, so a setup change doesn't drop messages from the others.
    private func refreshConnections() {
        guard inputPort != 0 else { return }

        var present: [MIDISourceConnectionPlan.Source] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(i)
            // Relay's own virtual ports (HUI out, MTC out) would echo Relay's output into triggers.
            guard source != 0, !RelayOwnMIDIEndpoint.isOwn(source) else { continue }
            var uniqueID: Int32 = 0
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &uniqueID)
            present.append(.init(uniqueID: uniqueID, endpoint: source))
        }

        let plan = MIDISourceConnectionPlan.make(
            present: present,
            connected: connectedSources,
            isEnabled: isEnabled,
            preferredSourceID: preferredSourceID
        )
        for (uniqueID, endpoint) in plan.disconnect {
            MIDIPortDisconnectSource(inputPort, endpoint)
            connectedSources[uniqueID] = nil
        }
        for source in plan.connect {
            let refCon = UnsafeMutableRawPointer(bitPattern: Int(source.uniqueID))
            MIDIPortConnectSource(inputPort, source.endpoint, refCon)
            connectedSources[source.uniqueID] = source.endpoint
        }
    }

    fileprivate func handlePacketList(_ pktList: UnsafePointer<MIDIPacketList>, sourceID: Int32?) {
        MIDIPacketListParser.forEachPacket(in: pktList) { packet in
            let length = Int(packet.pointee.length)
            if length > 0 {
                let bytes = MIDIPacketListParser.extractBytes(packet: packet.pointee)
                MIDIMessageParser.parseMessages(bytes: bytes) { event in
                    var info: [AnyHashable: Any] = [
                        "kind": event.kind.rawValue,
                        "rawBytes": event.rawBytes,
                        "sourceID": event.sourceID ?? (sourceID ?? -1)
                    ]
                    if let channel = event.channel { info["channel"] = channel }
                    if let program = event.program { info["program"] = program }
                    if let note = event.note { info["note"] = note }
                    if let velocity = event.velocity { info["velocity"] = velocity }
                    if let control = event.control { info["control"] = control }
                    if let value = event.value { info["value"] = value }
                    if let sysex = event.sysex { info["sysex"] = sysex }

                    if !MIDISendManager.shared.shouldSuppressIncoming(event.rawBytes, sourceID: event.sourceID ?? sourceID) {
                        NotificationCenter.default.post(
                            name: .midiReceiveMessageDidArrive,
                            object: nil,
                            userInfo: info
                        )
                    }

                    if event.kind == .programChange,
                       let program = event.program,
                       let channel = event.channel {
                        NotificationCenter.default.post(
                            name: .midiReceiveProgramChangeDidArrive,
                            object: nil,
                            userInfo: [
                                "program": program,
                                "channel": channel,
                                "sourceID": event.sourceID ?? (sourceID ?? -1)
                            ]
                        )
                    }
                }
            }
        }
    }
}

/// Which MIDI sources an input port should connect to or drop, given the sources present.
/// Pure, so the hot-plug rules can be tested without CoreMIDI devices.
nonisolated enum MIDISourceConnectionPlan {
    struct Source: Equatable {
        var uniqueID: Int32
        var endpoint: MIDIEndpointRef
    }

    struct Result: Equatable {
        var connect: [Source]
        var disconnect: [Int32: MIDIEndpointRef]
    }

    /// - present: the sources CoreMIDI lists now (Relay's own ports already left out).
    /// - connected: what the port is connected to, by unique ID.
    /// - preferredSourceID: one chosen source, or nil for every source.
    static func make(
        present: [Source],
        connected: [Int32: MIDIEndpointRef],
        isEnabled: Bool,
        preferredSourceID: Int32?
    ) -> Result {
        var wanted: [Int32: MIDIEndpointRef] = [:]
        var wantedOrder: [Int32] = []
        if isEnabled {
            for source in present where preferredSourceID == nil || source.uniqueID == preferredSourceID {
                guard wanted[source.uniqueID] == nil else { continue }
                wanted[source.uniqueID] = source.endpoint
                wantedOrder.append(source.uniqueID)
            }
        }

        var disconnect: [Int32: MIDIEndpointRef] = [:]
        for (uniqueID, endpoint) in connected where wanted[uniqueID] != endpoint {
            // Gone, no longer chosen, listening off, or the device came back as a new endpoint.
            disconnect[uniqueID] = endpoint
        }
        let connect = wantedOrder.compactMap { uniqueID -> Source? in
            guard let endpoint = wanted[uniqueID], connected[uniqueID] != endpoint else { return nil }
            return Source(uniqueID: uniqueID, endpoint: endpoint)
        }
        return Result(connect: connect, disconnect: disconnect)
    }
}

nonisolated private let midiGlobalReadProc: MIDIReadProc = { pktList, readProcRefCon, srcConnRefCon in
    guard let readProcRefCon else { return }
    let manager = Unmanaged<MIDIGlobalReceiveManager>.fromOpaque(readProcRefCon).takeUnretainedValue()
    let sourceID: Int32? = {
        guard let srcConnRefCon else { return nil }
        let raw = Int(bitPattern: srcConnRefCon)
        return Int32(raw)
    }()
    manager.handlePacketList(pktList, sourceID: sourceID)
}

nonisolated enum MIDIPacketListParser {
    static func forEachPacket(in packetList: UnsafePointer<MIDIPacketList>, _ body: (UnsafeMutablePointer<MIDIPacket>) -> Void) {
        let packetCount = Int(packetList.pointee.numPackets)
        guard packetCount > 0 else { return }

        let firstPacketPointer = UnsafeMutablePointer<MIDIPacket>(
            mutating: UnsafeRawPointer(packetList)
                .advanced(by: MemoryLayout<UInt32>.size)
                .assumingMemoryBound(to: MIDIPacket.self)
        )

        var packetPointer = firstPacketPointer
        for packetIndex in 0..<packetCount {
            body(packetPointer)
            if packetIndex + 1 < packetCount {
                packetPointer = MIDIPacketNext(packetPointer)
            }
        }
    }

    static func extractBytes(packet: MIDIPacket) -> [UInt8] {
        let length = Int(packet.length)
        guard length > 0 else { return [] }
        let children = Mirror(reflecting: packet.data).children
        let allBytes = children.compactMap { $0.value as? UInt8 }
        return Array(allBytes.prefix(length))
    }
}

nonisolated enum MIDIMessageParser {
    static func parseProgramChanges(bytes: [UInt8], handle: (_ program: Int, _ channel: Int) -> Void) {
        var index = 0
        while index < bytes.count - 1 {
            let status = bytes[index]
            if status >= 0xC0 && status <= 0xCF {
                let program = Int(bytes[index + 1] & 0x7F)
                let channel = Int(status & 0x0F) + 1
                handle(program, channel)
                index += 2
            } else {
                index += 1
            }
        }
    }

    static func parseMessages(bytes: [UInt8], handle: (_ event: MIDIMessageEvent) -> Void) {
        var index = 0
        var runningStatus: UInt8? = nil

        func emit(status: UInt8, data1: UInt8, data2: UInt8?) {
            let high = status & 0xF0
            let channel = Int(status & 0x0F) + 1
            let raw: [UInt8] = {
                if let data2 {
                    return [status, data1, data2]
                }
                return [status, data1]
            }()

            switch high {
            case 0x80:
                handle(MIDIMessageEvent(
                    kind: .noteOff,
                    channel: channel,
                    program: nil,
                    note: Int(data1 & 0x7F),
                    velocity: data2.map { Int($0 & 0x7F) },
                    control: nil,
                    value: nil,
                    sysex: nil,
                    rawBytes: raw,
                    sourceID: nil
                ))
            case 0x90:
                let vel = data2.map { Int($0 & 0x7F) } ?? 0
                let kind: MIDIMessageKind = (vel == 0) ? .noteOff : .noteOn
                handle(MIDIMessageEvent(
                    kind: kind,
                    channel: channel,
                    program: nil,
                    note: Int(data1 & 0x7F),
                    velocity: vel,
                    control: nil,
                    value: nil,
                    sysex: nil,
                    rawBytes: raw,
                    sourceID: nil
                ))
            case 0xB0:
                handle(MIDIMessageEvent(
                    kind: .controlChange,
                    channel: channel,
                    program: nil,
                    note: nil,
                    velocity: nil,
                    control: Int(data1 & 0x7F),
                    value: data2.map { Int($0 & 0x7F) },
                    sysex: nil,
                    rawBytes: raw,
                    sourceID: nil
                ))
            case 0xC0:
                handle(MIDIMessageEvent(
                    kind: .programChange,
                    channel: channel,
                    program: Int(data1 & 0x7F),
                    note: nil,
                    velocity: nil,
                    control: nil,
                    value: nil,
                    sysex: nil,
                    rawBytes: raw,
                    sourceID: nil
                ))
            default:
                break
            }
        }

        while index < bytes.count {
            let b = bytes[index]

            if b >= 0x80 {
                let status = b
                index += 1

                if status == 0xF0 {
                    var sysex: [UInt8] = [0xF0]
                    while index < bytes.count {
                        let v = bytes[index]
                        sysex.append(v)
                        index += 1
                        if v == 0xF7 { break }
                    }
                    handle(MIDIMessageEvent(
                        kind: .sysex,
                        channel: nil,
                        program: nil,
                        note: nil,
                        velocity: nil,
                        control: nil,
                        value: nil,
                        sysex: sysex,
                        rawBytes: sysex,
                        sourceID: nil
                    ))
                    runningStatus = nil
                    continue
                }

                if status >= 0x80 && status <= 0xEF {
                    runningStatus = status
                    let high = status & 0xF0
                    let dataLen = (high == 0xC0 || high == 0xD0) ? 1 : 2
                    guard index + dataLen - 1 < bytes.count else { break }
                    let data1 = bytes[index]
                    let data2 = dataLen == 2 ? bytes[index + 1] : nil
                    index += dataLen
                    emit(status: status, data1: data1, data2: data2)
                    continue
                }

                if status >= 0xF1 && status <= 0xF7 {
                    // System common (MTC quarter frame, song position, song select, ...): skip
                    // its data bytes and end running status. Read as running-status data, an
                    // MTC quarter frame after a Program Change came out as another Program Change.
                    runningStatus = nil
                    let dataLen: Int
                    switch status {
                    case 0xF1, 0xF3: dataLen = 1
                    case 0xF2: dataLen = 2
                    default: dataLen = 0
                    }
                    var skipped = 0
                    while skipped < dataLen, index < bytes.count, bytes[index] < 0x80 {
                        index += 1
                        skipped += 1
                    }
                }
                // Real-time bytes (clock, start, stop, active sensing) carry no data and
                // leave running status alone.
                continue
            }

            if let status = runningStatus {
                let high = status & 0xF0
                let dataLen = (high == 0xC0 || high == 0xD0) ? 1 : 2
                guard index + dataLen - 1 < bytes.count else { break }
                let data1 = bytes[index]
                let data2 = dataLen == 2 ? bytes[index + 1] : nil
                index += dataLen
                emit(status: status, data1: data1, data2: data2)
            } else {
                index += 1
            }
        }
    }
}
