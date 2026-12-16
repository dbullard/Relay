import XCTest
@testable import Relay

final class X32MeterProtocolTests: XCTestCase {

    private func pad(_ s: String) -> [UInt8] {
        var b = Array(s.utf8) + [0]
        while b.count % 4 != 0 { b.append(0) }
        return b
    }

    private func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)]
    }

    private func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    }

    /// A `/meters/N ,b` reply laid out as the X32 sends it: big-endian blob size, then a
    /// little-endian count and little-endian floats.
    private func reply(bank: Int, levels: [Float], declaredCount: Int? = nil) -> Data {
        var blob = le32(UInt32(declaredCount ?? levels.count))
        for level in levels { blob += le32(level.bitPattern) }
        return Data(pad("/meters/\(bank)") + pad(",b") + be32(UInt32(blob.count)) + blob)
    }

    func testSubscribeMessageBytes() {
        let expected: [UInt8] = pad("/meters") + pad(",siii") + pad("/meters/1") + [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
        XCTAssertEqual([UInt8](X32MeterProtocol.subscribeMessage()), expected)
        XCTAssertEqual([UInt8](X32MeterProtocol.subscribeMessage(bank: 1, timeFactor: 1)).suffix(4), [0, 0, 0, 1])
    }

    func testParsesInputBank() throws {
        var levels = [Float](repeating: 0, count: 96)
        levels[0] = 1.0
        levels[4] = 0.5
        levels[31] = 0.001
        levels[40] = 0.9  // a gate GR value, after the 32 inputs
        let parsed = try XCTUnwrap(X32MeterProtocol.parseReply(reply(bank: 1, levels: levels)))
        XCTAssertEqual(parsed.bank, 1)
        XCTAssertEqual(parsed.levels.count, 96)
        XCTAssertEqual(parsed.levels[0], 1.0)
        XCTAssertEqual(parsed.levels[4], 0.5)
        XCTAssertEqual(parsed.levels[31], 0.001)
        XCTAssertEqual(parsed.levels[40], 0.9)
    }

    func testParsesSingleStripBank() throws {
        let parsed = try XCTUnwrap(X32MeterProtocol.parseReply(reply(bank: 6, levels: [0.1, 0.2, 0.3, 0.4])))
        XCTAssertEqual(parsed.bank, 6)
        XCTAssertEqual(parsed.levels, [0.1, 0.2, 0.3, 0.4])
    }

    func testCountLargerThanBlobIsCappedAtBlobSize() throws {
        let parsed = try XCTUnwrap(X32MeterProtocol.parseReply(reply(bank: 1, levels: [0.5, 0.25], declaredCount: 96)))
        XCTAssertEqual(parsed.levels, [0.5, 0.25])
    }

    func testRejectsOtherPackets() {
        // A name reply from the command side.
        let nameReply = Data(pad("/ch/01/config/name") + pad(",s") + pad("Kick"))
        XCTAssertNil(X32MeterProtocol.parseReply(nameReply))
        // A meter address with the wrong type.
        XCTAssertNil(X32MeterProtocol.parseReply(Data(pad("/meters/1") + pad(",i") + be32(3))))
        // A blob cut short.
        let truncated = reply(bank: 1, levels: [0.5, 0.5, 0.5]).dropLast(6)
        XCTAssertNil(X32MeterProtocol.parseReply(Data(truncated)))
        XCTAssertNil(X32MeterProtocol.parseReply(Data()))
    }

    func testLinearToDBFS() {
        XCTAssertEqual(X32MeterProtocol.dbfs(fromLinear: 1.0), 0, accuracy: 0.001)
        XCTAssertEqual(X32MeterProtocol.dbfs(fromLinear: 0.5), -6.02, accuracy: 0.01)
        XCTAssertEqual(X32MeterProtocol.dbfs(fromLinear: 8.0), 18.06, accuracy: 0.01)
        XCTAssertEqual(X32MeterProtocol.dbfs(fromLinear: 0), X32MeterProtocol.floorDB)
        XCTAssertEqual(X32MeterProtocol.dbfs(fromLinear: -1), X32MeterProtocol.floorDB)
        XCTAssertEqual(X32MeterProtocol.dbfs(fromLinear: .nan), X32MeterProtocol.floorDB)
        XCTAssertEqual(X32MeterProtocol.dbfs(fromLinear: 1e-9), X32MeterProtocol.floorDB)
    }

    private func parameter(_ address: String, int value: Int32) -> Data {
        Data(pad(address) + pad(",i") + be32(UInt32(bitPattern: value)))
    }

    private func parameter(_ address: String, float value: Float) -> Data {
        Data(pad(address) + pad(",f") + be32(value.bitPattern))
    }

    func testSwitchAndRangeQueries() {
        XCTAssertEqual(X32MeterProtocol.switchAddress(channel: 3, section: .dynamics), "/ch/03/dyn/on")
        XCTAssertEqual(X32MeterProtocol.switchAddress(channel: 32, section: .gate), "/ch/32/gate/on")
        XCTAssertEqual(X32MeterProtocol.gateRangeAddress(channel: 7), "/ch/07/gate/range")
        XCTAssertEqual([UInt8](X32MeterProtocol.queryMessage("/ch/03/dyn/on")), pad("/ch/03/dyn/on"))
    }

    func testParsesParameterReplies() {
        XCTAssertEqual(X32MeterProtocol.parseParameterReply(parameter("/ch/03/dyn/on", int: 1)),
                       .switchState(channel: 3, section: .dynamics, isOn: true))
        XCTAssertEqual(X32MeterProtocol.parseParameterReply(parameter("/ch/32/gate/on", int: 0)),
                       .switchState(channel: 32, section: .gate, isOn: false))
        XCTAssertEqual(X32MeterProtocol.parseParameterReply(parameter("/ch/05/gate/range", float: 1)),
                       .gateRange(channel: 5, rangeDB: 60))
        XCTAssertEqual(X32MeterProtocol.parseParameterReply(parameter("/ch/05/gate/range", float: 0)),
                       .gateRange(channel: 5, rangeDB: 3))
        // Other parameters, channels out of range, and meter replies are ignored.
        XCTAssertNil(X32MeterProtocol.parseParameterReply(parameter("/ch/03/mix/on", int: 1)))
        XCTAssertNil(X32MeterProtocol.parseParameterReply(parameter("/ch/33/dyn/on", int: 1)))
        XCTAssertNil(X32MeterProtocol.parseParameterReply(Data(pad("/ch/01/config/name") + pad(",s") + pad("Kick"))))
        XCTAssertNil(X32MeterProtocol.parseParameterReply(reply(bank: 1, levels: [0.5])))
    }

    func testReductionFromLinearGain() {
        XCTAssertEqual(X32MeterProtocol.reductionDB(fromLinearGain: 1), 0)
        XCTAssertEqual(X32MeterProtocol.reductionDB(fromLinearGain: 1.2), 0)
        XCTAssertEqual(X32MeterProtocol.reductionDB(fromLinearGain: 0.5), 6.02, accuracy: 0.01)
        XCTAssertEqual(X32MeterProtocol.reductionDB(fromLinearGain: 0.001), 60, accuracy: 0.01)
        XCTAssertEqual(X32MeterProtocol.reductionDB(fromLinearGain: 0), 120)
    }

    @MainActor
    func testSourceShowsCompressorAndGateOnlyWhileOn() throws {
        let source = X32MeterSource(host: "192.0.2.10")
        var values = [Float](repeating: 0.1, count: 96)
        values[32 + 1] = 0.5     // channel 2 gate: 6 dB down
        values[32 + 2] = 0.0005  // channel 3 gate: past its 40 dB range, shut
        values[64 + 1] = 0.25    // channel 2 compressor: 12 dB of reduction
        let meters = reply(bank: 1, levels: values)

        // Not shown: levels only.
        source.ingest(meters)
        XCTAssertEqual(try XCTUnwrap(source.latestFrame).dynamics, [])

        source.setReadsDynamics(true)
        source.ingest(meters)
        // On/off not known yet: nothing shows.
        XCTAssertEqual(try XCTUnwrap(source.latestFrame).dynamics[1], .none)

        source.ingest(parameter("/ch/02/dyn/on", int: 1))
        source.ingest(parameter("/ch/02/gate/on", int: 1))
        source.ingest(parameter("/ch/03/gate/on", int: 1))
        source.ingest(parameter("/ch/03/gate/range", float: 37.0 / 57.0))  // 40 dB
        source.ingest(meters)
        var frame = try XCTUnwrap(source.latestFrame)
        XCTAssertEqual(try XCTUnwrap(frame.dynamics[1].gainReductionDB), 12.04, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(frame.dynamics[1].gateAttenuationDB), 6.02, accuracy: 0.01)
        XCTAssertEqual(frame.dynamics[2].gateAttenuationDB, ConsoleChannelDynamics.gateShut)
        XCTAssertNil(frame.dynamics[2].gainReductionDB)

        source.ingest(parameter("/ch/02/dyn/on", int: 0))
        source.ingest(meters)
        frame = try XCTUnwrap(source.latestFrame)
        XCTAssertNil(frame.dynamics[1].gainReductionDB)
        XCTAssertNotNil(frame.dynamics[1].gateAttenuationDB)

        // Turning the display off forgets the switch states.
        source.setReadsDynamics(false)
        source.ingest(meters)
        XCTAssertEqual(try XCTUnwrap(source.latestFrame).dynamics, [])
    }
}

