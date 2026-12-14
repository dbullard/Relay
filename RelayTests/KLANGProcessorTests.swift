import XCTest
@testable import Relay

/// Fixtures follow what a KLANG:vokal+ on KOS 6.1.3 sent (2026-12-07), with made-up names,
/// serials and addresses.
final class KLANGProtocolTests: XCTestCase {

    /// A bundle like the one after SwitchUser: UserInfo for mix 1, SwitchedUser, then input
    /// meters (27, 42, then silent) and output meters (mix 1 L 33 R 35, mix 2 L 57 R silent).
    private let switchBundle = Data(base64Encoded: "I2J1bmRsZQAAAAAAAAAAAQAAALAvS0xBTkdhcHAvY29udHJvbC9Vc2VySW5mbwAALHNzaUZzc2lzc2lpc2lpaWlzc3MAAAAARFJVTVMAAABpbnN0X3gxAAAAAAFLTEEwMDAwMAAAAAAxOTIuMC4yLjEwAAAAACOWS0xBTkc6dm9rYWwrAAAAADYuMS4zAAAAAAAAAAAAE4hUZXN0IFVuaXQAAAAAAABAAAAADAAAAAAAAAAAMAAAAAAAAABjMGRlAAAAAAAAADgvS0xBTkdhcHAvY29udHJvbC9Td2l0Y2hlZFVzZXIAACxUaWlzAAAAAAAAKAAAA+hjMGRlAAAAAAAAAHgvS0xBTkdmYWJyaWsvdXNlci9JbnB1dE1ldGVycwAAACxpaWlpaWlpaWlpaWlpaWlpaQAAAAAAQBsqUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFAAAABIL0tMQU5HZmFicmlrL3VzZXIvT3V0cHV0TWV0ZXJzAAAsaWlpaWlpaQAAAAAAAAAYISM5UFBQUFBQUFBQUFBQUFBQUFBQUFBQ")!

    /// A zlib state datagram: mix "DRUMS" with two channels, last segment.
    private let stateDatagram = Data(base64Encoded: "eNq9k1FvmzAQx/NRLD8vYKDTUolEWlMpQoG0gnZ7nJxyBKtgI2xP/fg7DGSs2rQ9jQc4/22f//c77B/Tz6cD7zrfauj9Z3wlslKrD3q1iu+E5LbnTaakMKovwBghL3oXD8tSoc0YkRNvYUvv8+esoCTj2kD/CPz1wIUs77aUeYySB2v2NZcSmhQqs6XBUsrFpUYtdFpnTQrfoRm2rkPmRShnqsQTIkqSFyW3VEhtvr0FdBcfemU7TU62HaMh8aSS5B7Ppr+6W+znthQgX4CSvWqU7be0woex4Jb6u9gf8+3iyeJc/FA2eVKGN9OEdr4LuLQgzU9tQ0mKJFAfLb1LQxLZXct3NBJZwtvC8DHZH2e/Z6512dt2tLp0Sr4ILc4NuBSpkK9QFogf1DX1Gidy5NmfHU7XjHxoSrRhDOOnGgzH7d7HT2yD48da4EJcxtz0V1Ga+qGqNBjXSZSm1GNPwut4bvf6xttg9QU6deVk1oALHNGxKf7fgIRXIMEMpDjlMw+jWr1gwRiwqvoHFtH/RhFEXngzswhmFsF7Fv5vfjJUh8s1fSblTzdy9QO9Di4a")!

    /// The closing `<RemoteSettings>` piece of a state dump, zlib-compressed.
    private let remoteSettingsDatagram = Data(base64Encoded: "eJzT9/Zx9HNPLCjQLy1OLdIPBRKeeWn5DDrFDAw2Tpl5iaVFiTm++XmZJflFwaklJZl56cV2NkGpufklqQi+Z15BaYlvYoG+nY1/aQmcrY+uTh+XiQwA+3kxgg==")!

    private let relayedGain = Data(base64Encoded: "L0tmL3VpLzEvY2gvMi9nYWluZEIvUmVsYXllZAAAAAAsZnMAwRQAAGY0Y2IAAAAA")!

    // MARK: Requests

    func testConnectRequestBytesMatchKLANGApp() {
        // Same bytes the probe sent and the processor accepted, with port 50000 and UID ab12.
        let expected = "2f4b4c414e4766616272696b2f636f6e74726f6c2f436f6e6e65637452657175657374002c696969737300000000c3500000eac70000002852656c61790000006162313200000000"
        let encoded = KLANGRequest.connect(replyPort: 50000, clientName: "Relay", uid: "ab12").encoded
        XCTAssertEqual(encoded.map { String(format: "%02x", $0) }.joined(), expected)
    }

    func testSwitchUserAndRelayRequestArguments() {
        let switchUser = KLANGOSC.decode(KLANGRequest.switchUser(mix: 3, uid: "ab12").encoded)
        XCTAssertEqual(switchUser, [KLANGOSCMessage(
            address: "/KLANGfabrik/control/SwitchUser",
            arguments: [.int(3), .string(""), .int(40), .string("ab12")]
        )])
        let relay = KLANGOSC.decode(KLANGRequest.wantRelayed(uid: "ab12").encoded)
        XCTAssertEqual(relay, [KLANGOSCMessage(
            address: "/KLANGfabrik/user/DeviceWantsRelayedMessages",
            arguments: [.bool(true), .string("ab12")]
        )])
    }

    /// Relay must never send anything that changes a mix.
    func testEveryRequestIsReadOnly() {
        let requests: [KLANGRequest] = [
            .connect(replyPort: 1, clientName: "Relay", uid: "ab12"),
            .switchUser(mix: 1, uid: "ab12"),
            .wantRelayed(uid: "ab12"),
        ]
        for request in requests {
            XCTAssertTrue(KLANGProtocol.readOnlyAddresses.contains(request.address), request.address)
            XCTAssertFalse(KLANGProtocol.isWriteAddress(request.address), request.address)
            let sent = KLANGOSC.decode(request.encoded).map(\.address)
            XCTAssertEqual(sent, [request.address])
        }
        for write in ["/Kf/ui/1/ch/2/gaindB", "/KLANGfabrik/ui/1/gaindB", "/adm/reboot", "/Kf/co/snapshot/recall"] {
            XCTAssertTrue(KLANGProtocol.isWriteAddress(write), write)
        }
        XCTAssertFalse(KLANGProtocol.isWriteAddress("/Kf/ui/1/ch/2/gaindB/Relayed"))
        XCTAssertFalse(KLANGProtocol.isWriteAddress("/KLANGfabrik/control/ConnectRequest"))
        XCTAssertFalse(KLANGProtocol.isWriteAddress("/Kf/uiX"))
    }

    // MARK: Replies

