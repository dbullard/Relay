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

    private func snapshot(online: Bool = true, kickMuted: Bool = false, mix2Read: Bool = true) -> KLANGProcessorClient.Snapshot {
        var state = KLANGProcessorState()
        var mix = KLANGMix(number: 2, name: "WT 1")
        mix.channels[1] = KLANGChannel(input: 1, name: "KICK", colorARGB: nil, isVisible: true, gainDB: 0,
                                       isMuted: kickMuted, isSoloed: false, linkedStereoChannel: nil, groupID: nil)
        mix.stateReadAt = mix2Read ? Date(timeIntervalSince1970: 100) : nil
        state.mixes[2] = mix
        return KLANGProcessorClient.Snapshot(phase: online ? .online : .notAnswering, state: state)
    }

    private func allowed(_ mixes: Set<Int> = [2]) -> KLANGControlSettings {
        KLANGControlSettings(isEnabled: true, allowedMixes: mixes)
    }

    private func plan(
        _ mode: KLANGMuteMode = .on, mix: Int = 2, input: Int = 1,
        device: ExternalDeviceConfig?, control: KLANGControlSettings, snapshot: KLANGProcessorClient.Snapshot?
    ) -> Result<KLANGWrite, KLANGControlRefusal> {
        KLANGProcessorHub.muteWrite(mode: mode, mix: mix, input: input, device: device, control: control, snapshot: snapshot)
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

        let entry = KLANGControlLogEntry(id: UUID(), date: Date(timeIntervalSince1970: 5), deviceID: deviceID, mix: 3,
                                         mixName: "WT 2", input: 1, channelName: "KICK", muted: true,
                                         source: "Automation", status: .sent, detail: nil)
        store.append(entry)
        store.update(entry.id, status: .confirmed, detail: nil)
        XCTAssertEqual(entry.summary, "Muted 1 KICK in WT 2")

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
        XCTAssertEqual(hub.setMute(deviceID: UUID(), mix: 1, input: 1, mode: .on, source: "Test").failure, .noDevice)
        XCTAssertEqual(hub.setMute(deviceID: nil, mix: 1, input: 1, mode: .on, source: "Test").failure, .noDevice)
        XCTAssertTrue(control.log.isEmpty)
    }

    func testMuteActionConfigLoadsPartialData() throws {
        let empty = try JSONDecoder().decode(DashboardGraph.KLANGMuteActionConfig.self, from: Data("{}".utf8))
        XCTAssertNil(empty.deviceId)
        XCTAssertEqual(empty.mix, 1)
        XCTAssertEqual(empty.mode, .on)
        let bad = try JSONDecoder().decode(DashboardGraph.KLANGMuteActionConfig.self, from: Data(#"{"mix":4,"mode":"explode"}"#.utf8))
        XCTAssertEqual(bad.mix, 4)
        XCTAssertEqual(bad.mode, .on)
        let config = DashboardGraph.KLANGMuteActionConfig(deviceId: deviceID, mix: 12, input: 7, mode: .toggle, mixName: "WT 10", channelName: "OH")
        let decoded = try JSONDecoder().decode(DashboardGraph.KLANGMuteActionConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded, config)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