@MainActor
final class ConsoleMeterDisplayTests: XCTestCase {
    private let floor = ConsoleMeterDisplay.floorDB

    func testRiseIsInstantAndReleaseIsLinear() {
        var peakSetAt: [Date] = []
        let t0 = Date()
        let up = ConsoleMeterDisplay.step(levels: [floor], peaks: [floor], peakSetAt: &peakSetAt,
                                          targets: [-10], now: t0, elapsed: 1.0 / 30)
        XCTAssertEqual(up.levels, [-10])
        XCTAssertEqual(up.peaks, [-10])
        XCTAssertTrue(up.moving)

        // 0.5 s later the signal is gone: the level falls 12 dB (24 dB/s); the peak holds.
        let down = ConsoleMeterDisplay.step(levels: up.levels, peaks: up.peaks, peakSetAt: &peakSetAt,
                                            targets: [floor], now: t0.addingTimeInterval(0.5), elapsed: 0.5)
        XCTAssertEqual(down.levels, [-22])
        XCTAssertEqual(down.peaks, [-10])

        // After the 1.5 s hold, the peak falls too.
        let later = ConsoleMeterDisplay.step(levels: down.levels, peaks: down.peaks, peakSetAt: &peakSetAt,
                                             targets: [floor], now: t0.addingTimeInterval(2.0), elapsed: 0.25)
        XCTAssertEqual(later.peaks, [-16])
    }

    func testValuesAreRoundedSoTinyChangesDontRedraw() {
        var peakSetAt: [Date] = []
        let a = ConsoleMeterDisplay.step(levels: [], peaks: [], peakSetAt: &peakSetAt,
                                         targets: [-20.1], now: Date(), elapsed: 0)
        XCTAssertEqual(a.levels, [-20])
        let b = ConsoleMeterDisplay.step(levels: a.levels, peaks: a.peaks, peakSetAt: &peakSetAt,
                                         targets: [-19.9], now: Date(), elapsed: 0)
        XCTAssertEqual(b.levels, a.levels)
    }

    func testSilenceIsAtRest() {
        var peakSetAt: [Date] = []
        let rest = ConsoleMeterDisplay.step(levels: [floor, floor], peaks: [floor, floor], peakSetAt: &peakSetAt,
                                            targets: [floor, floor], now: Date(), elapsed: 1.0 / 30)
        XCTAssertFalse(rest.moving)
    }

