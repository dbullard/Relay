//
//  DAWHUIVirtualPorts.swift
//  Relay
//
//  Relay's own "Relay HUI In" and "Relay HUI Out" MIDI ports, for Pro Tools (or another DAW)
//  running on the same Mac. Pro Tools sends to "Relay HUI In" and receives from
//  "Relay HUI Out", so no IAC bus or network session is needed.
//

import Foundation
import CoreMIDI

/// Custom CoreMIDI property marking a virtual endpoint Relay made for itself. Every MIDI
/// scan in Relay skips these: reading Relay's own output back would loop its HUI button
/// presses into automation triggers, timecode readers and other tiles.
nonisolated var relayOwnVirtualPortProperty: CFString { "RelayOwnVirtualPort" as CFString }

nonisolated enum RelayOwnMIDIEndpoint {
    /// True for any virtual port Relay made itself: the HUI ports and the MTC output.
    static func isOwn(_ endpoint: MIDIEndpointRef) -> Bool {
        var flag: Int32 = 0
        if MIDIObjectGetIntegerProperty(endpoint, relayOwnVirtualPortProperty, &flag) == noErr, flag != 0 {
            return true
        }
        flag = 0
        if MIDIObjectGetIntegerProperty(endpoint, relayTimecodeOutputProperty, &flag) == noErr, flag != 0 {
            return true
        }
        return false
    }
}

/// One pair of virtual ports per Relay process, shared by every DAW Transport tile that
/// picks them. A tile stores the fixed `inputID` / `outputID` below rather than the
/// endpoints' CoreMIDI IDs, so a saved dashboard means "this Mac's Relay HUI ports" on any
/// computer it opens on.
final class DAWHUIVirtualPorts {
    static let shared = DAWHUIVirtualPorts()

    static let inputName = "Relay HUI In"
    static let outputName = "Relay HUI Out"

    /// Stored in `midiInputSourceID` to mean "Relay HUI In". ASCII "RHI1".
    nonisolated static let inputID: Int32 = 0x5248_4931
    /// Stored in `midiOutputDestinationID` to mean "Relay HUI Out". ASCII "RHO1".
    nonisolated static let outputID: Int32 = 0x5248_4F31

    /// Only macOS: Pro Tools doesn't run on iPad, so Relay Mobile never makes these ports.
    static var isSupported: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    nonisolated static func isVirtualInput(_ id: Int32?) -> Bool { id == inputID }
    nonisolated static func isVirtualOutput(_ id: Int32?) -> Bool { id == outputID }

    private var client = MIDIClientRef()
    private var destination = MIDIEndpointRef()
    private var source = MIDIEndpointRef()
    private(set) var isRunning = false

    /// This process's "Relay HUI In" and "Relay HUI Out". Another Relay on the Mac (or a
    /// parallel test runner) has ports with the same names, so look them up here, not by name.
    var inputEndpoint: MIDIEndpointRef { destination }
    var outputEndpoint: MIDIEndpointRef { source }

    /// Tiles listening on "Relay HUI In". Read on CoreMIDI's thread, so it sits behind a lock.
    private let subscribersLock = NSLock()
    private var subscribers: [WeakDAWTransportViewModel] = []
    private var timecodeRouter: TimecodeSourceRouter?

    private init() {}

    /// Makes the two ports if they don't exist yet. Ports stay until Relay quits, so
    /// Pro Tools keeps seeing the same ports while tiles come and go.
    func startIfNeeded(timecodeRouter: TimecodeSourceRouter) {
        guard Self.isSupported else { return }
        subscribersLock.lock()
        self.timecodeRouter = timecodeRouter
        subscribersLock.unlock()
        guard !isRunning else { return }

        RelayMIDIClientSetup.prepare()
        guard MIDIClientCreate("RelayDAWVirtualPorts" as CFString, nil, nil, &client) == noErr else { return }
        let refCon = Unmanaged.passUnretained(self).toOpaque()
        guard MIDIDestinationCreate(client, Self.inputName as CFString, dawHUIVirtualInputReadProc, refCon, &destination) == noErr else {
            MIDIClientDispose(client)
            client = 0
            return
        }
        guard MIDISourceCreate(client, Self.outputName as CFString, &source) == noErr else {
            MIDIEndpointDispose(destination)
            MIDIClientDispose(client)
            destination = 0
            client = 0
            return
        }
        for endpoint in [destination, source] {
            MIDIObjectSetIntegerProperty(endpoint, relayOwnVirtualPortProperty, 1)
        }
        // A fixed unique ID lets Pro Tools find the same port again after Relay relaunches.
        // It fails harmlessly if another Relay on this Mac already holds the ID.
        MIDIObjectSetIntegerProperty(destination, kMIDIPropertyUniqueID, Self.inputID)
        MIDIObjectSetIntegerProperty(source, kMIDIPropertyUniqueID, Self.outputID)
        isRunning = true
    }

    func subscribe(_ viewModel: DAWTransportViewModel) {
        subscribersLock.lock()
        subscribers.removeAll { $0.value == nil || $0.value === viewModel }
        subscribers.append(WeakDAWTransportViewModel(value: viewModel))
        subscribersLock.unlock()
    }

    func unsubscribe(_ viewModel: DAWTransportViewModel) {
        subscribersLock.lock()
        subscribers.removeAll { $0.value == nil || $0.value === viewModel }
        subscribersLock.unlock()
    }

    /// Sends bytes out of "Relay HUI Out" to whoever listens (Pro Tools).
    @discardableResult
    func send(bytes: [UInt8]) -> Bool {
        guard isRunning, source != 0, !bytes.isEmpty else { return false }
        let listSize = MemoryLayout<MIDIPacketList>.size + bytes.count
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { rawPtr.deallocate() }
        let packetList = rawPtr.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(packetList)
        let added: UnsafeMutablePointer<MIDIPacket>? = bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return nil }
            return MIDIPacketListAdd(packetList, listSize, packet, 0, buffer.count, base)
        }
        guard added != nil else { return false }
        return MIDIReceived(source, packetList) == noErr
    }

    /// CoreMIDI's thread: one packet list arrived on "Relay HUI In".
    fileprivate func deliver(_ packetList: UnsafePointer<MIDIPacketList>) {
        subscribersLock.lock()
        let listeners = subscribers.compactMap(\.value)
        let router = timecodeRouter
        subscribersLock.unlock()

        // MIDI timecode Pro Tools sends here reaches Timecode tiles too, as any other input does.
        if let router {
            MIDIPacketListParser.forEachPacket(in: packetList) { packet in
                let bytes = MIDIPacketListParser.extractBytes(packet: packet.pointee)
                guard !bytes.isEmpty else { return }
                let hostTimeNs = TimecodeHostClock.nanoseconds(fromMachTicks: packet.pointee.timeStamp)
                router.handle(bytes: bytes, sourceID: Self.inputID, hostTimeNs: hostTimeNs)
            }
        }
        for listener in listeners {
            listener.handlePacketList(packetList, sourceID: Self.inputID)
        }
    }
}

private struct WeakDAWTransportViewModel {
    weak var value: DAWTransportViewModel?
}

private let dawHUIVirtualInputReadProc: MIDIReadProc = { packetList, readProcRefCon, _ in
    guard let readProcRefCon else { return }
    let ports = Unmanaged<DAWHUIVirtualPorts>.fromOpaque(readProcRefCon).takeUnretainedValue()
    ports.deliver(packetList)
}