    func testSwitchBundleParsesUserInfoAndMeters() throws {
        let events = KLANGProtocol.events(from: switchBundle)
        XCTAssertEqual(events.count, 4)
        guard case .userInfo(let mix, let name, let icon, let unit) = events[0] else { return XCTFail("\(events[0])") }
        XCTAssertEqual(mix, 1)
        XCTAssertEqual(name, "DRUMS")
        XCTAssertEqual(icon, "inst_x1")
        XCTAssertEqual(unit.product, "KLANG:vokal+")
        XCTAssertEqual(unit.kos, "6.1.3")
        XCTAssertEqual(unit.unitName, "Test Unit")
        XCTAssertEqual(unit.channelCount, 64)
        XCTAssertEqual(unit.mixCount, 12)
        XCTAssertEqual(unit.processorUID, "c0de")
        XCTAssertEqual(events[1], .switchedUser(ok: true))

        guard case .inputMeters(let inputs) = events[2] else { return XCTFail("\(events[2])") }
        XCTAssertEqual(inputs.count, 64)
        // The fixture packs [27, 42, 80, 80] most significant first, so it reads back reversed.
        XCTAssertEqual(Array(inputs.prefix(4)), [80, 80, 42, 27])
        guard case .outputMeters(let outputs) = events[3] else { return XCTFail("\(events[3])") }
        XCTAssertEqual(outputs.count, 24)
        XCTAssertEqual(Array(outputs.prefix(4)), [80, 57, 35, 33])
    }

    func testMeterBytesToDB() {
        XCTAssertEqual(KLANGProtocol.levelDB(meterByte: 27), -27)
        XCTAssertEqual(KLANGProtocol.levelDB(meterByte: 62), -62)
        XCTAssertEqual(KLANGProtocol.levelDB(meterByte: 80), X32MeterProtocol.floorDB)
        XCTAssertEqual(KLANGProtocol.levelDB(meterByte: 255), X32MeterProtocol.floorDB)

        var meters = KLANGMeters()
        meters.outputsDB = [33, 35, 57, 80].map { KLANGProtocol.levelDB(meterByte: $0) }
        XCTAssertEqual(meters.mixLevelsDB, [-33, -57])
    }

    func testMeterBytesRejectShortMessages() {
        XCTAssertNil(KLANGProtocol.meterBytes([.int(8), .int(0x50505050)]))
        XCTAssertNil(KLANGProtocol.meterBytes([.string("x")]))
        XCTAssertEqual(KLANGProtocol.meterBytes([.int(3), .int(0x01020304)]), [4, 3, 2])
    }

    /// Live 2026-12-08: KLANG:app's meter page showed MARK at −45/−45 dB and LEAD at −30/−30.
    /// The first packed int carries mix 1 L/R then mix 2 L/R, least significant byte first.
    func testMeterBytesMatchKLANGAppOrder() {
        let bytes = KLANGProtocol.meterBytes([.int(4), .int(0x1E1E_2D2D)])
        XCTAssertEqual(bytes, [45, 45, 30, 30])
        var meters = KLANGMeters()
        meters.outputsDB = (bytes ?? []).map { KLANGProtocol.levelDB(meterByte: $0) }
        XCTAssertEqual(meters.mixLevelsDB, [-45, -30])
    }

    func testVersionMismatchIsReported() {
        let reply = KLANGOSC.encode(address: "/KLANGapp/control/UserInfo", arguments: [.string("Version Mismatch"), .string("")])
        XCTAssertEqual(KLANGProtocol.events(from: reply), [.versionMismatch])
    }

    func testCompressedStateSegment() throws {
        let events = KLANGProtocol.events(from: stateDatagram)
        guard case .stateSegment(let segment)? = events.first else { return XCTFail("\(events)") }
        XCTAssertEqual(segment.mixName, "DRUMS")
        XCTAssertEqual(segment.outputLevelDB, -20.32)
        XCTAssertEqual(segment.outputLeft, 1)
        XCTAssertTrue(segment.isLastSegment)
        XCTAssertEqual(segment.channels.count, 2)
        let snare = segment.channels[1]
        XCTAssertEqual(snare.input, 2)
        XCTAssertEqual(snare.name, "SNR")
        XCTAssertEqual(snare.gainDB, -13.24)
        XCTAssertTrue(snare.isMuted)
        XCTAssertTrue(snare.isSoloed)
        XCTAssertEqual(snare.colorARGB, 0xff00e0ff)
        XCTAssertEqual(snare.linkedStereoChannel, 3)
        XCTAssertNil(segment.channels[0].linkedStereoChannel)

        let remote = KLANGProtocol.events(from: remoteSettingsDatagram)
        guard case .stateSegment(let closing)? = remote.first else { return XCTFail("\(remote)") }
        XCTAssertTrue(closing.isRemoteSettings)
    }

    func testRelayedChanges() {
        XCTAssertEqual(KLANGProtocol.events(from: relayedGain),
                       [.relayed(mix: 1, change: .channelGain(channel: 2, dB: -9.25), sourceUID: "f4cb")])
        func relayed(_ address: String, _ args: [KLANGOSCArgument]) -> KLANGEvent? {
            KLANGProtocol.event(from: KLANGOSCMessage(address: address, arguments: args))
        }
        XCTAssertEqual(relayed("/Kf/ui/2/ch/4/mute/Relayed", [.bool(true), .string("f4cb")]),
                       .relayed(mix: 2, change: .channelMute(channel: 4, on: true), sourceUID: "f4cb"))
        XCTAssertEqual(relayed("/Kf/ui/2/ch/4/solo/Relayed", [.bool(false), .string("f4cb")]),
                       .relayed(mix: 2, change: .channelSolo(channel: 4, on: false), sourceUID: "f4cb"))
        XCTAssertEqual(relayed("/Kf/ui/2/gaindB/Relayed", [.float(0.5), .string("f4cb")]),
                       .relayed(mix: 2, change: .masterGain(dB: 0.5), sourceUID: "f4cb"))
        XCTAssertEqual(relayed("/Kf/ui/2/ch/39/azi/Relayed", [.float(2.5), .string("f4cb")]),
                       .relayed(mix: 2, change: .other(parameter: "ch/39/azi"), sourceUID: "f4cb"))
        XCTAssertNil(relayed("/Kf/ui/2/ch/4/mute", [.bool(true)]))
    }

    func testGarbageIsIgnored() {
        XCTAssertEqual(KLANGProtocol.events(from: Data()), [])
        XCTAssertEqual(KLANGProtocol.events(from: Data([0x78, 0xda, 1, 2, 3, 4, 5, 6, 7])), [])
        XCTAssertEqual(KLANGProtocol.events(from: Data("#bundle\0".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0])), [])
    }
}

final class KLANGProcessorStateTests: XCTestCase {
    private func unit(mixCount: Int = 2) -> KLANGUnitInfo {
        KLANGUnitInfo(serial: "", address: "", product: "KLANG:vokal+", kos: "6.1.3", unitName: "Test Unit",
                      channelCount: 64, mixCount: mixCount, processorUID: "c0de")
    }