    func testStatusFollowsFrames() {
        let display = ConsoleMeterDisplay()
        let t0 = Date()
        display.reset(now: t0)
        display.apply(frame: nil, failure: nil, now: t0.addingTimeInterval(1), elapsed: 0.03)
        XCTAssertEqual(display.status, .connecting)
        display.apply(frame: nil, failure: nil, now: t0.addingTimeInterval(5), elapsed: 0.03)
        XCTAssertEqual(display.status, .noData)

        let frame = X32MeterSource.Frame(levelsDB: [-6, floor], receivedAt: t0.addingTimeInterval(5))
        display.apply(frame: frame, failure: nil, now: t0.addingTimeInterval(5.1), elapsed: 0.03)
        XCTAssertEqual(display.status, .live)
        XCTAssertEqual(display.levelsDB, [-6, floor])

        // Same frame, now too old: stale, and the level starts to fall.
        display.apply(frame: frame, failure: nil, now: t0.addingTimeInterval(7), elapsed: 0.1)
        XCTAssertEqual(display.status, .stale)
        XCTAssertLessThan(display.levelsDB[0], -6)

        display.apply(frame: nil, failure: "Couldn't reach 192.0.2.1", now: t0.addingTimeInterval(8), elapsed: 0.03)
        XCTAssertEqual(display.status, .failed("Couldn't reach 192.0.2.1"))
    }

    @MainActor
    func testDynamicsShowAsSentWhileFreshAndClearWhenStale() {
        let display = ConsoleMeterDisplay()
        let t0 = Date()
        display.reset(now: t0)
        let dynamics = [ConsoleChannelDynamics(gainReductionDB: 12, gateAttenuationDB: 0), .none]
        let frame = ConsoleMeterFrame(levelsDB: [-20, floor], receivedAt: t0, dynamics: dynamics)
        display.apply(frame: frame, failure: nil, now: t0.addingTimeInterval(0.1), elapsed: 0.1)
        XCTAssertEqual(display.dynamics, dynamics)

        // No release on gain reduction: the console already applies its own.
        let eased = [ConsoleChannelDynamics(gainReductionDB: 2, gateAttenuationDB: ConsoleChannelDynamics.gateShut), .none]
        display.apply(frame: ConsoleMeterFrame(levelsDB: [-20, floor], receivedAt: t0.addingTimeInterval(0.2), dynamics: eased),
                      failure: nil, now: t0.addingTimeInterval(0.2), elapsed: 0.03)
        XCTAssertEqual(display.dynamics, eased)

        display.apply(frame: frame, failure: nil, now: t0.addingTimeInterval(10), elapsed: 0.1)
        XCTAssertEqual(display.status, .stale)
        XCTAssertEqual(display.dynamics, [])
    }
}

final class ConsoleMeterHubTests: XCTestCase {
    func testOneSourcePerConsole() {
        let consoleA = UUID(), consoleB = UUID()
        let wanted = ConsoleMeterHub.wantedSources(consumers: [
            UUID(): .init(deviceID: consoleA, host: "192.0.2.10"),
            UUID(): .init(deviceID: consoleA, host: "192.0.2.10"),
            UUID(): .init(deviceID: consoleB, host: "192.0.2.11"),
        ])
        XCTAssertEqual(wanted, [
            consoleA: .init(endpoint: .x32(host: "192.0.2.10"), channels: Array(1...32)),
            consoleB: .init(endpoint: .x32(host: "192.0.2.11"), channels: Array(1...32)),
        ])
        XCTAssertEqual(ConsoleMeterHub.wantedSources(consumers: [:]), [:])
    }

    func testDiGiCoChannelsAreTheUnionOfBridgesOnTheSameAddress() {
        let console = UUID()
        let endpoint = ConsoleMeterEndpoint.digico(host: "192.0.2.20", port: 9010, replyPort: 8010)
        let wanted = ConsoleMeterHub.wantedSources(consumers: [
            UUID(uuidString: "00000000-0000-0000-0000-000000000001")!: .init(deviceID: console, endpoint: endpoint, channels: Array(70...72)),
            UUID(uuidString: "00000000-0000-0000-0000-000000000002")!: .init(deviceID: console, endpoint: endpoint, channels: [1, 2]),
            // Same console, stale address: loses to the first and adds nothing.
            UUID(uuidString: "00000000-0000-0000-0000-000000000003")!: .init(
                deviceID: console, endpoint: .digico(host: "192.0.2.99", port: 9010, replyPort: 8010), channels: [40, 41]),
        ])
        XCTAssertEqual(wanted, [console: .init(endpoint: endpoint, channels: [1, 2, 70, 71, 72])])
    }

    func testDynamicsAreReadWhenAnyBridgeOnTheConsoleShowsThem() {
        let console = UUID(), other = UUID()
        let endpoint = ConsoleMeterEndpoint.digico(host: "192.0.2.20", port: 9010, replyPort: 8010)
        let wanted = ConsoleMeterHub.wantedSources(consumers: [
            UUID(): .init(deviceID: console, endpoint: endpoint, channels: [1], showsDynamics: false),
            UUID(): .init(deviceID: console, endpoint: endpoint, channels: [2], showsDynamics: true),
            UUID(): .init(deviceID: other, endpoint: .x32(host: "192.0.2.10"), channels: [1]),
        ])
        XCTAssertEqual(wanted[console], .init(endpoint: endpoint, channels: [1, 2], dynamics: true))
        XCTAssertEqual(wanted[other]?.dynamics, false)
    }

    @MainActor
    func testRegisterAndUnregisterStartAndStopSources() {
        let hub = ConsoleMeterHub()
        let console = UUID()
        let tileA = UUID(), tileB = UUID()
        hub.register(tileA, deviceID: console, host: "192.0.2.10")
        hub.register(tileB, deviceID: console, host: "192.0.2.10")
        XCTAssertEqual(hub.runningDeviceIDs, [console])
        hub.unregister(tileA)
        XCTAssertEqual(hub.runningDeviceIDs, [console])
        hub.unregister(tileB)
        XCTAssertEqual(hub.runningDeviceIDs, [])
        XCTAssertTrue(hub.display(for: console) === hub.display(for: console))
    }
}

final class ConsoleMetersModuleModelTests: XCTestCase {
    func testDecodesMissingFieldsWithDefaults() throws {
        let model = try JSONDecoder().decode(ConsoleMetersModuleModel.self, from: Data("{}".utf8))
        XCTAssertNil(model.deviceID)
        XCTAssertEqual(model.channels, Array(1...16))
        XCTAssertTrue(model.showChannelNames)
        XCTAssertEqual(model.style, .automatic)
        XCTAssertTrue(model.showDBValues)
        XCTAssertTrue(model.showPeakHold)
        XCTAssertTrue(model.showDynamics)
        XCTAssertNil(model.pickedChannels)
    }

