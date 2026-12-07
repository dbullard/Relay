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
}

final class ConsoleMeterHubTests: XCTestCase {
    func testOneSourcePerConsole() {
        let consoleA = UUID(), consoleB = UUID()
        let wanted = ConsoleMeterHub.wantedSources(consumers: [
            UUID(): .init(deviceID: consoleA, host: "192.0.2.10"),
            UUID(): .init(deviceID: consoleA, host: "192.0.2.10"),
            UUID(): .init(deviceID: consoleB, host: "192.0.2.11"),
        ])
        XCTAssertEqual(wanted, [consoleA: "192.0.2.10", consoleB: "192.0.2.11"])
        XCTAssertEqual(ConsoleMeterHub.wantedSources(consumers: [:]), [:])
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
        XCTAssertEqual(model.channels, 1...16)
        XCTAssertTrue(model.showChannelNames)
    }

    func testClampsChannelRange() {
        XCTAssertEqual(ConsoleMetersModuleModel(firstChannel: 30, channelCount: 16).channels, 30...32)
        XCTAssertEqual(ConsoleMetersModuleModel(firstChannel: 0, channelCount: 0).channels, 1...1)
        XCTAssertEqual(ConsoleMetersModuleModel(firstChannel: 99, channelCount: 4).channels, 32...32)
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
        XCTAssertEqual(ConsoleMetersModuleModel().resolvedDeviceID(in: [x32, digico]), x32.id)
        XCTAssertNil(ConsoleMetersModuleModel().resolvedDeviceID(in: [x32, m32]))
        XCTAssertEqual(ConsoleMetersModuleModel(deviceID: m32.id).resolvedDeviceID(in: [x32, m32]), m32.id)
        // A picked console that was removed doesn't fall back to another one.
        XCTAssertNil(ConsoleMetersModuleModel(deviceID: m32.id).resolvedDeviceID(in: [x32]))
    }

    func testOnlyX32AndM32AreSupported() {
        func console(_ id: String?) -> ExternalDeviceConfig {
            var d = ExternalDeviceConfig(name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 10023)
            d.consoleModelIdentifier = id
            return d
        }
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("Behringer_X32")))
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("Midas_M32")))
        XCTAssertTrue(ConsoleMetersModuleModel.isSupportedConsole(console("X32")))
        XCTAssertFalse(ConsoleMetersModuleModel.isSupportedConsole(console("DiGiCo")))
        XCTAssertFalse(ConsoleMetersModuleModel.isSupportedConsole(console(nil)))
    }
}