    private func channel(_ input: Int, _ name: String, gain: Double = 0) -> KLANGChannel {
        KLANGChannel(input: input, name: name, colorARGB: nil, isVisible: true, gainDB: gain,
                     isMuted: false, isSoloed: false, linkedStereoChannel: nil, groupID: nil)
    }

    func testStateFollowsSegmentsAndRelays() {
        var state = KLANGProcessorState()
        let now = Date()
        state.apply(.userInfo(mix: 1, name: "DRUMS", icon: "", unit: unit()), followedMix: nil, now: now)
        state.apply(.userInfo(mix: 2, name: "LEAD", icon: "", unit: unit()), followedMix: nil, now: now)
        XCTAssertEqual(state.sortedMixes.map(\.name), ["DRUMS", "LEAD"])
        XCTAssertEqual(state.mixCount, 2)

        // Segments carry no mix number: they belong to the followed mix.
        state.apply(.stateSegment(KLANGStateSegment(mixName: "LEAD", outputLevelDB: -12, channels: [channel(1, "KICK", gain: -5)])),
                    followedMix: 2, now: now)
        XCTAssertNil(state.mixes[2]?.stateReadAt)
        state.apply(.stateSegment(KLANGStateSegment(isLastSegment: true, channels: [channel(9, "VOX")])), followedMix: 2, now: now)
        XCTAssertEqual(state.mixes[2]?.stateReadAt, now)
        XCTAssertEqual(state.mixes[2]?.outputLevelDB, -12)
        XCTAssertEqual(state.mixes[2]?.sortedChannels.map(\.name), ["KICK", "VOX"])
        XCTAssertEqual(state.inputNames, [1: "KICK", 9: "VOX"])
        XCTAssertTrue(state.mixes[1]?.channels.isEmpty ?? false)

        state.apply(.relayed(mix: 2, change: .channelGain(channel: 1, dB: -9.25), sourceUID: "f4cb"), followedMix: 2, now: now)
        state.apply(.relayed(mix: 2, change: .channelMute(channel: 9, on: true), sourceUID: "f4cb"), followedMix: 2, now: now)
        XCTAssertEqual(state.mixes[2]?.channels[1]?.gainDB, -9.25)
        XCTAssertEqual(state.mixes[2]?.channels[9]?.isMuted, true)

        // A master move lands in every channel's gain, so the mix is read again.
        let effect = state.apply(.relayed(mix: 2, change: .masterGain(dB: 0.5), sourceUID: "f4cb"), followedMix: 2, now: now)
        XCTAssertEqual(effect, .reread(mix: 2))
    }

    func testRemoteSettingsAndUnfollowedSegmentsAreIgnored() {
        var state = KLANGProcessorState()
        state.apply(.stateSegment(KLANGStateSegment(isRemoteSettings: true)), followedMix: 1, now: Date())
        state.apply(.stateSegment(KLANGStateSegment(channels: [channel(1, "KICK")])), followedMix: nil, now: Date())
        XCTAssertTrue(state.mixes.isEmpty)
    }

    func testRotationReadsEveryMixThenDwells() {
        var state = KLANGProcessorState()
        var rotation = KLANGMixRotation()
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(rotation.next(state: state, now: t0), "Nothing to follow before the processor answers")

        state.apply(.userInfo(mix: 1, name: "A", icon: "", unit: unit(mixCount: 3)), followedMix: nil, now: t0)
        XCTAssertEqual(rotation.next(state: state, now: t0), 1)
        XCTAssertNil(rotation.next(state: state, now: t0.addingTimeInterval(1)), "Waits for mix 1's state")

        state.apply(.stateSegment(KLANGStateSegment(isLastSegment: true, channels: [channel(1, "KICK")])), followedMix: 1, now: t0.addingTimeInterval(1))
        XCTAssertNil(rotation.next(state: state, now: t0.addingTimeInterval(1.1)), "Lets the dump settle")
        XCTAssertEqual(rotation.next(state: state, now: t0.addingTimeInterval(1.6)), 2)

        // Mix 2 never answers: move on after the timeout.
        XCTAssertNil(rotation.next(state: state, now: t0.addingTimeInterval(3)))
        XCTAssertEqual(rotation.next(state: state, now: t0.addingTimeInterval(1.6 + KLANGMixRotation.readTimeout)), 3)

        // Once every mix has been read, stay on each for the dwell time.
        let t1 = t0.addingTimeInterval(10)
        state.apply(.stateSegment(KLANGStateSegment(isLastSegment: true)), followedMix: 3, now: t1)
        state.apply(.stateSegment(KLANGStateSegment(isLastSegment: true)), followedMix: 2, now: t1)
        XCTAssertEqual(rotation.next(state: state, now: t1), 1, "Mix 3 has had its dwell time")
        XCTAssertNil(rotation.next(state: state, now: t1.addingTimeInterval(1)))
        XCTAssertEqual(rotation.next(state: state, now: t1.addingTimeInterval(KLANGMixRotation.dwell)), 2)
    }

    func testSingleMixStaysPut() {
        var state = KLANGProcessorState()
        var rotation = KLANGMixRotation()
        let t0 = Date()
        state.apply(.userInfo(mix: 1, name: "A", icon: "", unit: unit(mixCount: 1)), followedMix: nil, now: t0)
        XCTAssertEqual(rotation.next(state: state, now: t0), 1)
        XCTAssertNil(rotation.next(state: state, now: t0.addingTimeInterval(60)))
    }

    func testClientIdentityIsStable() {
        let defaults = UserDefaults(suiteName: "KLANGProcessorStateTests")!
        defaults.removePersistentDomain(forName: "KLANGProcessorStateTests")
        let uid = KLANGClientIdentity.uid(defaults: defaults)
        XCTAssertTrue(KLANGClientIdentity.isValid(uid))
        XCTAssertEqual(uid.count, 4)
        XCTAssertEqual(KLANGClientIdentity.uid(defaults: defaults), uid)
        defaults.removePersistentDomain(forName: "KLANGProcessorStateTests")
    }

    func testOnlyIPv4LiteralsAreAccepted() {
        XCTAssertNotNil(KLANGProcessorClient.ipv4Address(host: " 192.0.2.10 ", port: 9110))
        XCTAssertNil(KLANGProcessorClient.ipv4Address(host: "255.255.255.255", port: 9110))
        XCTAssertNil(KLANGProcessorClient.ipv4Address(host: "klang.local", port: 9110))
        XCTAssertNil(KLANGProcessorClient.ipv4Address(host: "", port: 9110))
    }
}