    func testClampsChannelRange() {
        XCTAssertEqual(ConsoleMetersModuleModel(firstChannel: 0, channelCount: 0).channels, [1])
        XCTAssertEqual(ConsoleMetersModuleModel(firstChannel: 70, channelCount: 99).channels, Array(70...101))
        XCTAssertEqual(ConsoleMetersModuleModel(firstChannel: 300, channelCount: 4).channels, [256])
        var x32 = ConsoleMetersModuleModel(firstChannel: 30, channelCount: 16)
        x32.clamp(maxChannel: 32)
        XCTAssertEqual(x32.channels, [30, 31, 32])
    }

    func testPickingChannelsOneByOne() {
        var model = ConsoleMetersModuleModel(firstChannel: 1, channelCount: 4)
        model.toggle(channel: 70, maxChannel: 256)
        XCTAssertEqual(model.channels, [1, 2, 3, 4, 70])
        XCTAssertEqual(model.pickedChannels, [1, 2, 3, 4, 70])
        // Taking the odd one out leaves a plain range again.
        model.toggle(channel: 70, maxChannel: 256)
        XCTAssertNil(model.pickedChannels)
        XCTAssertEqual(model.channels, [1, 2, 3, 4])
        // The last channel stays.
        var one = ConsoleMetersModuleModel(firstChannel: 9, channelCount: 1)
        one.toggle(channel: 9, maxChannel: 256)
        XCTAssertEqual(one.channels, [9])
        // No more than 32.
        var full = ConsoleMetersModuleModel(firstChannel: 1, channelCount: 32)
        full.toggle(channel: 40, maxChannel: 256)
        XCTAssertEqual(full.channels, Array(1...32))
        // A range replaces a pick.
        model.toggle(channel: 9, maxChannel: 256)
        model.setRange(20, 17, maxChannel: 256)
        XCTAssertNil(model.pickedChannels)
        XCTAssertEqual(model.channels, [17, 18, 19, 20])
    }

    func testPicksAreCutToTheConsoleAndSurviveCoding() throws {
        let model = ConsoleMetersModuleModel(pickedChannels: [70, 3, 3, 1, 300], style: .rows, showDBValues: false)
        XCTAssertEqual(model.channels, [1, 3, 70])
        var x32 = model
        x32.clamp(maxChannel: 32)
        XCTAssertEqual(x32.channels, [1, 3])
        let decoded = try JSONDecoder().decode(ConsoleMetersModuleModel.self, from: JSONEncoder().encode(model))
        XCTAssertEqual(decoded, model)
    }

    func testChannelSummary() {
        XCTAssertEqual(ConsoleMetersModuleModel.summary(of: [5]), "Ch 5")
        XCTAssertEqual(ConsoleMetersModuleModel.summary(of: Array(1...12)), "Ch 1–12")
        XCTAssertEqual(ConsoleMetersModuleModel.summary(of: [1, 2, 9]), "3 channels")
    }

    func testScaleLabelsDropWhenCrowded() {
        XCTAssertEqual(ConsoleMeterDrawing.labeledTicks(length: 600, minGap: 24), [0, -6, -12, -24, -40, -60])
        XCTAssertEqual(ConsoleMeterDrawing.labeledTicks(length: 130, minGap: 24), [0, -12, -24, -40, -60])
        XCTAssertEqual(ConsoleMeterDrawing.labeledTicks(length: 20, minGap: 24), [-60])
    }

    func testAutomaticStylePicksRowsForTallTilesAndBridgeForWide() {
        typealias View = ConsoleMeterBridgeView
        XCTAssertEqual(View.resolvedStyle(.automatic, size: CGSize(width: 240, height: 300), count: 8), .rows)
        XCTAssertEqual(View.resolvedStyle(.automatic, size: CGSize(width: 600, height: 200), count: 16), .bridge)
        // Too many channels for rows to fit: the bridge.
        XCTAssertEqual(View.resolvedStyle(.automatic, size: CGSize(width: 240, height: 300), count: 32), .bridge)
        XCTAssertEqual(View.resolvedStyle(.rows, size: CGSize(width: 600, height: 100), count: 32), .rows)
    }

    func testChannelsAreCutToWhatTheConsoleHas() {
        func console(_ id: String) -> ExternalDeviceConfig {
            var d = ExternalDeviceConfig(name: id, kind: .audioConsole, host: "192.0.2.1", port: 9000)
            d.consoleModelIdentifier = id
            return d
        }
        let model = ConsoleMetersModuleModel(firstChannel: 70, channelCount: 8)
        XCTAssertEqual(model.channels(on: console("DiGiCo")), Array(70...77))
        XCTAssertEqual(model.channels(on: console("Behringer_X32")), [32])
        XCTAssertEqual(ConsoleMetersModuleModel(firstChannel: 25, channelCount: 16).channels(on: console("Midas_M32")), Array(25...32))
    }

    func testMeterEndpoints() {
        var digico = ExternalDeviceConfig(name: "Q338", kind: .audioConsole, host: " 192.0.2.2 ", port: 9010)
        digico.consoleModelIdentifier = "DiGiCo"
        digico.digicoReceivePort = 8010
        XCTAssertEqual(ConsoleMetersModuleModel.meterEndpoint(for: digico), .digico(host: "192.0.2.2", port: 9010, replyPort: 8010))
        digico.digicoReceivePort = nil
        digico.port = 0
        XCTAssertEqual(ConsoleMetersModuleModel.meterEndpoint(for: digico), .digico(host: "192.0.2.2", port: 9000, replyPort: 8000))
        digico.host = ""
        XCTAssertNil(ConsoleMetersModuleModel.meterEndpoint(for: digico))

        var x32 = ExternalDeviceConfig(name: "X32", kind: .audioConsole, host: "192.0.2.3", port: 10023)
        x32.consoleModelIdentifier = "Behringer_X32"
        XCTAssertEqual(ConsoleMetersModuleModel.meterEndpoint(for: x32), .x32(host: "192.0.2.3"))
    }

