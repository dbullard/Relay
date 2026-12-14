import XCTest
import CoreMIDI
@testable import Relay

/// The HUI ping as the link's heartbeat, Relay's own HUI ports, and the network MIDI peer list.
@MainActor
final class DAWHUILinkHeartbeatTests: XCTestCase {

    // MARK: Heartbeat window

    func testHeartbeatIsUnknownUntilTheFirstPing() {
        XCTAssertEqual(DAWHUILinkHeartbeat.resolve(lastPingAt: nil, now: Date()), .unknown)
    }

    func testHeartbeatIsAliveWithinTheWindowAndLostAfterIt() {
        let now = Date()
        XCTAssertEqual(DAWHUILinkHeartbeat.resolve(lastPingAt: now.addingTimeInterval(-1), now: now), .alive)
        XCTAssertEqual(
            DAWHUILinkHeartbeat.resolve(lastPingAt: now.addingTimeInterval(-DAWHUILinkHeartbeat.aliveWindow), now: now),
            .alive
        )
        XCTAssertEqual(
            DAWHUILinkHeartbeat.resolve(lastPingAt: now.addingTimeInterval(-DAWHUILinkHeartbeat.aliveWindow - 0.1), now: now),
            .lost
        )
    }

    // MARK: Connection state with a heartbeat