@MainActor
final class KLANGRelayIntegrationTests: XCTestCase {
    private func device(enabled: Bool = true, host: String = "192.0.2.10") -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: "KLANG", kind: .klangProcessor, host: host, port: 9110)
        device.isEnabled = enabled
        return device
    }

    func testHubConfigurationRespectsTheEnabledSwitch() {
        XCTAssertEqual(KLANGProcessorHub.configuration(for: device(), uid: "ab12"),
                       KLANGProcessorClient.Configuration(host: "192.0.2.10", port: 9110, uid: "ab12"))
        XCTAssertNil(KLANGProcessorHub.configuration(for: device(enabled: false), uid: "ab12"))
        XCTAssertNil(KLANGProcessorHub.configuration(for: device(host: "  "), uid: "ab12"))
        XCTAssertNil(KLANGProcessorHub.configuration(
            for: ExternalDeviceConfig(name: "X32", kind: .audioConsole, host: "192.0.2.11", port: 10023), uid: "ab12"))
    }

    func testConsoleMetersTreatsMixesAsChannels() {
        let klang = device()
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(klang))
        XCTAssertEqual(ConsoleMetersModuleModel.meterEndpoint(for: klang), .klang(host: "192.0.2.10"))
        XCTAssertEqual(ConsoleMetersModuleModel.maxChannel(for: klang), ConsoleMetersModuleModel.klangMaxMix)
        XCTAssertEqual(ConsoleMetersModuleModel.listedChannelCount(for: klang), 12)
        XCTAssertEqual(ConsoleMetersModuleModel(deviceID: nil).resolvedDeviceID(in: [klang]), klang.id)
        XCTAssertNil(ConsoleMetersModuleModel.klangMixCount(for: klang))
        XCTAssertEqual(ConsoleMetersModuleModel.summary(of: Array(1...12), mixes: true), "Mix 1–12")
        XCTAssertEqual(ConsoleMetersModuleModel.summary(of: [3], mixes: true), "Mix 3")
        XCTAssertEqual(ConsoleMetersModuleModel.summary(of: [1, 2, 9], mixes: true), "3 mixes")
    }

    func testSharedValuesForAProcessor() {
        var snapshot = KLANGProcessorClient.Snapshot()
        snapshot.phase = .online
        snapshot.state.apply(.userInfo(mix: 1, name: "DRUMS", icon: "", unit: KLANGUnitInfo(
            serial: "", address: "", product: "KLANG:vokal+", kos: "6.1.3", unitName: "Test Unit",
            channelCount: 64, mixCount: 2, processorUID: "c0de")), followedMix: nil, now: Date())
        snapshot.state.apply(.stateSegment(KLANGStateSegment(mixName: "DRUMS", outputLevelDB: -20.3, isLastSegment: true, channels: [
            KLANGChannel(input: 1, name: "KICK", colorARGB: nil, isVisible: true, gainDB: 0, isMuted: false,
                         isSoloed: false, linkedStereoChannel: nil, groupID: nil),
        ])), followedMix: 1, now: Date())
        let id = UUID()
        let source = KLANGSharedValueSource(deviceID: id, deviceName: "IEM", snapshot: snapshot, mixLevelsDB: [-33.04, -57])
        let values = Dictionary(uniqueKeysWithValues: SharedValueCatalog.klangObservations(source).map { ($0.key, $0) })

        XCTAssertEqual(values["klang:\(id):connected"]?.payload, .boolean(true))
        XCTAssertEqual(values["klang:\(id):unit_name"]?.payload, .text("Test Unit"))
        XCTAssertEqual(values["klang:\(id):kos"]?.payload, .text("6.1.3"))
        XCTAssertEqual(values["klang:\(id):mix:1:name"]?.payload, .text("DRUMS"))
        XCTAssertEqual(values["klang:\(id):mix:1:output_level_db"]?.payload, .number(-20.3))
        XCTAssertEqual(values["klang:\(id):mix:1:meter_db"]?.payload, .number(-33))
        XCTAssertEqual(values["klang:\(id):input:1:name"]?.payload, .text("KICK"))

        // Offline: still connected=false, names marked disconnected, no live meter.
        var offline = source
        offline.snapshot.phase = .notAnswering
        let offlineValues = Dictionary(uniqueKeysWithValues: SharedValueCatalog.klangObservations(offline).map { ($0.key, $0) })
        XCTAssertEqual(offlineValues["klang:\(id):connected"]?.payload, .boolean(false))
        XCTAssertEqual(offlineValues["klang:\(id):mix:1:name"]?.status, .disconnected)
        XCTAssertNil(offlineValues["klang:\(id):mix:1:meter_db"])
    }

    func testChannelSharedValuesForAProcessor() {
        var snapshot = KLANGProcessorClient.Snapshot()
        snapshot.phase = .online
        snapshot.state.apply(.stateSegment(KLANGStateSegment(mixName: "DRUMS", isLastSegment: true, channels: [
            KLANGChannel(input: 1, name: "KICK", colorARGB: nil, isVisible: true, gainDB: -12.345, isMuted: true,
                         isSoloed: false, linkedStereoChannel: nil, groupID: nil),
            KLANGChannel(input: 2, name: "SNR", colorARGB: nil, isVisible: true, gainDB: -3, isMuted: false,
                         isSoloed: false, linkedStereoChannel: nil, groupID: nil),
            KLANGChannel(input: 3, name: "SPARE", colorARGB: nil, isVisible: false, gainDB: 0, isMuted: true,
                         isSoloed: false, linkedStereoChannel: nil, groupID: nil),
        ])), followedMix: 1, now: Date())
        let id = UUID()
        let source = KLANGSharedValueSource(deviceID: id, deviceName: "IEM", snapshot: snapshot)
        let input = KLANGChannelValuesInput(source)
        let values = Dictionary(uniqueKeysWithValues: SharedValueCatalog.klangChannelObservations(input).map { ($0.key, $0) })

        XCTAssertEqual(values["klang:\(id):mix:1:muted_count"]?.payload, .number(2))
        XCTAssertEqual(values["klang:\(id):mix:1:input:1:gain_db"]?.payload, .number(-12.3))
        XCTAssertEqual(values["klang:\(id):mix:1:input:1:muted"]?.payload, .boolean(true))
        XCTAssertEqual(values["klang:\(id):mix:1:input:2:muted"]?.payload, .boolean(false))
        XCTAssertNil(values["klang:\(id):mix:1:input:3:gain_db"], "Hidden channels get no values")
        XCTAssertEqual(values["klang:\(id):mix:1:input:1:gain_db"]?.name, "klang_IEM_mix_1_input_1_gain_db")

        // A re-read changes the read time but not the input, so the stable values aren't rebuilt.
        var reread = snapshot
        reread.state.apply(.stateSegment(KLANGStateSegment(isLastSegment: true)), followedMix: 1, now: Date().addingTimeInterval(5))
        XCTAssertEqual(KLANGChannelValuesInput(KLANGSharedValueSource(deviceID: id, deviceName: "IEM", snapshot: reread)), input)

        var offline = source
        offline.snapshot.phase = .notAnswering
        let offlineValues = SharedValueCatalog.klangChannelObservations(KLANGChannelValuesInput(offline))
        XCTAssertTrue(offlineValues.allSatisfy { $0.status == .disconnected })
    }

    func testKindRoundTripsThroughCodable() throws {
        let data = try JSONEncoder().encode([device()])
        let decoded = try JSONDecoder().decode([ExternalDeviceConfig].self, from: data)
        XCTAssertEqual(decoded.first?.kind, .klangProcessor)
        XCTAssertEqual(decoded.first?.host, "192.0.2.10")
    }
}