    func testDiGiCoNamesComeFromItsInputList() {
        var digico = ExternalDeviceConfig(name: "Q338", kind: .audioConsole, host: "192.0.2.2", port: 9010)
        digico.consoleModelIdentifier = "DiGiCo"
        digico.digicoInputChannels = [
            .init(channel: 1, stereo: false, name: "KICK IN"),
            .init(channel: 76, stereo: true, name: "TRACKS"),
        ]
        XCTAssertEqual(ConsoleMetersModuleModel.channelNames(for: digico), [1: "KICK IN", 76: "TRACKS"])
    }

    func testModuleKindRoundTrips() throws {
        let kind = DashboardModuleKind.consoleMeters(
            ConsoleMetersModuleModel(deviceID: UUID(), firstChannel: 9, channelCount: 8, showChannelNames: false)
        )
        let data = try JSONEncoder().encode(kind)
        XCTAssertEqual(try JSONDecoder().decode(DashboardModuleKind.self, from: data), kind)
    }

    func testResolvesTheOnlyConsoleWhenNoneIsPicked() {
        func console(_ id: String) -> ExternalDeviceConfig {
            var d = ExternalDeviceConfig(name: id, kind: .audioConsole, host: "192.0.2.1", port: 10023)
            d.consoleModelIdentifier = id
            return d
        }
        let x32 = console("Behringer_X32"), m32 = console("Midas_M32"), digico = console("DiGiCo")
        XCTAssertNil(ConsoleMetersModuleModel().resolvedDeviceID(in: [x32, digico]))
        XCTAssertEqual(ConsoleMetersModuleModel().resolvedDeviceID(in: [digico]), digico.id)
        XCTAssertNil(ConsoleMetersModuleModel().resolvedDeviceID(in: [x32, m32]))
        XCTAssertEqual(ConsoleMetersModuleModel(deviceID: m32.id).resolvedDeviceID(in: [x32, m32]), m32.id)
        // A picked console that was removed doesn't fall back to another one.
        XCTAssertNil(ConsoleMetersModuleModel(deviceID: m32.id).resolvedDeviceID(in: [x32]))
    }

    func testX32M32AndDiGiCoAreSupported() {
        func console(_ id: String?) -> ExternalDeviceConfig {
            var d = ExternalDeviceConfig(name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 10023)
            d.consoleModelIdentifier = id
            return d
        }
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("Behringer_X32")))
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("Midas_M32")))
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("X32")))
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("DiGiCo")))
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("Behringer_Wing")))
        XCTAssertEqual(ConsoleMetersModuleModel.maxChannel(for: console("Behringer_Wing")), 40)
        XCTAssertEqual(ConsoleMetersModuleModel.listedChannelCount(for: console("Behringer_Wing")), 40)
        XCTAssertEqual(ConsoleMetersModuleModel.meterEndpoint(for: console("Behringer_Wing")), .wing(host: "192.0.2.1"))
        XCTAssertTrue(ConsoleMetersModuleModel.readsDynamics(from: console("Behringer_Wing")))
        XCTAssertFalse(ConsoleMetersModuleModel.isSupportedConsole(console("Allen_Heath_dLive")))
        XCTAssertFalse(ConsoleMetersModuleModel.isSupportedConsole(console(nil)))
    }
}

final class DiGiCoMeterTests: XCTestCase {
    /// Two consoles that refuse the meter requests could keep the Mac's shared network queue
    /// spinning, which held up Relay's other connections. It didn't happen every time, so
    /// this tries a few times.
    @MainActor
    func testConsolesThatRefuseMetersDontKeepTheNetworkQueueBusy() async throws {
        for round: UInt16 in 0..<8 {
            let sources = (0..<2).map { // Nothing listens on these ports.
                DiGiCoMeterSource(deviceID: UUID(), host: "127.0.0.1", port: 13 + round * 2 + $0, replyPort: 48_123)
            }
            sources.forEach { $0.start() }
            defer { sources.forEach { $0.stop() } }
            try await Task.sleep(nanoseconds: 300_000_000)
            let load = try await ProcessLoad.calmest()
            XCTAssertLessThan(load, 0.5, "cores in use, at the calmest moment")
            if load >= 0.5 { return }
        }
    }

    private func values(_ pairs: [(Int32, UInt32)]) -> Data {
        DiGiCoMeterOSC.encodeValues(pairs.map { .init(slot: $0.0, valueTag: UInt8(ascii: "i"), valueBits: $0.1) })
    }

    func testMeterAddress() {
        XCTAssertEqual(DiGiCoMeterProtocol.meterAddress(channel: 76), "/Input_Channels/76/Channel_Input/post_meter/left")
    }

    func testRawValueToDBFS() {
        let floor = X32MeterProtocol.floorDB
        // Seen on the Q338: high half 24 (peak), low half 36 (level).
        XCTAssertEqual(DiGiCoMeterProtocol.dbfs(fromRaw: Double(0x0018_0024)), -36)
        XCTAssertEqual(DiGiCoMeterProtocol.dbfs(fromRaw: Double(0x007E_003C)), -60)
        XCTAssertEqual(DiGiCoMeterProtocol.dbfs(fromRaw: Double(0x007E_007E)), floor)
        XCTAssertEqual(DiGiCoMeterProtocol.dbfs(fromRaw: 24), -24)
        XCTAssertEqual(DiGiCoMeterProtocol.dbfs(fromRaw: -1), floor)
        XCTAssertEqual(DiGiCoMeterProtocol.dbfs(fromRaw: .nan), floor)
    }