    func testPingingWithAQuietCounterAndTransportStoppedIsPaused() {
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: false,
                hasStaleSignal: true,
                hasKnownTransportPlayState: true,
                isPlaying: false,
                heartbeat: .alive
            ),
            .paused
        )
    }

    func testPingingWithAQuietCounterAndUnknownPlayStateIsConnected() {
        // Before: a quiet counter with no transport LEDs yet read as Stale.
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: false,
                hasStaleSignal: true,
                hasKnownTransportPlayState: false,
                isPlaying: false,
                heartbeat: .alive
            ),
            .connected
        )
        // Pinging before any counter has arrived: the DAW is there.
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: false,
                hasStaleSignal: false,
                hasKnownTransportPlayState: false,
                isPlaying: false,
                heartbeat: .alive
            ),
            .connected
        )
    }

    func testPingingWithAFreshCounterIsConnectedEvenWhenStopped() {
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: true,
                hasStaleSignal: false,
                hasKnownTransportPlayState: true,
                isPlaying: false,
                heartbeat: .alive
            ),
            .connected
        )
    }

    func testLostPingsAreStaleEvenWhenTheLastStateWasStopped() {
        // Before: link down while stopped still read as Paused, forever.
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: false,
                hasStaleSignal: true,
                hasKnownTransportPlayState: true,
                isPlaying: false,
                isMTCStopped: true,
                heartbeat: .lost
            ),
            .stale
        )
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: false,
                hasStaleSignal: false,
                hasKnownTransportPlayState: false,
                isPlaying: false,
                heartbeat: .lost
            ),
            .disconnected
        )
    }

    func testLostPingsWithMTCStillRunningAreConnected() {
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: true,
                hasStaleSignal: false,
                hasKnownTransportPlayState: true,
                isPlaying: true,
                heartbeat: .lost
            ),
            .connected
        )
    }

    func testUnknownHeartbeatKeepsTheCounterOnlyRules() {
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: false,
                hasStaleSignal: true,
                hasKnownTransportPlayState: true,
                isPlaying: false,
                heartbeat: .unknown
            ),
            .paused
        )
        XCTAssertEqual(
            DAWTransportConnectionState.resolved(
                hasFreshSignal: false,
                hasStaleSignal: true,
                hasKnownTransportPlayState: false,
                isPlaying: false,
                heartbeat: .unknown
            ),
            .stale
        )
    }

    // MARK: View model wiring

    func testAPingAloneMakesAProToolsTileConnected() {
        let model = DAWTransportViewModel(configuration: .default(), startsMIDI: false)
        model.tileDidAppear()
        defer { model.tileDidDisappear() }
        XCTAssertEqual(model.connectionState, .disconnected)

        feed(DAWTransportCommandEncoder.huiPingRequest, to: model)
        drainMainQueue()
        model.tileDidDisappear()
        model.tileDidAppear() // runs a status pass

        XCTAssertEqual(model.connectionState, .connected)
    }

    func testChangingTheInputForgetsTheLastPing() {
        let model = DAWTransportViewModel(configuration: .default(), startsMIDI: false)
        model.tileDidAppear()
        defer { model.tileDidDisappear() }

        feed(DAWTransportCommandEncoder.huiPingRequest, to: model)
        drainMainQueue()
        var configuration = DAWTransportModuleConfiguration.default()
        configuration.midiInputSourceID = DAWHUIVirtualPorts.inputID
        model.updateConfiguration(configuration) // runs a status pass

        // The ping came from the old input; the new one hasn't been heard from.
        XCTAssertEqual(model.connectionState, .disconnected)
    }

    // MARK: Relay's own HUI ports

    func testVirtualPortIDsAreFixedAndDistinct() {
        XCTAssertNotEqual(DAWHUIVirtualPorts.inputID, DAWHUIVirtualPorts.outputID)
        XCTAssertTrue(DAWHUIVirtualPorts.isVirtualInput(DAWHUIVirtualPorts.inputID))
        XCTAssertFalse(DAWHUIVirtualPorts.isVirtualInput(DAWHUIVirtualPorts.outputID))
        XCTAssertFalse(DAWHUIVirtualPorts.isVirtualInput(nil))
        XCTAssertTrue(DAWHUIVirtualPorts.isVirtualOutput(DAWHUIVirtualPorts.outputID))
        XCTAssertFalse(DAWHUIVirtualPorts.isVirtualOutput(nil))
    }

    func testVirtualPortChoiceSurvivesASaveAndLoad() throws {
        var configuration = DAWTransportModuleConfiguration.default()
        configuration.midiInputSourceID = DAWHUIVirtualPorts.inputID
        configuration.midiOutputDestinationID = DAWHUIVirtualPorts.outputID
        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(DAWTransportModuleConfiguration.self, from: data)
        XCTAssertEqual(decoded.midiInputSourceID, DAWHUIVirtualPorts.inputID)
        XCTAssertEqual(decoded.midiOutputDestinationID, DAWHUIVirtualPorts.outputID)
    }

    #if os(macOS)
    /// Stands in for Pro Tools: sends a HUI ping into "Relay HUI In" through CoreMIDI and
    /// listens on "Relay HUI Out" for Relay's reply.
    func testRelayHUIPortsCarryAPingAndItsReplyThroughCoreMIDI() throws {
        var configuration = DAWTransportModuleConfiguration.default()
        configuration.midiInputSourceID = DAWHUIVirtualPorts.inputID
        configuration.midiOutputDestinationID = DAWHUIVirtualPorts.outputID
        let model = DAWTransportViewModel(configuration: configuration)
        model.tileDidAppear()
        defer { model.tileDidDisappear() }
        XCTAssertTrue(DAWHUIVirtualPorts.shared.isRunning)

        let relayIn = try XCTUnwrap(endpoint(named: DAWHUIVirtualPorts.inputName, sources: false))
        let relayOut = try XCTUnwrap(endpoint(named: DAWHUIVirtualPorts.outputName, sources: true))
        XCTAssertTrue(RelayOwnMIDIEndpoint.isOwn(relayIn))
        XCTAssertTrue(RelayOwnMIDIEndpoint.isOwn(relayOut))
        // Pickers and "Automatic" never offer Relay's own ports.
        XCTAssertFalse(MIDIDestinationDiscovery.currentDestinations().contains { $0.name == DAWHUIVirtualPorts.inputName })

        // The "DAW": a client that sends to Relay HUI In and listens to Relay HUI Out.
        var client = MIDIClientRef()
        XCTAssertEqual(MIDIClientCreate("RelayTestDAW" as CFString, nil, nil, &client), noErr)
        defer { MIDIClientDispose(client) }
        let replyReceived = expectation(description: "HUI ping reply on Relay HUI Out")
        replyReceived.assertForOverFulfill = false
        var inPort = MIDIPortRef()
        XCTAssertEqual(MIDIInputPortCreateWithBlock(client, "In" as CFString, &inPort) { list, _ in
            MIDIPacketListParser.forEachPacket(in: list) { packet in
                if MIDIPacketListParser.extractBytes(packet: packet.pointee) == DAWTransportCommandEncoder.huiPingReply {
                    replyReceived.fulfill()
                }
            }
        }, noErr)
        XCTAssertEqual(MIDIPortConnectSource(inPort, relayOut, nil), noErr)
        var outPort = MIDIPortRef()
        XCTAssertEqual(MIDIOutputPortCreate(client, "Out" as CFString, &outPort), noErr)

        // Relay checks its output is present on a status pass; run one before the ping.
        model.tileDidDisappear()
        model.tileDidAppear()
        // Pro Tools pings about once a second, so a ping Relay misses is answered on the next.
        // Keep pinging, as Pro Tools would: one lone ping with a short wait failed under the
        // load of the full suite when the reply was late or the ping arrived too early.
        Self.send(DAWTransportCommandEncoder.huiPingRequest, from: outPort, to: relayIn)
        let repeatPing = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Self.send(DAWTransportCommandEncoder.huiPingRequest, from: outPort, to: relayIn)
        }
        wait(for: [replyReceived], timeout: 10)
        repeatPing.invalidate()

        drainMainQueue()
        model.tileDidDisappear()
        model.tileDidAppear()
        XCTAssertEqual(model.connectionState, .connected)
    }

    private func endpoint(named name: String, sources: Bool) -> MIDIEndpointRef? {
        let count = sources ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations()
        for index in 0..<count {
            let endpoint = sources ? MIDIGetSource(index) : MIDIGetDestination(index)
            var nameRef: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &nameRef)
            if (nameRef?.takeRetainedValue() as String?) == name, RelayOwnMIDIEndpoint.isOwn(endpoint) {
                return endpoint
            }
        }
        return nil
    }

    nonisolated private static func send(_ bytes: [UInt8], from port: MIDIPortRef, to destination: MIDIEndpointRef) {
        let size = MemoryLayout<MIDIPacketList>.size + bytes.count
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(list)
        bytes.withUnsafeBufferPointer { buffer in
            _ = MIDIPacketListAdd(list, size, packet, 0, buffer.count, buffer.baseAddress!)
        }
        MIDISend(port, destination, list)
    }
    #endif

    // MARK: Network MIDI peers

    func testPeerListDropsThisComputerAndDuplicatesAndMarksConnections() {
        let peers = NetworkMIDISessionPeers.peers(
            browsed: [
                (name: "Pro Tools Mac", domain: "local."),
                (name: "FOH Relay", domain: "local."),
                (name: "Pro Tools Mac", domain: "local."),
                (name: "B-Rig", domain: "local.")
            ],
            localName: "FOH Relay",
            connectedNames: ["Pro Tools Mac"]
        )
        XCTAssertEqual(peers.map(\.name), ["B-Rig", "Pro Tools Mac"])
        XCTAssertEqual(peers.map(\.isConnected), [false, true])
    }

    func testRemoteSetupHelpNamesProToolsMenusOnlyForProTools() {
        XCTAssertTrue(NetworkMIDISessionPanel.remoteSetupHelp(for: .proToolsHUI).contains("Setup › Peripherals › MIDI Controllers"))
        XCTAssertFalse(NetworkMIDISessionPanel.remoteSetupHelp(for: .reaperMCU).contains("Pro Tools"))
    }

    // MARK: Helpers

    #if os(macOS)
    /// Pro Tools lights Record when armed and Play when rolling, over HUI's transport zone.
    func testProToolsRecordLightArmsAndPlayMakesItRecording() {
        var configuration = DAWTransportModuleConfiguration.default()
        configuration.midiInputSourceID = DAWHUIVirtualPorts.inputID
        configuration.midiOutputDestinationID = DAWHUIVirtualPorts.outputID
        let model = DAWTransportViewModel(configuration: configuration)
        model.tileDidAppear()
        defer { model.tileDidDisappear() }
        XCTAssertTrue(model.recordButtonOnlyArms)

        feed([0xB0, 0x0C, 0x0E, 0xB0, 0x2C, 0x45], to: model) // Record light on
        drainMainQueue()
        XCTAssertEqual(model.recordState, .armed)

        feed([0xB0, 0x0C, 0x0E, 0xB0, 0x2C, 0x44], to: model) // Play light on
        drainMainQueue()
        XCTAssertEqual(model.recordState, .recording)

        // Without its HUI input, Pro Tools gets MMC, whose Record starts recording.
        var noInput = configuration
        noInput.midiInputSourceID = 0x0BAD_0BAD
        model.updateConfiguration(noInput)
        XCTAssertFalse(model.recordButtonOnlyArms)
    }
    #endif

    private func feed(_ bytes: [UInt8], to model: DAWTransportViewModel) {
        let size = MemoryLayout<MIDIPacketList>.size + bytes.count
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(list)
        bytes.withUnsafeBufferPointer { buffer in
            _ = MIDIPacketListAdd(list, size, packet, 0, buffer.count, buffer.baseAddress!)
        }
        model.handlePacketList(UnsafePointer(list), sourceID: nil)
    }

    private func drainMainQueue() {
        let done = expectation(description: "main queue drained")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 1)
    }
}