/// The control side: only channel mutes, only when control is on and the mix is allowed.
@MainActor
final class KLANGControlTests: XCTestCase {
    private let deviceID = UUID()

    private func device(enabled: Bool = true, kind: ExternalDeviceKind = .klangProcessor) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(id: deviceID, name: "Vokal", kind: kind, host: "192.0.2.10", port: 9110)
        device.isEnabled = enabled
        return device
    }

    private func snapshot(online: Bool = true, kickMuted: Bool = false, mix2Read: Bool = true, kickGain: Double = 0,
                          output: Double? = -6) -> KLANGProcessorClient.Snapshot {
        var state = KLANGProcessorState()
        var mix = KLANGMix(number: 2, name: "WT 1")
        mix.outputLevelDB = output
        mix.channels[1] = KLANGChannel(input: 1, name: "KICK", colorARGB: nil, isVisible: true, gainDB: kickGain,
                                       isMuted: kickMuted, isSoloed: false, linkedStereoChannel: nil, groupID: nil)
        mix.stateReadAt = mix2Read ? Date(timeIntervalSince1970: 100) : nil
        state.mixes[2] = mix
        return KLANGProcessorClient.Snapshot(phase: online ? .online : .notAnswering, state: state)
    }

    private func allowed(_ mixes: Set<Int> = [2], levels: Bool = false, snapshots: Bool = false) -> KLANGControlSettings {
        KLANGControlSettings(isEnabled: true, allowedMixes: mixes, allowsLevels: levels, allowsSnapshots: snapshots)
    }

    private func plan(
        _ mode: KLANGMuteMode = .on, mix: Int = 2, input: Int = 1,
        device: ExternalDeviceConfig?, control: KLANGControlSettings, snapshot: KLANGProcessorClient.Snapshot?
    ) -> Result<KLANGWrite, KLANGControlRefusal> {
        plan(.mute(mix: mix, input: input, mode: mode), device: device, control: control, snapshot: snapshot)
    }

    private func plan(
        _ command: KLANGCommand,
        device: ExternalDeviceConfig?, control: KLANGControlSettings, snapshot: KLANGProcessorClient.Snapshot?
    ) -> Result<KLANGWrite, KLANGControlRefusal> {
        KLANGProcessorHub.write(for: command, device: device, control: control, snapshot: snapshot)
    }

    private func decoded(_ write: KLANGWrite) -> KLANGOSCMessage? {
        KLANGOSC.decode(write.encoded(uid: "ab12")).first
    }

    func testMuteWriteMatchesWhatTheProcessorTook() {
        let write = KLANGWrite.channelMute(mix: 12, input: 3, on: true)
        let message = KLANGOSC.decode(write.encoded(uid: "ab12")).first
        XCTAssertEqual(message?.address, "/Kf/ui/12/ch/3/mute")
        XCTAssertEqual(message?.arguments, [.bool(true), .string("ab12")])
        XCTAssertEqual(KLANGOSC.decode(KLANGWrite.channelMute(mix: 1, input: 2, on: false).encoded(uid: "ab12")).first?.arguments,
                       [.bool(false), .string("ab12")])
        // It's a write, and the read path's list doesn't include it.
        XCTAssertTrue(KLANGProtocol.isWriteAddress(write.address))
        XCTAssertFalse(KLANGProtocol.readOnlyAddresses.contains(write.address))
    }

    func testMuteIsRefusedUnlessEveryCheckPasses() {
        let on = snapshot()
        XCTAssertEqual(plan(device: nil, control: allowed(), snapshot: on), .failure(.noDevice))
        XCTAssertEqual(plan(device: device(kind: .audioConsole), control: allowed(), snapshot: on), .failure(.notKLANG("Vokal")))
        XCTAssertEqual(plan(device: device(enabled: false), control: allowed(), snapshot: on), .failure(.turnedOff("Vokal")))
        XCTAssertEqual(plan(device: device(), control: KLANGControlSettings(), snapshot: on), .failure(.controlOff("Vokal")))
        XCTAssertEqual(plan(device: device(), control: KLANGControlSettings(isEnabled: false, allowedMixes: [2]), snapshot: on),
                       .failure(.controlOff("Vokal")))
        XCTAssertEqual(plan(device: device(), control: allowed([1, 3]), snapshot: on),
                       .failure(.mixNotAllowed(device: "Vokal", mix: 2)))
        XCTAssertEqual(plan(device: device(), control: allowed(), snapshot: nil), .failure(.notConnected("Vokal")))
        XCTAssertEqual(plan(device: device(), control: allowed(), snapshot: snapshot(online: false)), .failure(.notConnected("Vokal")))
        XCTAssertEqual(plan(device: device(), control: allowed(), snapshot: snapshot(mix2Read: false)), .failure(.mixNotRead(2)))
        XCTAssertEqual(plan(input: 9, device: device(), control: allowed(), snapshot: on), .failure(.unknownInput(mix: 2, input: 9)))
    }

    func testMuteModes() {
        let control = allowed()
        XCTAssertEqual(plan(.on, device: device(), control: control, snapshot: snapshot()),
                       .success(.channelMute(mix: 2, input: 1, on: true)))
        XCTAssertEqual(plan(.off, device: device(), control: control, snapshot: snapshot(kickMuted: true)),
                       .success(.channelMute(mix: 2, input: 1, on: false)))
        XCTAssertEqual(plan(.toggle, device: device(), control: control, snapshot: snapshot(kickMuted: false)),
                       .success(.channelMute(mix: 2, input: 1, on: true)))
        XCTAssertEqual(plan(.toggle, device: device(), control: control, snapshot: snapshot(kickMuted: true)),
                       .success(.channelMute(mix: 2, input: 1, on: false)))
    }

    func testWriteLimiterAllowsABurstThenSlows() {
        var limiter = KLANGWriteLimiter()
        let start = Date(timeIntervalSince1970: 1000)
        for _ in 0..<Int(KLANGWriteLimiter.capacity) { XCTAssertTrue(limiter.allow(now: start)) }
        XCTAssertFalse(limiter.allow(now: start))
        XCTAssertFalse(limiter.allow(now: start.addingTimeInterval(0.1)))
        XCTAssertTrue(limiter.allow(now: start.addingTimeInterval(0.35)))
        XCTAssertFalse(limiter.allow(now: start.addingTimeInterval(0.36)))
    }

    func testWriteAppliedCheck() {
        let mix = snapshot(kickMuted: true).state.mixes[2]!
        XCTAssertEqual(KLANGWrite.channelMute(mix: 2, input: 1, on: true).isApplied(in: mix), true)
        XCTAssertEqual(KLANGWrite.channelMute(mix: 2, input: 1, on: false).isApplied(in: mix), false)
        XCTAssertNil(KLANGWrite.channelMute(mix: 2, input: 5, on: true).isApplied(in: mix))
    }

    func testRotationWaitsForAReadBeforeSwitching() {
        var state = KLANGProcessorState()
        var rotation = KLANGMixRotation()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(rotation.canSwitch(state: state, now: t0))
        rotation.follow(4, now: t0)
        XCTAssertEqual(rotation.followed, 4)
        XCTAssertFalse(rotation.canSwitch(state: state, now: t0.addingTimeInterval(1)))
        var mix = KLANGMix(number: 4, name: "WT 3")
        mix.stateReadAt = t0.addingTimeInterval(1)
        state.mixes[4] = mix
        XCTAssertFalse(rotation.canSwitch(state: state, now: t0.addingTimeInterval(1.1)))
        XCTAssertTrue(rotation.canSwitch(state: state, now: t0.addingTimeInterval(1.01 + KLANGMixRotation.settle)))
        // A read that never comes stops blocking after the timeout.
        rotation.follow(5, now: t0)
        XCTAssertTrue(rotation.canSwitch(state: state, now: t0.addingTimeInterval(KLANGMixRotation.readTimeout)))
    }

    func testControlStoreStartsOffAndPersists() throws {
        let suite = "KLANGControlTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KLANGControlStore(defaults: defaults)
        XCTAssertEqual(store.settings(for: deviceID), KLANGControlSettings())
        XCTAssertFalse(store.settings(for: deviceID).allows(mix: 1))
        store.setMix(3, allowed: true, for: deviceID)
        XCTAssertFalse(store.settings(for: deviceID).allows(mix: 3), "allowing a mix doesn't turn control on")
        store.setEnabled(true, for: deviceID)
        XCTAssertTrue(store.settings(for: deviceID).allows(mix: 3))

        let entry = KLANGControlLogEntry(id: UUID(), date: Date(timeIntervalSince1970: 5), deviceID: deviceID,
                                         summary: "Muted 1 KICK in WT 2", source: "Automation", status: .sent, detail: nil)
        store.append(entry)
        store.update(entry.id, status: .confirmed, detail: nil)

        let reopened = KLANGControlStore(defaults: defaults)
        XCTAssertTrue(reopened.settings(for: deviceID).allows(mix: 3))
        XCTAssertEqual(reopened.entries(for: deviceID).map(\.status), [.confirmed])
        reopened.setMix(3, allowed: false, for: deviceID)
        XCTAssertFalse(reopened.settings(for: deviceID).allows(mix: 3))
        reopened.clearLog(for: deviceID)
        XCTAssertTrue(KLANGControlStore(defaults: defaults).entries(for: deviceID).isEmpty)
    }

    func testHubRefusesAnUnknownDeviceWithoutSending() throws {
        let suite = "KLANGControlTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let control = KLANGControlStore(defaults: defaults)
        let hub = KLANGProcessorHub(control: control)
        XCTAssertEqual(hub.perform(.mute(mix: 1, input: 1, mode: .on), deviceID: UUID(), source: "Test").failure, .noDevice)
        XCTAssertEqual(hub.perform(.cue(mix: 1), deviceID: nil, source: "Test").failure, .noDevice)
        XCTAssertTrue(control.log.isEmpty)
        XCTAssertTrue(hub.cuedMixes.isEmpty)
    }

    func testActionConfigLoadsPartialData() throws {
        let empty = try JSONDecoder().decode(KLANGActionConfig.self, from: Data("{}".utf8))
        XCTAssertNil(empty.deviceId)
        XCTAssertEqual(empty.kind, .mute)
        XCTAssertEqual(empty.mix, 1)
        XCTAssertEqual(empty.muteMode, .on)
        XCTAssertEqual(empty.nudgeDB, 1)
        XCTAssertEqual(empty.snapshotNumber, 1)
        let bad = try JSONDecoder().decode(KLANGActionConfig.self, from: Data(#"{"mix":4,"muteMode":"explode","kind":"launch"}"#.utf8))
        XCTAssertEqual(bad.mix, 4)
        XCTAssertEqual(bad.muteMode, .on)
        XCTAssertEqual(bad.kind, .mute)
        let config = KLANGActionConfig(deviceId: deviceID, kind: .nudgeLevel, mix: 12, input: 7, muteMode: .toggle,
                                       nudgeDB: -1.5, mixName: "WT 10", channelName: "OH")
        let decoded = try JSONDecoder().decode(KLANGActionConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded, config)
    }

    func testActionConfigCommands() {
        func command(_ kind: KLANGActionConfig.Kind) -> KLANGCommand {
            KLANGActionConfig(kind: kind, mix: 3, input: 5, muteMode: .off, levelDB: -12, nudgeDB: 2, snapshotNumber: 4).command
        }
        XCTAssertEqual(command(.mute), .mute(mix: 3, input: 5, mode: .off))
        XCTAssertEqual(command(.setLevel), .setLevel(mix: 3, input: 5, dB: -12))
        XCTAssertEqual(command(.nudgeLevel), .nudgeLevel(mix: 3, input: 5, byDB: 2))
        XCTAssertEqual(command(.setMixLevel), .setMixLevel(mix: 3, dB: -12))
        XCTAssertEqual(command(.nudgeMix), .nudgeMix(mix: 3, byDB: 2))
        XCTAssertEqual(command(.cue), .cue(mix: 3))
        XCTAssertEqual(command(.cueOff), .cue(mix: 0))
        XCTAssertEqual(command(.recallSnapshot), .recallSnapshot(.index(4)))
        XCTAssertEqual(command(.nextSnapshot), .recallSnapshot(.next))
        XCTAssertEqual(command(.previousSnapshot), .recallSnapshot(.previous))
    }

    func testButtonActionCarriesAKLANGCommand() throws {
        let action = ButtonModuleAction.klang(KLANGActionConfig(deviceId: deviceID, kind: .cue, mix: 12, mixName: "WT 10"))
        let decoded = try JSONDecoder().decode(ButtonModuleAction.self, from: JSONEncoder().encode(action))
        XCTAssertEqual(decoded, action)
    }

    // MARK: Levels, nudges, cue and snapshots

    func testLevelAndNudgeEncodingsMatchWhatTheProcessorTook() {
        let gain = decoded(.channelGain(mix: 12, input: 4, dB: -15.5))
        XCTAssertEqual(gain?.address, "/Kf/ui/12/ch/4/gaindB")
        XCTAssertEqual(gain?.arguments, [.float(-15.5), .string("ab12")])
        let output = decoded(.mixOutput(mix: 12, dB: -2))
        XCTAssertEqual(output?.address, "/Kf/ui/12/gaindB")
        XCTAssertEqual(output?.arguments, [.float(-2), .string("ab12")])
        XCTAssertTrue(KLANGProtocol.isWriteAddress(gain?.address ?? ""))
        // Above 0 the master raises every input instead, so nothing above 0 is ever sent.
        XCTAssertEqual(decoded(.mixOutput(mix: 12, dB: 3))?.arguments, [.float(0), .string("ab12")])
    }

    func testCueAndSnapshotEncodings() {
        let cue = decoded(.engineerCue(mix: 12))
        XCTAssertEqual(cue?.address, "/KLANGfabrik/control/AssignCueOut")
        XCTAssertEqual(cue?.arguments, [.int(12), .string("ab12")])
        XCTAssertEqual(decoded(.engineerCue(mix: 0))?.arguments, [.int(0), .string("ab12")])
        let recall = decoded(.recallSnapshot(.index(3)))
        XCTAssertEqual(recall?.address, "/KLANGfabrik/control/RecallSnapshotByIndex")
        XCTAssertEqual(recall?.arguments, [.int(2), .string("ab12")])
        XCTAssertEqual(decoded(.recallSnapshot(.next))?.address, "/KLANGfabrik/control/RecallNextSnapshot")
        XCTAssertEqual(decoded(.recallSnapshot(.previous))?.arguments, [.string("ab12")])
        // None of these is on the read path's list.
        for write in [KLANGWrite.engineerCue(mix: 1), .recallSnapshot(.next), .recallSnapshot(.index(1))] {
            XCTAssertFalse(KLANGProtocol.readOnlyAddresses.contains(write.address))
            XCTAssertNil(write.mix)
            XCTAssertFalse(write.isCheckable)
        }
    }

    func testEachKindOfCommandNeedsItsOwnPermission() {
        let on = snapshot()
        // Levels are off unless turned on.
        XCTAssertEqual(plan(.setLevel(mix: 2, input: 1, dB: -10), device: device(), control: allowed(), snapshot: on),
                       .failure(.notAllowed(device: "Vokal", .levels)))
        XCTAssertEqual(plan(.nudgeMix(mix: 2, byDB: 1), device: device(), control: allowed(), snapshot: on),
                       .failure(.notAllowed(device: "Vokal", .levels)))
        // Snapshots are off unless turned on.
        XCTAssertEqual(plan(.recallSnapshot(.next), device: device(), control: allowed(), snapshot: on),
                       .failure(.notAllowed(device: "Vokal", .snapshots)))
        // Mutes can be turned off.
        var noMutes = allowed()
        noMutes.allowsMutes = false
        XCTAssertEqual(plan(device: device(), control: noMutes, snapshot: on), .failure(.notAllowed(device: "Vokal", .mutes)))
        // Cue needs no allowed mix: it changes only what the cue output plays.
        XCTAssertEqual(plan(.cue(mix: 2), device: device(), control: KLANGControlSettings(isEnabled: true), snapshot: on),
                       .success(.engineerCue(mix: 2)))
        var noCue = allowed()
        noCue.allowsCue = false
        XCTAssertEqual(plan(.cue(mix: 2), device: device(), control: noCue, snapshot: on), .failure(.notAllowed(device: "Vokal", .cue)))
        // Control off still blocks everything, cue included.
        XCTAssertEqual(plan(.cue(mix: 2), device: device(), control: KLANGControlSettings(), snapshot: on), .failure(.controlOff("Vokal")))
        // Levels still need an allowed mix.
        XCTAssertEqual(plan(.setLevel(mix: 2, input: 1, dB: 0), device: device(), control: allowed([3], levels: true), snapshot: on),
                       .failure(.mixNotAllowed(device: "Vokal", mix: 2)))
    }

    func testLevelsAreClampedAndCheckedAgainstTheMix() {
        let control = allowed(levels: true)
        XCTAssertEqual(plan(.setLevel(mix: 2, input: 1, dB: 40), device: device(), control: control, snapshot: snapshot()),
                       .success(.channelGain(mix: 2, input: 1, dB: KLANGWrite.maxGainDB)))
        XCTAssertEqual(plan(.setLevel(mix: 2, input: 1, dB: -500), device: device(), control: control, snapshot: snapshot()),
                       .success(.channelGain(mix: 2, input: 1, dB: KLANGWrite.minGainDB)))
        XCTAssertEqual(plan(.nudgeLevel(mix: 2, input: 1, byDB: -1), device: device(), control: control, snapshot: snapshot(kickGain: -14.5)),
                       .success(.channelGain(mix: 2, input: 1, dB: -15.5)))
        XCTAssertEqual(plan(.nudgeLevel(mix: 2, input: 1, byDB: 3), device: device(), control: control, snapshot: snapshot(kickGain: 9)),
                       .success(.channelGain(mix: 2, input: 1, dB: KLANGWrite.maxGainDB)))
        // Mix levels are the output level, kept between -90 and 0 dB.
        XCTAssertEqual(plan(.nudgeMix(mix: 2, byDB: -1), device: device(), control: control, snapshot: snapshot()),
                       .success(.mixOutput(mix: 2, dB: -7)))
        XCTAssertEqual(plan(.nudgeMix(mix: 2, byDB: 25), device: device(), control: control, snapshot: snapshot()),
                       .success(.mixOutput(mix: 2, dB: 0)))
        XCTAssertEqual(plan(.nudgeMix(mix: 2, byDB: -10), device: device(), control: control, snapshot: snapshot(output: -85)),
                       .success(.mixOutput(mix: 2, dB: KLANGWrite.minOutputDB)))
        XCTAssertEqual(plan(.nudgeMix(mix: 2, byDB: 1), device: device(), control: control, snapshot: snapshot(output: nil)),
                       .failure(.mixNotRead(2)))
        XCTAssertEqual(plan(.setMixLevel(mix: 2, dB: -100), device: device(), control: control, snapshot: snapshot()),
                       .success(.mixOutput(mix: 2, dB: KLANGWrite.minOutputDB)))
        XCTAssertEqual(plan(.setMixLevel(mix: 2, dB: 4), device: device(), control: control, snapshot: snapshot()),
                       .success(.mixOutput(mix: 2, dB: 0)))
        XCTAssertEqual(plan(.setMixLevel(mix: 2, dB: -3), device: device(), control: allowed([3], levels: true), snapshot: snapshot()),
                       .failure(.mixNotAllowed(device: "Vokal", mix: 2)))
        XCTAssertEqual(plan(.setLevel(mix: 2, input: 9, dB: 0), device: device(), control: control, snapshot: snapshot()),
                       .failure(.unknownInput(mix: 2, input: 9)))
        XCTAssertEqual(plan(.nudgeMix(mix: 2, byDB: 1), device: device(), control: control, snapshot: snapshot(mix2Read: false)),
                       .failure(.mixNotRead(2)))
    }

    func testCueAndSnapshotNumbersAreChecked() {
        let control = allowed(snapshots: true)
        // The test processor has two mixes.
        XCTAssertEqual(plan(.cue(mix: 0), device: device(), control: control, snapshot: snapshot()), .success(.engineerCue(mix: 0)))
        XCTAssertEqual(plan(.cue(mix: 3), device: device(), control: control, snapshot: snapshot()), .failure(.unknownMix(3)))
        XCTAssertEqual(plan(.cue(mix: 1), device: device(), control: control, snapshot: snapshot(online: false)),
                       .failure(.notConnected("Vokal")))
        XCTAssertEqual(plan(.recallSnapshot(.index(0)), device: device(), control: control, snapshot: snapshot()),
                       .failure(.unknownSnapshot(0)))
        XCTAssertEqual(plan(.recallSnapshot(.index(5)), device: device(), control: control, snapshot: snapshot()),
                       .success(.recallSnapshot(.index(5))))
    }

    func testLevelAndNudgeAppliedChecks() {
        var mix = snapshot(kickGain: -15.5).state.mixes[2]!
        XCTAssertEqual(KLANGWrite.channelGain(mix: 2, input: 1, dB: -15.5).isApplied(in: mix), true)
        XCTAssertEqual(KLANGWrite.channelGain(mix: 2, input: 1, dB: -14.5).isApplied(in: mix), false)
        XCTAssertEqual(KLANGWrite.mixOutput(mix: 2, dB: -6).isApplied(in: mix), true)
        XCTAssertEqual(KLANGWrite.mixOutput(mix: 2, dB: -5).isApplied(in: mix), false)
        mix.outputLevelDB = nil
        XCTAssertNil(KLANGWrite.mixOutput(mix: 2, dB: -6).isApplied(in: mix))
        XCTAssertNil(KLANGWrite.engineerCue(mix: 2).isApplied(in: mix))
    }

    func testSummaries() {
        let state = snapshot().state
        XCTAssertEqual(KLANGProcessorHub.summary(of: .channelMute(mix: 2, input: 1, on: true), state: state), "Muted 1 KICK in WT 1")
        XCTAssertEqual(KLANGProcessorHub.summary(of: .channelGain(mix: 2, input: 1, dB: -15), state: state),
                       "Set 1 KICK in WT 1 to \u{2212}15.0 dB")
        XCTAssertEqual(KLANGProcessorHub.summary(of: .mixOutput(mix: 2, dB: -3), state: state), "Set WT 1 output to \u{2212}3.0 dB")
        XCTAssertEqual(KLANGProcessorHub.summary(of: .engineerCue(mix: 2), state: state), "Cued WT 1")
        XCTAssertEqual(KLANGProcessorHub.summary(of: .engineerCue(mix: 7), state: state), "Cued mix 7")
        XCTAssertEqual(KLANGProcessorHub.summary(of: .engineerCue(mix: 0), state: state), "Turned Engineer Cue off")
        XCTAssertEqual(KLANGProcessorHub.summary(of: .recallSnapshot(.index(3)), state: state), "Recalled snapshot 3")
    }

    func testControlSettingsLoadOlderData() throws {
        // Saved before levels, cue and snapshots had their own switches.
        let old = try JSONDecoder().decode(KLANGControlSettings.self, from: Data(#"{"isEnabled":true,"allowedMixes":[12]}"#.utf8))
        XCTAssertTrue(old.isEnabled)
        XCTAssertTrue(old.allows(mix: 12))
        XCTAssertTrue(old.allows(.mutes))
        XCTAssertTrue(old.allows(.cue))
        XCTAssertFalse(old.allows(.levels))
        XCTAssertFalse(old.allows(.snapshots))
    }
}

final class KLANGCueModuleModelTests: XCTestCase {
    func testLoadsPartialDataAndClamps() throws {
        let empty = try JSONDecoder().decode(KLANGCueModuleModel.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, KLANGCueModuleModel())
        XCTAssertNil(empty.mixes)
        XCTAssertTrue(empty.showsOffButton)
        XCTAssertTrue(empty.tapCuedMixToTurnOff)
        XCTAssertFalse(empty.worksWhileEditing)
        let odd = try JSONDecoder().decode(KLANGCueModuleModel.self, from: Data(#"{"columns":40,"mixes":[5,0,3,3,99]}"#.utf8))
        XCTAssertEqual(odd.columns, KLANGCueModuleModel.maxColumns)
        XCTAssertEqual(odd.mixes, [3, 5])
        let model = KLANGCueModuleModel(deviceID: UUID(), mixes: [2, 12], columns: 3, showsOffButton: false)
        XCTAssertEqual(try JSONDecoder().decode(KLANGCueModuleModel.self, from: JSONEncoder().encode(model)), model)
    }

    func testShownMixes() {
        XCTAssertEqual(KLANGCueModuleModel().shownMixes(mixCount: 4), [1, 2, 3, 4])
        XCTAssertEqual(KLANGCueModuleModel().shownMixes(mixCount: 0).count, ConsoleMetersModuleModel.klangMaxMix)
        XCTAssertEqual(KLANGCueModuleModel(mixes: [2, 12]).shownMixes(mixCount: 10), [2])
    }

    @MainActor
    func testCueButtonsTakeTapsInLiveMode() {
        let module = DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel()), order: 0)
        XCTAssertTrue(module.allowsInteractionLiveMode)
    }

    func testModuleKindRoundTrips() throws {
        let kind = DashboardModuleKind.klangCue(KLANGCueModuleModel(mixes: [12]))
        let decoded = try JSONDecoder().decode(DashboardModuleKind.self, from: JSONEncoder().encode(kind))
        XCTAssertEqual(decoded, kind)
    }

    func testPicksTheOnlyProcessor() {
        let klang = ExternalDeviceConfig(id: UUID(), name: "Vokal", kind: .klangProcessor, host: "192.0.2.10", port: 9110)
        let console = ExternalDeviceConfig(id: UUID(), name: "X32", kind: .audioConsole, host: "192.0.2.11", port: 10023)
        XCTAssertEqual(KLANGCueModuleModel().resolvedDeviceID(in: [console, klang]), klang.id)
        XCTAssertNil(KLANGCueModuleModel(deviceID: console.id).resolvedDeviceID(in: [console, klang]))
        let second = ExternalDeviceConfig(id: UUID(), name: "Fabrik", kind: .klangProcessor, host: "192.0.2.12", port: 9110)
        XCTAssertNil(KLANGCueModuleModel().resolvedDeviceID(in: [klang, second]))
        XCTAssertEqual(KLANGCueModuleModel(deviceID: second.id).resolvedDeviceID(in: [klang, second]), second.id)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