    func testDirectModeReadsItsSlotsFromTheConsoleOnly() throws {
        let store = DiGiCoMeterStore(host: "192.0.2.2", replyPort: 8010)
        let subs = store.setChannels([3, 76])
        XCTAssertEqual(subs.map(\.slot), [32, 33])
        XCTAssertEqual(subs.map(\.address), [DiGiCoMeterProtocol.meterAddress(channel: 3), DiGiCoMeterProtocol.meterAddress(channel: 76)])
        XCTAssertNil(store.frame)

        let packet = values([(33, 0x0018_0024), (5, 0x0018_0018), (32, 0x007E_007E)])
        store.ingest(packet, remoteHost: "192.0.2.9", localPort: 8010)   // another host
        store.ingest(packet, remoteHost: "192.0.2.2", localPort: 8000)   // another port
        XCTAssertNil(store.frame)

        let t = Date()
        store.ingest(packet, remoteHost: "::ffff:192.0.2.2", localPort: 8010, now: t)
        let frame = try XCTUnwrap(store.frame)
        XCTAssertEqual(frame.receivedAt, t)
        XCTAssertEqual(frame.levelsDB.count, 76)
        XCTAssertEqual(frame.levelsDB[75], -36)
        XCTAssertEqual(frame.levelsDB[2], X32MeterProtocol.floorDB)
        XCTAssertEqual(frame.levelsDB[4], X32MeterProtocol.floorDB)  // slot 5 isn't ours
    }

    func testChangesOnlyKeepLastLevelsAndAnyPacketKeepsItAlive() throws {
        let store = DiGiCoMeterStore(host: "192.0.2.2", replyPort: 8010)
        store.setChannels([1, 2])
        store.ingest(values([(32, 30), (33, 45)]), remoteHost: "192.0.2.2", localPort: 8010)
        store.ingest(values([(33, 51)]), remoteHost: "192.0.2.2", localPort: 8010)
        let later = Date().addingTimeInterval(1)
        // The session-filename heartbeat isn't meter data but proves the console is there.
        store.ingest(DiGiCoMeterOSC.paddedString("/Console/Session/Filename") + DiGiCoMeterOSC.paddedString(",s")
                     + DiGiCoMeterOSC.paddedString("show.ses"), remoteHost: "192.0.2.2", localPort: 8010, now: later)
        let frame = try XCTUnwrap(store.frame)
        XCTAssertEqual(frame.levelsDB, [-30, -51])
        XCTAssertEqual(frame.receivedAt, later)

        // Dropping channel 1 keeps channel 2's level and moves it to the first slot.
        let subs = store.setChannels([2])
        XCTAssertEqual(subs.first?.slot, 32)
        XCTAssertEqual(store.frame?.levelsDB, [X32MeterProtocol.floorDB, -51])
    }

    func testThroughTheRelayValuesComeByAddress() throws {
        let store = DiGiCoMeterStore(host: "192.0.2.2", replyPort: 8010)
        store.setChannels([4])
        store.setReadsRawValues(false)
        // Raw values only mark it alive; the relay may have given slot 32 to the iPad.
        store.ingest(values([(32, 24)]), remoteHost: "192.0.2.2", localPort: 8010)
        XCTAssertEqual(try XCTUnwrap(store.frame).levelsDB, [X32MeterProtocol.floorDB, X32MeterProtocol.floorDB, X32MeterProtocol.floorDB, X32MeterProtocol.floorDB])

        let device = UUID()
        DiGiCoMeterRouter.shared.set(store, for: device)
        defer { DiGiCoMeterRouter.shared.set(nil, for: device) }
        DiGiCoMeterRouter.shared.deliver([DiGiCoMeterProtocol.meterAddress(channel: 4): Double(0x0018_001B),
                                          DiGiCoMeterProtocol.meterAddress(channel: 9): 24], for: device)
        DiGiCoMeterRouter.shared.deliver([DiGiCoMeterProtocol.meterAddress(channel: 4): 3], for: UUID())  // another console
        XCTAssertEqual(store.frame?.levelsDB.last, -27)
    }

    // MARK: Compressor and gate

    private func switchMessage(_ address: String, tag: Character = "f", value: Double) -> Data {
        var data = DiGiCoMeterOSC.paddedString(address) + DiGiCoMeterOSC.paddedString(",\(tag)")
        var bits = (tag == "f" ? Float(value).bitPattern : UInt32(bitPattern: Int32(value))).bigEndian
        data.append(Data(bytes: &bits, count: 4))
        return data
    }

    func testDynamicsRawValues() {
        // Measured on the Q338: GR in 1 dB steps; gate in 3 dB steps with 126 = shut.
        XCTAssertEqual(DiGiCoMeterProtocol.gainReductionDB(fromRaw: Double(0x007E_000C)), 12)
        XCTAssertEqual(DiGiCoMeterProtocol.gainReductionDB(fromRaw: 0), 0)
        XCTAssertEqual(DiGiCoMeterProtocol.gainReductionDB(fromRaw: -1), 0)
        XCTAssertEqual(DiGiCoMeterProtocol.gateAttenuationDB(fromRaw: Double(0x007E_0000)), 0)
        XCTAssertEqual(DiGiCoMeterProtocol.gateAttenuationDB(fromRaw: 21), 21)
        XCTAssertEqual(DiGiCoMeterProtocol.gateAttenuationDB(fromRaw: Double(0x007E_007E)), ConsoleChannelDynamics.gateShut)
        XCTAssertEqual(DiGiCoMeterProtocol.meterAddress(channel: 32, meter: .gainReduction), "/Input_Channels/32/Dynamics/GR_meter_1")
        XCTAssertEqual(DiGiCoMeterProtocol.meterAddress(channel: 32, meter: .gate), "/Input_Channels/32/Dynamics/gate_meter")
    }

    func testSwitchMessagesAndQueries() throws {
        let off = try XCTUnwrap(DiGiCoMeterProtocol.parseSwitch(switchMessage("/Input_Channels/32/Dynamics/comp_in", value: 0)))
        XCTAssertEqual(off.channel, 32)
        XCTAssertEqual(off.section, .compressor)
        XCTAssertFalse(off.isIn)
        let on = try XCTUnwrap(DiGiCoMeterProtocol.parseSwitch(switchMessage("/Input_Channels/7/Dynamics/gate_in", tag: "i", value: 1)))
        XCTAssertEqual(on.channel, 7)
        XCTAssertEqual(on.section, .gate)
        XCTAssertTrue(on.isIn)
        XCTAssertNil(DiGiCoMeterProtocol.parseSwitch(switchMessage("/Input_Channels/7/Dynamics/threshold", value: -30)))
        XCTAssertNil(DiGiCoMeterProtocol.parseSwitch(switchMessage("/Input_Channels/7/Channel_Input/comp_in", value: 1)))
        XCTAssertNil(DiGiCoMeterProtocol.parseSwitch(DiGiCoMeterOSC.paddedString("/Input_Channels/7/Dynamics/comp_in")))

        XCTAssertEqual(DiGiCoMeterProtocol.encodeQuery("/Input_Channels/32/Dynamics/comp_in"),
                       DiGiCoMeterOSC.paddedString("/Input_Channels/32/Dynamics/comp_in/?") + DiGiCoMeterOSC.paddedString(","))
    }