/// Pro Tools' Record button arms the transport; Play then starts recording.
final class DAWRecordStateTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    func testProToolsRecordLightWhileStoppedIsArmed() {
        XCTAssertEqual(DAWRecordState.resolve(recordLightOn: true, lastRecordLightAt: now, isPlaying: false, recordButtonOnlyArms: true, now: now), .armed)
    }

    func testProToolsRecordLightWhilePlayingIsRecording() {
        XCTAssertEqual(DAWRecordState.resolve(recordLightOn: true, lastRecordLightAt: now, isPlaying: true, recordButtonOnlyArms: true, now: now), .recording)
    }

    func testProToolsArmedSurvivesTheDarkHalfOfABlink() {
        let lit = now.addingTimeInterval(-0.5)
        XCTAssertEqual(DAWRecordState.resolve(recordLightOn: false, lastRecordLightAt: lit, isPlaying: false, recordButtonOnlyArms: true, now: now), .armed)
    }

    func testProToolsDisarmsOnceTheLightStaysOff() {
        let lit = now.addingTimeInterval(-(DAWRecordState.lightHold + 0.1))
        XCTAssertEqual(DAWRecordState.resolve(recordLightOn: false, lastRecordLightAt: lit, isPlaying: false, recordButtonOnlyArms: true, now: now), .off)
        XCTAssertEqual(DAWRecordState.resolve(recordLightOn: false, lastRecordLightAt: nil, isPlaying: true, recordButtonOnlyArms: true, now: now), .off)
    }

    func testOtherDAWsRecordLightMeansRecording() {
        XCTAssertEqual(DAWRecordState.resolve(recordLightOn: true, lastRecordLightAt: now, isPlaying: false, recordButtonOnlyArms: false, now: now), .recording)
        let lit = now.addingTimeInterval(-0.5)
        XCTAssertEqual(DAWRecordState.resolve(recordLightOn: false, lastRecordLightAt: lit, isPlaying: false, recordButtonOnlyArms: false, now: now), .off)
    }
}