    func testStoreShowsACompressorOrGateOnlyWhileItIsIn() throws {
        let console = "192.0.2.2"
        let store = DiGiCoMeterStore(host: console, replyPort: 8010)
        let subs = store.setChannels([31, 32], dynamics: true)
        // Levels keep the first slots; compressors, then gates, follow.
        XCTAssertEqual(subs.map(\.slot), Array(32...37))
        XCTAssertEqual(subs.map(\.address), [
            DiGiCoMeterProtocol.meterAddress(channel: 31), DiGiCoMeterProtocol.meterAddress(channel: 32),
            DiGiCoMeterProtocol.meterAddress(channel: 31, meter: .gainReduction), DiGiCoMeterProtocol.meterAddress(channel: 32, meter: .gainReduction),
            DiGiCoMeterProtocol.meterAddress(channel: 31, meter: .gate), DiGiCoMeterProtocol.meterAddress(channel: 32, meter: .gate),
        ])
        XCTAssertEqual(store.switchQueries(onlyUnknown: true).count, 4)

        store.ingest(values([(33, 21), (35, 12), (37, 0x007E_007E)]), remoteHost: console, localPort: 8010)
        // Switch states unknown: a frozen meter might be stale, so nothing shows yet.
        XCTAssertEqual(try XCTUnwrap(store.frame).dynamics.last, ConsoleChannelDynamics.none)

        store.ingest(switchMessage("/Input_Channels/32/Dynamics/comp_in", value: 1), remoteHost: console, localPort: 8010)
        store.ingest(switchMessage("/Input_Channels/32/Dynamics/gate_in", value: 1), remoteHost: console, localPort: 8010)
        store.ingest(switchMessage("/Input_Channels/31/Dynamics/comp_in", value: 0), remoteHost: console, localPort: 8010)
        store.ingest(switchMessage("/Input_Channels/5/Dynamics/comp_in", value: 1), remoteHost: console, localPort: 8010)  // not shown
        var frame = try XCTUnwrap(store.frame)
        XCTAssertEqual(frame.levelsDB.last, -21)
        XCTAssertEqual(frame.dynamics.count, 32)
        XCTAssertEqual(frame.dynamics[31], ConsoleChannelDynamics(gainReductionDB: 12, gateAttenuationDB: ConsoleChannelDynamics.gateShut))
        XCTAssertEqual(frame.dynamics[30], ConsoleChannelDynamics.none)
        XCTAssertEqual(store.switchQueries(onlyUnknown: true), [DiGiCoMeterProtocol.switchAddress(channel: 31, section: .gate)])

        // Switched out: its meter freezes on the console, so the frame drops it.
        store.ingest(switchMessage("/Input_Channels/32/Dynamics/comp_in", value: 0), remoteHost: console, localPort: 8010)
        frame = try XCTUnwrap(store.frame)
        XCTAssertNil(frame.dynamics[31].gainReductionDB)
        XCTAssertEqual(frame.dynamics[31].gateAttenuationDB, ConsoleChannelDynamics.gateShut)

        // Through the relay, values come by address.
        store.setReadsRawValues(false)
        store.ingest(switchMessage("/Input_Channels/32/Dynamics/comp_in", value: 1), remoteHost: console, localPort: 8010)
        store.ingestRelayValues([DiGiCoMeterProtocol.meterAddress(channel: 32, meter: .gainReduction): 7])
        XCTAssertEqual(store.frame?.dynamics[31].gainReductionDB, 7)

        // Several messages in one bundle, as the console sometimes sends them.
        store.setReadsRawValues(true)
        var bundle = DiGiCoMeterOSC.paddedString("#bundle") + Data(count: 8)
        for element in [switchMessage("/Input_Channels/32/Dynamics/comp_in", value: 0), values([(37, 0)])] {
            var size = UInt32(element.count).bigEndian
            bundle.append(Data(bytes: &size, count: 4))
            bundle.append(element)
        }
        store.ingest(bundle, remoteHost: console, localPort: 8010)
        XCTAssertNil(store.frame?.dynamics[31].gainReductionDB)
        XCTAssertEqual(store.frame?.dynamics[31].gateAttenuationDB, 0)

        // Dynamics off: level slots only, no dynamics in the frame, nothing to ask.
        XCTAssertEqual(store.setChannels([31, 32]).count, 2)
        XCTAssertEqual(store.frame?.dynamics, [])
        XCTAssertEqual(store.switchQueries(onlyUnknown: false), [])
    }
}

final class WingMeterTests: XCTestCase {

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private func pad(_ s: String) -> [UInt8] {
        var b = Array(s.utf8) + [0]
        while b.count % 4 != 0 { b.append(0) }
        return b
    }

    private func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    }

    /// A meter report as the WING sends it: the report id, then big-endian int16s.
    private func report(_ values: [Int16], id: UInt32 = WingMeterProtocol.reportID) -> Data {
        var bytes = be32(id)
        for v in values { bytes += [UInt8(UInt16(bitPattern: v) >> 8), UInt8(UInt16(bitPattern: v) & 0xff)] }
        return Data(bytes)
    }

    /// A read reply in the `,sfi` / `,sff` form: display string, normalised value, real value.
    private func readReply(_ address: String, int value: Int32) -> Data {
        Data(pad(address) + pad(",sfi") + pad("\(value)") + be32(Float(value).bitPattern) + be32(UInt32(bitPattern: value)))
    }

    private func readReply(_ address: String, float value: Float) -> Data {
        Data(pad(address) + pad(",sff") + pad("\(value)") + be32(Float(0.5).bitPattern) + be32(value.bitPattern))
    }

    func testMessagesMatchTheSpecExamples() {
        // Maillot's examples, as quoted by RTA in Japan: port 14135, report 2 for channel 2, renew.
        XCTAssertEqual(hex(WingMeterProtocol.declarePortMessage(14135)), "dfd3d33737")
        XCTAssertEqual(hex(WingMeterProtocol.requestMessage(reportID: 2, indices: [1])), "dfd3d400000002dca001de")
        XCTAssertEqual(hex(WingMeterProtocol.renewMessage(reportID: 2)), "dfd3d400000002")
        // Relay asks for all 40 channels under its own id.
        let all = [UInt8](WingMeterProtocol.requestMessage())
        XCTAssertEqual(all.count, 2 + 1 + 4 + 2 + 40 + 1)
        XCTAssertEqual(Array(all.suffix(3)), [38, 39, 0xde])
    }

    func testEscaping() {
        XCTAssertEqual(WingMeterProtocol.escaped([0x01, 0xdf, 0xd3]), [0x01, 0xdf, 0xde, 0xd3])
        XCTAssertEqual(WingMeterProtocol.escaped([0xdf, 0x10]), [0xdf, 0x10])
        XCTAssertEqual(WingMeterProtocol.escaped([0x10, 0xdf]), [0x10, 0xdf, 0xde])
        // A UDP port whose high byte is 0xdf.
        XCTAssertEqual(hex(WingMeterProtocol.declarePortMessage(0xdfd5)), "dfd3d3dfded5")
    }

    func testParsesReportsAndConvertsValues() throws {
        let values = try XCTUnwrap(WingMeterProtocol.parseReport(report([-256 * 20, 0, 256])))
        XCTAssertEqual(values, [-5120, 0, 256])
        XCTAssertNil(WingMeterProtocol.parseReport(report([1, 2], id: 2)))
        XCTAssertNil(WingMeterProtocol.parseReport(Data(pad("/ch/1/mute") + pad(",i") + be32(1))))
        XCTAssertEqual(WingMeterProtocol.dbfs(fromRaw: -5120), -20)
        XCTAssertEqual(WingMeterProtocol.dbfs(fromRaw: Int16.min), WingMeterProtocol.floorDB)
        // Unverified scale: 256 = 20 dB of reduction.
        XCTAssertEqual(WingMeterProtocol.reductionDB(fromRaw: 256), 20)
        XCTAssertEqual(WingMeterProtocol.reductionDB(fromRaw: 0), 0)
    }

    func testParsesReadAndEventReplies() {
        XCTAssertEqual(WingMeterProtocol.parseParameterReply(readReply("/ch/3/dyn/on", int: 1)),
                       .switchState(channel: 3, section: .dynamics, isOn: true))
        XCTAssertEqual(WingMeterProtocol.parseParameterReply(readReply("/ch/40/gate/on", int: 0)),
                       .switchState(channel: 40, section: .gate, isOn: false))
        XCTAssertEqual(WingMeterProtocol.parseParameterReply(readReply("/ch/5/gate/range", float: 45)),
                       .gateRange(channel: 5, rangeDB: 45))
        XCTAssertEqual(WingMeterProtocol.parseParameterReply(Data(pad("/ch/2/gate/on") + pad(",i") + be32(1))),
                       .switchState(channel: 2, section: .gate, isOn: true))
        XCTAssertNil(WingMeterProtocol.parseParameterReply(readReply("/ch/41/dyn/on", int: 1)))
        XCTAssertNil(WingMeterProtocol.parseParameterReply(readReply("/ch/3/mute", int: 1)))
        XCTAssertEqual([UInt8](WingMeterProtocol.queryMessage("/ch/3/dyn/on")), pad("/ch/3/dyn/on") + pad(","))
    }

    @MainActor
    func testSourceBuildsLevelsAndDynamics() throws {
        let source = WingMeterSource(host: "192.0.2.20")
        // 40 channels x 8 values: in L, in R, out L, out R, gate key, gate gain, dyn key, dyn gain.
        var values = [Int16](repeating: Int16.min, count: 40 * 8)
        values[0] = -256 * 18          // ch 1 in L: -18 dBFS
        values[1] = -256 * 30          // ch 1 in R
        values[8 + 1] = -256 * 6       // ch 2 in R: -6 dBFS
        values[8 + 5] = 64             // ch 2 gate gain: 5 dB down
        values[8 + 7] = 128            // ch 2 dyn gain: 10 dB of reduction
        values[16 + 5] = 600           // ch 3 gate gain: 46.9 dB, past a 40 dB range
        let packet = report(values)

        source.ingest(packet)
        var frame = try XCTUnwrap(source.latestFrame)
        XCTAssertEqual(frame.levelsDB.count, 40)
        XCTAssertEqual(frame.levelsDB[0], -18)
        XCTAssertEqual(frame.levelsDB[1], -6)
        XCTAssertEqual(frame.levelsDB[2], WingMeterProtocol.floorDB)
        XCTAssertEqual(frame.dynamics, [])

        source.setReadsDynamics(true)
        source.ingest(readReply("/ch/2/dyn/on", int: 1))
        source.ingest(readReply("/ch/2/gate/on", int: 1))
        source.ingest(readReply("/ch/3/gate/on", int: 1))
        source.ingest(readReply("/ch/3/gate/range", float: 40))
        source.ingest(packet)
        frame = try XCTUnwrap(source.latestFrame)
        XCTAssertEqual(try XCTUnwrap(frame.dynamics[1].gainReductionDB), 10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(frame.dynamics[1].gateAttenuationDB), 5, accuracy: 0.001)
        XCTAssertEqual(frame.dynamics[2].gateAttenuationDB, ConsoleChannelDynamics.gateShut)
        XCTAssertEqual(frame.dynamics[0], .none)

        source.ingest(readReply("/ch/2/dyn/on", int: 0))
        source.ingest(packet)
        XCTAssertNil(try XCTUnwrap(source.latestFrame).dynamics[1].gainReductionDB)
    }
}
