//
//  ConsoleBatteryNamesTests.swift
//  RelayTests
//
//  Shure battery levels in console channel names (ConsoleBatteryNames.swift): name
//  composition and per-console limits, suffix stripping on read-back, step throttling,
//  restoring base names, and matching Shure channels to inputs by name. Nothing here
//  touches the app's device store or the network.
//

import XCTest
@testable import Relay

@MainActor
final class ConsoleBatteryNameFormatTests: XCTestCase {

    // MARK: Composition and truncation

    func testComposeAddsPercentAfterTheName() {
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Wes", level: .percent(80), maxLength: 12), "Wes 80%")
    }

    func testComposeShowsBarsForAAPacks() {
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Wes", level: .bars(3), maxLength: 12), "Wes 3/5")
    }

    func testComposeWithNoLevelIsTheBaseName() {
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Wes", level: .none, maxLength: 12), "Wes")
    }

    func testComposeCutsTheBaseNeverTheSuffix() {
        // X32/M32 and DiGiCo: 12.
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Pastor Michael", level: .percent(80), maxLength: 12), "Pastor M 80%")
        // Avantis, DM7, RIVAGE: 8.
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Pastor Michael", level: .percent(80), maxLength: 8), "Past 80%")
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Pastor Michael", level: .percent(100), maxLength: 8), "Pas 100%")
        // dLive, WING: 16.
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Pastor Michael", level: .percent(80), maxLength: 16), "Pastor Micha 80%")
    }

    func testComposeDropsASpaceLeftAtTheCut() {
        // "Pastor M" cut at 7 would end in a space.
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Pastor Mike", level: .percent(80), maxLength: 11), "Pastor 80%")
    }

    func testComposeFitsEveryConsoleLimit() {
        for model in AudioConsoleModel.allCases {
            guard let limit = model.batteryNameLimit else { continue }
            let name = ConsoleBatteryNameFormat.compose(base: "Worship Leader Vocal", level: .percent(100), maxLength: limit)
            XCTAssertLessThanOrEqual(name.utf8.count, limit, "\(model)")
            XCTAssertTrue(name.hasSuffix(" 100%"), "\(model): \(name)")
        }
    }

    func testComposeNeverStacksSuffixes() {
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Wes 80%", level: .percent(70), maxLength: 12), "Wes 70%")
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Wes 3/5", level: .percent(70), maxLength: 12), "Wes 70%")
    }

    func testComposeCountsUTF8Bytes() {
        // "ë" is two bytes, so "Zoë Alto" doesn't fit in 8 with a suffix.
        let name = ConsoleBatteryNameFormat.compose(base: "Zoë Alto", level: .percent(80), maxLength: 8)
        XCTAssertLessThanOrEqual(name.utf8.count, 8)
        XCTAssertEqual(name, "Zoë 80%")
    }

    func testComposeWithNoRoomForTheBaseSendsJustTheLevel() {
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "Wes", level: .percent(100), maxLength: 5), "100%")
        XCTAssertEqual(ConsoleBatteryNameFormat.compose(base: "", level: .percent(80), maxLength: 12), "80%")
    }

    // MARK: Console limits

    func testConsoleNameLimits() {
        XCTAssertEqual(AudioConsoleModel.digico.batteryNameLimit, 12)
        XCTAssertEqual(AudioConsoleModel.behringerX32.batteryNameLimit, 12)
        XCTAssertEqual(AudioConsoleModel.midasM32.batteryNameLimit, 12)
        XCTAssertEqual(AudioConsoleModel.allenHeathDlive.batteryNameLimit, 16)
        XCTAssertEqual(AudioConsoleModel.allenHeathAvantis.batteryNameLimit, 8)
        XCTAssertEqual(AudioConsoleModel.yamahaDm7.batteryNameLimit, 8)
        XCTAssertEqual(AudioConsoleModel.yamahaRivage.batteryNameLimit, 8)
        XCTAssertEqual(AudioConsoleModel.behringerWing.batteryNameLimit, 16)
    }

    func testConsolesThatCantRenameHaveNoBatteryNames() {
        for model in [AudioConsoleModel.allenHeathSq, .allenHeathQu, .yamahaClQl, .avidVenueS6L] {
            XCTAssertNil(model.batteryNameLimit, "\(model)")
            XCTAssertEqual(model.capabilities.channelNameChange, .unsupported, "\(model)")
        }
    }

    func testEveryConsoleThatRenamesHasALimit() {
        for model in AudioConsoleModel.allCases where model.capabilities.channelNameChange == .supported {
            XCTAssertNotNil(model.batteryNameLimit, "\(model)")
        }
    }

    func testNameLengthOverride() {
        var device = ExternalDeviceConfig(name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 9000)
        device.consoleModelIdentifier = AudioConsoleModel.digico.rawValue
        XCTAssertEqual(device.batteryNameLength, 12)
        device.batteryNames = ConsoleBatteryNameSettings(nameLengthOverride: 8)
        XCTAssertEqual(device.batteryNameLength, 8)
        device.consoleModelIdentifier = AudioConsoleModel.allenHeathSq.rawValue
        XCTAssertNil(device.batteryNameLength)
        XCTAssertFalse(device.supportsBatteryNames)
    }

    // MARK: Stripping

    func testStripRemovesRelaysSuffix() {
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Wes 80%"), "Wes")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Wes 100%"), "Wes")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Wes 0%"), "Wes")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Wes 3/5"), "Wes")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Pastor M 80%"), "Pastor M")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("80%"), "")
    }

    func testStripLeavesOrdinaryNamesAlone() {
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Wes"), "Wes")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Kick 2"), "Kick 2")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Mix 150%"), "Mix 150%")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Gtr 6/5"), "Gtr 6/5")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip("Vox80%"), "Vox80%")
        XCTAssertEqual(ConsoleBatteryNameFormat.strip(""), "")
    }

    func testLevelInName() {
        XCTAssertEqual(ConsoleBatteryNameFormat.level(inName: "Wes 80%"), .percent(80))
        XCTAssertEqual(ConsoleBatteryNameFormat.level(inName: "Wes 2/5"), .bars(2))
        XCTAssertNil(ConsoleBatteryNameFormat.level(inName: "Wes"))
    }

    private func mapping(base: String, sent: String?) -> ConsoleBatteryNameMapping {
        ConsoleBatteryNameMapping(consoleChannel: 1, shureDeviceID: UUID(), shureChannel: 1, baseName: base, lastSentName: sent)
    }

    func testReadBackOfRelaysOwnNameIsTheBase() {
        let result = ConsoleBatteryNameFormat.cleanReadName("Wes 80%", mapping: mapping(base: "Wes", sent: "Wes 80%"))
        XCTAssertEqual(result.name, "Wes")
        XCTAssertNil(result.adoptedBase)
    }

    func testReadBackOfANameTheConsoleCutShortIsTheBase() {
        // Sent "Pastor Mike 80%" to a console that keeps 13 characters.
        let result = ConsoleBatteryNameFormat.cleanReadName("Pastor Mike 8", mapping: mapping(base: "Pastor Mike", sent: "Pastor Mike 80%"))
        XCTAssertEqual(result.name, "Pastor Mike")
        XCTAssertNil(result.adoptedBase)
    }

    func testReadBackOfAnOlderLevelIsTheBase() {
        // Another computer (or a crash) left an older level on the console.
        let result = ConsoleBatteryNameFormat.cleanReadName("Wes 70%", mapping: mapping(base: "Wes", sent: "Wes 80%"))
        XCTAssertEqual(result.name, "Wes")
        XCTAssertNil(result.adoptedBase)
    }

    func testReadBackOfANewNameAdoptsItAsTheBase() {
        let renamed = ConsoleBatteryNameFormat.cleanReadName("Bob", mapping: mapping(base: "Wes", sent: "Wes 80%"))
        XCTAssertEqual(renamed.name, "Bob")
        XCTAssertEqual(renamed.adoptedBase, "Bob")
        let renamedWithSuffix = ConsoleBatteryNameFormat.cleanReadName("Bob 80%", mapping: mapping(base: "Wes", sent: "Wes 80%"))
        XCTAssertEqual(renamedWithSuffix.adoptedBase, "Bob")
    }

    // MARK: Readings

    func testReadingLevels() {
        XCTAssertEqual(ConsoleBatteryReading(receiverConnected: true, transmitterOn: true, percent: 83).level, .percent(83))
        // AA packs: bars × 20%.
        XCTAssertEqual(ConsoleBatteryReading(receiverConnected: true, transmitterOn: true, percent: 60, isApproximate: true).level, .bars(3))
        XCTAssertEqual(ConsoleBatteryReading(receiverConnected: true, transmitterOn: false, percent: 83).level, .none)
        XCTAssertEqual(ConsoleBatteryReading(receiverConnected: false, transmitterOn: true, percent: 83).level, .none)
        XCTAssertEqual(ConsoleBatteryReading(receiverConnected: true, transmitterOn: true, percent: nil).level, .none)
        XCTAssertEqual(ConsoleBatteryReading(receiverConnected: true, transmitterOn: nil, percent: 50).level, .percent(50))
    }

    // MARK: Saved settings

    func testSettingsRoundTripWithTheDevice() throws {
        var device = ExternalDeviceConfig(name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 9000)
        device.consoleModelIdentifier = AudioConsoleModel.digico.rawValue
        let shure = UUID()
        device.batteryNames = ConsoleBatteryNameSettings(
            isEnabled: true, stepPercent: 20, minimumInterval: 30, nameLengthOverride: 10,
            mappings: [ConsoleBatteryNameMapping(consoleChannel: 4, shureDeviceID: shure, shureChannel: 2, baseName: "Wes", lastSentName: "Wes 80%")]
        )
        let decoded = try JSONDecoder().decode(ExternalDeviceConfig.self, from: JSONEncoder().encode(device))
        XCTAssertEqual(decoded.batteryNames, device.batteryNames)
    }

    func testOldDevicesDecodeWithTheFeatureOff() throws {
        let json = #"{"name":"Desk","kind":"audioConsole","host":"192.0.2.1","port":9000}"#
        let decoded = try JSONDecoder().decode(ExternalDeviceConfig.self, from: Data(json.utf8))
        XCTAssertNil(decoded.batteryNames)
        XCTAssertFalse(ConsoleBatteryNameSettings().isEnabled)
    }
}

@MainActor
final class ConsoleBatteryNamePlannerTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let shureID = UUID()

    // MARK: Throttling

    func testSmallChangesWaitForTheStep() {
        XCTAssertFalse(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(75), shown: .percent(80), lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
        XCTAssertFalse(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(71), shown: .percent(80), lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
        XCTAssertTrue(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(70), shown: .percent(80), lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
        XCTAssertTrue(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(77), shown: .percent(80), lastSentAt: nil, now: start, step: 3, minimumInterval: 20))
    }

    func testAFreshPackIsShownAtOnce() {
        XCTAssertTrue(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(100), shown: .percent(30), lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
    }

    func testMinimumIntervalHoldsEveryChange() {
        let sentAt = start
        let soon = start.addingTimeInterval(19)
        let later = start.addingTimeInterval(20)
        XCTAssertFalse(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(50), shown: .percent(80), lastSentAt: sentAt, now: soon, step: 10, minimumInterval: 20))
        XCTAssertFalse(ConsoleBatteryNamePlanner.shouldSend(desired: .none, shown: .percent(80), lastSentAt: sentAt, now: soon, step: 10, minimumInterval: 20))
        XCTAssertTrue(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(50), shown: .percent(80), lastSentAt: sentAt, now: later, step: 10, minimumInterval: 20))
    }

    func testPackOffAndOnAlwaysCount() {
        XCTAssertTrue(ConsoleBatteryNamePlanner.shouldSend(desired: .none, shown: .percent(80), lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
        XCTAssertTrue(ConsoleBatteryNamePlanner.shouldSend(desired: .percent(80), shown: .none, lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
        XCTAssertTrue(ConsoleBatteryNamePlanner.shouldSend(desired: .bars(2), shown: .bars(3), lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
        XCTAssertFalse(ConsoleBatteryNamePlanner.shouldSend(desired: .none, shown: .none, lastSentAt: nil, now: start, step: 10, minimumInterval: 20))
    }

    // MARK: Plans over time

    private func settings(_ mappings: [ConsoleBatteryNameMapping]) -> ConsoleBatteryNameSettings {
        ConsoleBatteryNameSettings(isEnabled: true, stepPercent: 10, minimumInterval: 20, mappings: mappings)
    }

    private func on(_ percent: Int) -> ConsoleBatteryReading {
        ConsoleBatteryReading(receiverConnected: true, transmitterOn: true, percent: percent)
    }

    func testRenamesOnlyWhenTheLevelMovesAStep() {
        var mapping = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes")
        var states: [UUID: ConsoleBatteryChannelState] = [:]

        func run(_ reading: ConsoleBatteryReading, at seconds: TimeInterval) -> [ConsoleBatteryRename] {
            let renames = ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                                         readings: [mapping.id: reading], states: &states,
                                                         now: start.addingTimeInterval(seconds))
            // What the service saves after a successful send.
            for rename in renames { mapping.lastSentName = rename.level == .none ? nil : rename.name }
            return renames
        }

        XCTAssertEqual(run(on(83), at: 0).map(\.name), ["Wes 83%"])
        XCTAssertEqual(run(on(80), at: 30), [])          // 3% isn't a step
        XCTAssertEqual(run(on(73), at: 60).map(\.name), ["Wes 73%"])
        XCTAssertEqual(run(on(60), at: 65), [])          // a step, but too soon
        XCTAssertEqual(run(on(60), at: 81).map(\.name), ["Wes 60%"])
        // Pack switched off: the plain name, never a stale percentage.
        let off = ConsoleBatteryReading(receiverConnected: true, transmitterOn: false, percent: nil)
        XCTAssertEqual(run(off, at: 120).map(\.name), ["Wes"])
        XCTAssertNil(mapping.lastSentName)
        XCTAssertEqual(run(off, at: 200), [])
        // Back on with a fresh pack.
        XCTAssertEqual(run(on(100), at: 240).map(\.name), ["Wes 100%"])
    }

    func testFirstPassPutsTheConsoleInStepAfterARestart() {
        // Relay quit (or crashed) while the console showed "Wes 80%".
        let mapping = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 1,
                                                baseName: "Wes", lastSentName: "Wes 80%")
        var states: [UUID: ConsoleBatteryChannelState] = [:]
        let renames = ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                                     readings: [mapping.id: on(78)], states: &states, now: start)
        XCTAssertEqual(renames.map(\.name), ["Wes 78%"])
    }

    func testFirstPassWaitsForTheReceiverJustAfterStart() {
        let mapping = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 1,
                                                baseName: "Wes", lastSentName: "Wes 80%")
        var states: [UUID: ConsoleBatteryChannelState] = [:]
        let notYet = ConsoleBatteryReading(receiverConnected: false, transmitterOn: nil, percent: nil)
        XCTAssertEqual(ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                                      readings: [mapping.id: notYet], states: &states,
                                                      now: start, waitForReadings: true), [])
        // After the grace, an unreachable receiver puts the plain name back.
        XCTAssertEqual(ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                                      readings: [mapping.id: notYet], states: &states,
                                                      now: start.addingTimeInterval(16)).map(\.name), ["Wes"])
    }

    func testNothingIsSentForAnInputThatNeverChanged() {
        let mapping = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes")
        var states: [UUID: ConsoleBatteryChannelState] = [:]
        let off = ConsoleBatteryReading(receiverConnected: true, transmitterOn: false, percent: nil)
        XCTAssertEqual(ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                                      readings: [mapping.id: off], states: &states, now: start), [])
    }

    func testAnInputWithNoKnownNameIsLeftAlone() {
        let mapping = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 1, baseName: "")
        var states: [UUID: ConsoleBatteryChannelState] = [:]
        XCTAssertEqual(ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                                      readings: [mapping.id: on(80)], states: &states, now: start), [])
    }

    func testANewBaseNameIsSentAtOnce() {
        var mapping = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes")
        var states: [UUID: ConsoleBatteryChannelState] = [:]
        _ = ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                           readings: [mapping.id: on(80)], states: &states, now: start)
        mapping.lastSentName = "Wes 80%"
        // Renamed on the console and adopted from the read-back.
        mapping.baseName = "Bob"
        mapping.lastSentName = "Bob"
        let renames = ConsoleBatteryNamePlanner.plan(settings: settings([mapping]), maxLength: 12,
                                                     readings: [mapping.id: on(79)], states: &states,
                                                     now: start.addingTimeInterval(4))
        XCTAssertEqual(renames.map(\.name), ["Bob 79%"])
    }

    func testTwoRowsForOneInputUseTheFirst() {
        let first = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes")
        let second = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 2, baseName: "Wes")
        var states: [UUID: ConsoleBatteryChannelState] = [:]
        let renames = ConsoleBatteryNamePlanner.plan(settings: settings([first, second]), maxLength: 12,
                                                     readings: [first.id: on(80), second.id: on(40)], states: &states, now: start)
        XCTAssertEqual(renames.map(\.name), ["Wes 80%"])
    }

    // MARK: Restoring

    func testTurningOffRestoresEveryRenamedInput() {
        let shown = ConsoleBatteryNameMapping(consoleChannel: 1, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes", lastSentName: "Wes 80%")
        let plain = ConsoleBatteryNameMapping(consoleChannel: 2, shureDeviceID: shureID, shureChannel: 2, baseName: "Amy")
        let old = settings([shown, plain])
        var new = old
        new.isEnabled = false
        let restores = ConsoleBatteryNamePlanner.restoresForChange(from: old, to: new, maxLength: 12)
        XCTAssertEqual(restores.map(\.consoleChannel), [1])
        XCTAssertEqual(restores.map(\.name), ["Wes"])
    }

    func testRemovingOrMovingAMappingRestoresItsOldInput() {
        let wes = ConsoleBatteryNameMapping(consoleChannel: 1, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes", lastSentName: "Wes 80%")
        let amy = ConsoleBatteryNameMapping(consoleChannel: 2, shureDeviceID: shureID, shureChannel: 2, baseName: "Amy", lastSentName: "Amy 3/5")
        let old = settings([wes, amy])

        let removed = ConsoleBatteryNamePlanner.restoresForChange(from: old, to: settings([amy]), maxLength: 12)
        XCTAssertEqual(removed.map(\.name), ["Wes"])

        var moved = amy
        moved.consoleChannel = 7
        moved.lastSentName = nil
        let restores = ConsoleBatteryNamePlanner.restoresForChange(from: old, to: settings([wes, moved]), maxLength: 12)
        XCTAssertEqual(restores.map(\.consoleChannel), [2])
        XCTAssertEqual(restores.map(\.name), ["Amy"])
    }

    func testNoRestoreWhenNothingChanged() {
        let wes = ConsoleBatteryNameMapping(consoleChannel: 1, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes", lastSentName: "Wes 80%")
        XCTAssertEqual(ConsoleBatteryNamePlanner.restoresForChange(from: settings([wes]), to: settings([wes]), maxLength: 12), [])
        XCTAssertEqual(ConsoleBatteryNamePlanner.restoresForChange(from: nil, to: settings([wes]), maxLength: 12), [])
    }
}

@MainActor
final class ConsoleBatteryNameServiceTests: XCTestCase {
    /// An in-memory device list standing in for the app's store.
    private final class Devices {
        var list: [ExternalDeviceConfig]
        init(_ list: [ExternalDeviceConfig]) { self.list = list }
        var access: ConsoleBatteryDeviceAccess {
            ConsoleBatteryDeviceAccess(
                allDevices: { [unowned self] in self.list },
                update: { [unowned self] id, mutate in
                    guard let index = self.list.firstIndex(where: { $0.id == id }) else { return }
                    mutate(&self.list[index])
                }
            )
        }
    }

    private let consoleID = UUID()
    private let shureID = UUID()
    private var sent: [String] = []
    private var gateHold: String?
    private var reading = ConsoleBatteryReading(receiverConnected: true, transmitterOn: true, percent: 80)
    private var consoleNames: [Int: String] = [:]
    private var shureChannels: [ConsoleBatteryAutoMapper.ShureChannel] = []
    private var announced: [String] = []
    private var shureRefreshes = 0

    private func makeDevices(enabled: Bool = true, lastSent: String? = nil) -> Devices {
        var console = ExternalDeviceConfig(id: consoleID, name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 9000)
        console.consoleModelIdentifier = AudioConsoleModel.digico.rawValue
        console.batteryNames = ConsoleBatteryNameSettings(isEnabled: enabled, mappings: [
            ConsoleBatteryNameMapping(consoleChannel: 3, shureDeviceID: shureID, shureChannel: 1, baseName: "Wes", lastSentName: lastSent)
        ])
        let shure = ExternalDeviceConfig(id: shureID, name: "AD4Q", kind: .shureWireless, host: "192.0.2.2", port: 2202)
        return Devices([console, shure])
    }

    private func makeService(_ devices: Devices, computer: String = "A") -> ConsoleBatteryNameService {
        ConsoleBatteryNameService(
            devicesStore: devices.access,
            send: { [unowned self] command in
                if case let .setChannelName(_, channel, name) = command { self.sent.append("\(channel)=\(name)") }
                return ConsoleExecutionResult()
            },
            readShure: { [unowned self] _, _ in self.reading },
            gate: { [unowned self] in self.gateHold },
            shureChannels: { [unowned self] _ in self.shureChannels },
            refreshShureNames: { [unowned self] _ in self.shureRefreshes += 1 },
            announce: { [unowned self] title, _ in self.announced.append(title) },
            localComputerID: { computer }
        )
    }

    /// The console's names, as if Relay read them back from it just now.
    private func readConsole(_ service: ConsoleBatteryNameService) {
        _ = service.cleanReadNames(deviceID: consoleID, names: consoleNames)
    }

    private func shure(_ channel: Int, _ name: String) -> ConsoleBatteryAutoMapper.ShureChannel {
        ConsoleBatteryAutoMapper.ShureChannel(deviceID: shureID, channel: channel, name: name)
    }

    private func mappings(_ devices: Devices) -> [ConsoleBatteryNameMapping] {
        devices.list.first { $0.id == consoleID }?.batteryNames?.mappings ?? []
    }

    private func mapping(_ devices: Devices) -> ConsoleBatteryNameMapping? {
        devices.list.first { $0.id == consoleID }?.batteryNames?.mappings.first
    }

    func testRenamesAndSavesWhatTheConsoleShows() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(sent, ["3=Wes 80%"])
        XCTAssertEqual(mapping(devices)?.lastSentName, "Wes 80%")
    }

    func testARequestedTickRenamesWithoutWaitingForTheTimer() async throws {
        let devices = makeDevices()
        let service = makeService(devices)
        service.requestTick(after: 0)
        // Several requests in a row run one tick, not one each.
        service.requestTick(after: 0.05)
        service.requestTick(after: 0.05)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(sent, ["3=Wes 80%"])
    }

    func testOnlyPairChangesCountAsSettingsChanges() {
        var devices = makeDevices().list
        let before = ConsoleBatteryNameService.settingsFingerprint(devices)
        // What Relay saves after a rename doesn't need another tick.
        devices[0].batteryNames?.mappings[0].lastSentName = "Wes 80%"
        XCTAssertEqual(ConsoleBatteryNameService.settingsFingerprint(devices), before)
        devices[0].batteryNames?.mappings[0].shureChannel = 2
        XCTAssertNotEqual(ConsoleBatteryNameService.settingsFingerprint(devices), before)
    }

    func testTurningTheFeatureOffRestoresTheBaseName() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        devices.list[0].batteryNames?.isEnabled = false
        await service.tick(now: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(sent, ["3=Wes 80%", "3=Wes"])
        XCTAssertNil(mapping(devices)?.lastSentName)
    }

    func testRemovingTheMappingRestoresTheBaseName() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        devices.list[0].batteryNames?.mappings.removeAll()
        await service.tick(now: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(sent, ["3=Wes 80%", "3=Wes"])
    }

    func testLeavingLiveModeRestoresTheBaseName() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        gateHold = ConsoleBatteryNameService.liveModeHold
        await service.tick(now: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(sent, ["3=Wes 80%", "3=Wes"])
        XCTAssertEqual(service.holdReasonByDevice[consoleID], ConsoleBatteryNameService.liveModeHold)
        // Nothing more while held.
        await service.tick(now: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(sent.count, 2)
    }

    func testAnotherComputerTakingOverLeavesTheNames() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        gateHold = "Automations run on FOH Mac"
        await service.tick(now: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(sent, ["3=Wes 80%"])
    }

    func testNothingIsSentOutsideLiveMode() async {
        gateHold = ConsoleBatteryNameService.liveModeHold
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(sent, [])
    }

    func testNothingIsSentWhileTheFeatureIsOff() async {
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(sent, [])
    }

    func testRestoreAllPutsBackEveryRenamedInput() async {
        let devices = makeDevices(lastSent: "Wes 80%")
        let service = makeService(devices)
        await service.restoreAll()
        XCTAssertEqual(sent, ["3=Wes"])
        XCTAssertNil(mapping(devices)?.lastSentName)
    }

    func testReadBackStripsTheSuffixAndAdoptsANewBase() {
        let devices = makeDevices(lastSent: "Wes 80%")
        let service = makeService(devices)
        let cleaned = service.cleanReadNames(deviceID: consoleID, names: [1: "Kick", 3: "Wes 80%"])
        XCTAssertEqual(cleaned, [1: "Kick", 3: "Wes"])
        XCTAssertEqual(mapping(devices)?.baseName, "Wes")

        let renamed = service.cleanReadNames(deviceID: consoleID, names: [3: "Bob"])
        XCTAssertEqual(renamed, [3: "Bob"])
        XCTAssertEqual(mapping(devices)?.baseName, "Bob")
        XCTAssertEqual(mapping(devices)?.lastSentName, nil)
    }

    func testAdoptedBaseIsSentWithTheSuffix() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        _ = service.cleanReadNames(deviceID: consoleID, names: [3: "Bob"])
        await service.tick(now: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(sent, ["3=Wes 80%", "3=Bob 80%"])
    }

    // MARK: Renames from elsewhere (Planning Center, Send All)

    func testOutsideRenameBecomesTheBaseAndKeepsTheLevel() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        let outgoing = service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "John")
        XCTAssertEqual(outgoing, "John 80%")
        XCTAssertEqual(mapping(devices)?.baseName, "John")
        XCTAssertEqual(mapping(devices)?.lastSentName, "John 80%")
    }

    func testBatteryChangeAfterAnOutsideRenameKeepsTheNewName() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        _ = service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "John")
        // Same level: nothing to send, and never the old name.
        await service.tick(now: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(sent, ["3=Wes 80%"])
        reading = ConsoleBatteryReading(receiverConnected: true, transmitterOn: true, percent: 70)
        await service.tick(now: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(sent, ["3=Wes 80%", "3=John 70%"])
    }

    func testOutsideRenameUsesTheCurrentLevel() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        // Dropped less than the step since the last rename: the outside rename still shows it.
        reading = ConsoleBatteryReading(receiverConnected: true, transmitterOn: true, percent: 75)
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "John"), "John 75%")
    }

    func testOutsideRenameWithASuffixKeepsOnlyTheName() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "John 50%"), "John 80%")
        XCTAssertEqual(mapping(devices)?.baseName, "John")
    }

    func testOutsideRenameIsTruncatedToTheLimit() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "Pastor Michael"), "Pastor M 80%")
        XCTAssertEqual(mapping(devices)?.baseName, "Pastor Michael")
    }

    func testOutsideRenameOutsideLiveModeOnlyUpdatesTheBase() async {
        gateHold = ConsoleBatteryNameService.liveModeHold
        let devices = makeDevices()
        let service = makeService(devices)
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "John"), "John")
        XCTAssertEqual(mapping(devices)?.baseName, "John")
        XCTAssertNil(mapping(devices)?.lastSentName)
        // Live mode on: the new name gets the level.
        gateHold = nil
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(sent, ["3=John 80%"])
    }

    func testOutsideRenameWhileTheFeatureIsOffOnlyUpdatesTheBase() async {
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "John"), "John")
        XCTAssertEqual(mapping(devices)?.baseName, "John")
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(sent, [])
    }

    func testOutsideRenameOfAnUnmappedInputIsUnchanged() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 4, name: "Amy"), "Amy")
        XCTAssertEqual(service.nameForOutsideRename(deviceID: UUID(), channel: 3, name: "Amy"), "Amy")
        XCTAssertEqual(mapping(devices)?.baseName, "Wes")
    }

    func testOutsideRenameWithAPackOffSendsThePlainName() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        reading = ConsoleBatteryReading(receiverConnected: true, transmitterOn: false, percent: nil)
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: "John"), "John")
        XCTAssertNil(mapping(devices)?.lastSentName)
    }

    func testEmptyOutsideRenameIsLeftAlone() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(service.nameForOutsideRename(deviceID: consoleID, channel: 3, name: ""), "")
        XCTAssertEqual(mapping(devices)?.baseName, "Wes")
    }

    // MARK: Linking by name

    func testLinksInputsWithMatchingNamesAndRenamesThem() async {
        consoleNames = [1: "Kick", 5: "Amy"]
        shureChannels = [shure(1, "WES"), shure(2, "AMY")]
        let devices = makeDevices()
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        let amy = mappings(devices).first { $0.consoleChannel == 5 }
        XCTAssertEqual(amy?.shureChannel, 2)
        XCTAssertEqual(amy?.baseName, "Amy")
        XCTAssertEqual(amy?.linkedByName, true)
        XCTAssertEqual(mappings(devices).count, 2)
        XCTAssertEqual(Set(sent), ["3=Wes 80%", "5=Amy 80%"])
        // The feature was already on: nothing to announce.
        XCTAssertEqual(announced, [])
    }

    func testLinksByPlanningCenterNamesOnConsolesRelayCantRead() async {
        shureChannels = [shure(1, "Wes"), shure(2, "John Roller")]
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        // Planning Center sends "John" to input 5; the receiver has his full name.
        _ = service.nameForOutsideRename(deviceID: consoleID, channel: 5, name: "John")
        await service.tick(now: Date(timeIntervalSince1970: 102))
        let john = mappings(devices).first { $0.consoleChannel == 5 }
        XCTAssertEqual(john?.shureChannel, 2)
        XCTAssertEqual(john?.baseName, "John")
        XCTAssertTrue(sent.contains("5=John 80%"))
    }

    func testAnnouncesNewLinksOnceWhileTheFeatureIsOff() async {
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy")]
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(announced, ["Mics linked to Desk"])
        XCTAssertEqual(sent, [])
        XCTAssertEqual(devices.list[0].batteryNames?.shouldOfferToTurnOn, true)

        consoleNames = [5: "Amy", 6: "Bob"]
        shureChannels = [shure(2, "Amy"), shure(3, "Bob")]
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 120))
        XCTAssertEqual(mappings(devices).count, 3)
        XCTAssertEqual(announced.count, 1)
    }

    func testNoAnnouncementAfterNotNow() async {
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy")]
        let devices = makeDevices(enabled: false)
        devices.list[0].batteryNames?.offerDismissed = true
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(mappings(devices).count, 2)
        XCTAssertEqual(announced, [])
        XCTAssertEqual(devices.list[0].batteryNames?.shouldOfferToTurnOn, false)
    }

    func testLinksOnAConsoleWithNoSettingsYetLeavesTheFeatureOff() async {
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy")]
        let devices = makeDevices()
        devices.list[0].batteryNames = nil
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(devices.list[0].batteryNames?.isEnabled, false)
        XCTAssertEqual(mappings(devices).map(\.consoleChannel), [5])
        XCTAssertEqual(announced, ["Mics linked to Desk"])
        XCTAssertEqual(sent, [])
    }

    func testRemovedPairIsNotLinkedAgain() async {
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy")]
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        guard let amy = mappings(devices).first(where: { $0.consoleChannel == 5 }) else { return XCTFail("not linked") }
        devices.list[0].batteryNames?.removeMapping(id: amy.id)
        await service.tick(now: Date(timeIntervalSince1970: 200))
        XCTAssertNil(mappings(devices).first { $0.consoleChannel == 5 })
    }

    func testExistingPairsAreNeverChanged() async {
        // Input 3 and Shure channel 1 are already paired (Wes); new names don't move them.
        consoleNames = [3: "Bob", 6: "Amy"]
        shureChannels = [shure(1, "Amy"), shure(4, "Bob")]
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(mappings(devices).count, 1)
        XCTAssertEqual(mappings(devices).first?.shureChannel, 1)
    }

    func testAutoLinkOffLinksNothing() async {
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy")]
        let devices = makeDevices(enabled: false)
        devices.list[0].batteryNames?.autoLinkByName = false
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(mappings(devices).count, 1)
        XCTAssertEqual(announced, [])
    }

    func testInEarTransmittersAreNeverLinked() async {
        let iemID = UUID()
        consoleNames = [5: "Wes Vox"]
        let devices = makeDevices(enabled: false)
        var iem = ExternalDeviceConfig(id: iemID, name: "IEM3.101", kind: .shureWireless, host: "192.0.2.3", port: 2202)
        iem.shureModelIdentifier = "P10T"
        devices.list.append(iem)
        // The singer's in-ear mix has his name too; only the mic counts.
        shureChannels = [shure(1, "Amy"), ConsoleBatteryAutoMapper.ShureChannel(deviceID: iemID, channel: 1, name: "Wes Vox")]
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(mappings(devices).count, 1)
        XCTAssertTrue(iem.isShureInEarTransmitter)
        XCTAssertFalse(iem.isShureMicReceiver)
    }

    func testAutomaticPairOnAnInEarTransmitterIsUndone() async {
        let iemID = UUID()
        let devices = makeDevices(enabled: false)
        var iem = ExternalDeviceConfig(id: iemID, name: "IEM3.101", kind: .shureWireless, host: "192.0.2.3", port: 2202)
        iem.shureModelIdentifier = "P10T"
        devices.list.append(iem)
        devices.list[0].batteryNames?.mappings.append(
            ConsoleBatteryNameMapping(consoleChannel: 7, shureDeviceID: iemID, shureChannel: 1, baseName: "Bass", linkedByName: true)
        )
        devices.list[0].batteryNames?.mappings.append(
            ConsoleBatteryNameMapping(consoleChannel: 8, shureDeviceID: iemID, shureChannel: 2, baseName: "Keys")
        )
        shureChannels = [shure(1, "Wes")]
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        // The automatic one goes; the one made by hand stays.
        XCTAssertEqual(mappings(devices).map(\.consoleChannel).sorted(), [3, 8])
        XCTAssertEqual(devices.list[0].batteryNames?.removedPairs ?? [], [])
    }

    func testNamesFromAnEarlierDayAreNotUsed() async {
        // Saved console names exist but nothing was read or sent since Relay started.
        let devices = makeDevices(enabled: false)
        devices.list[0].digicoInputChannels = [
            ExternalDeviceConfig.DiGiCoInputChannel(channel: 5, stereo: false, name: "Amy")
        ]
        shureChannels = [shure(2, "Amy")]
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(mappings(devices).count, 1)
    }

    func testLinksNamesTheReceiverCutShort() async {
        // Planning Center sends "Pastor Michael" to the console and "Pastor M" to the mic.
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        _ = service.nameForOutsideRename(deviceID: consoleID, channel: 9, name: "Pastor Michael")
        service.noteShureNameSent(deviceID: shureID, channel: 2, name: "Pastor M")
        shureChannels = [shure(1, "Wes"), shure(2, "")]
        await service.tick(now: Date(timeIntervalSince1970: 100))
        let pastor = mappings(devices).first { $0.consoleChannel == 9 }
        XCTAssertEqual(pastor?.shureChannel, 2)
        XCTAssertEqual(pastor?.baseName, "Pastor Michael")
    }

    func testAutomaticPairIsUndoneAfterItsNamesDisagreeAWhile() async {
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy"), shure(4, "Bob")]
        let devices = makeDevices()
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(mappings(devices).first { $0.consoleChannel == 5 }?.shureChannel, 2)
        sent.removeAll()

        // This week Bob sings on input 5; his name reaches the console and pack 4.
        _ = service.nameForOutsideRename(deviceID: consoleID, channel: 5, name: "Bob")
        await service.tick(now: Date(timeIntervalSince1970: 110))
        XCTAssertEqual(mappings(devices).first { $0.consoleChannel == 5 }?.shureChannel, 2, "not undone at once")
        await service.tick(now: Date(timeIntervalSince1970: 175))
        let input5 = mappings(devices).first { $0.consoleChannel == 5 }
        XCTAssertEqual(input5?.shureChannel, 4)
        XCTAssertEqual(input5?.baseName, "Bob")
        XCTAssertEqual(input5?.linkedByName, true)
    }

    func testAgreeingAgainCancelsTheUndo() async {
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy")]
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        _ = service.nameForOutsideRename(deviceID: consoleID, channel: 5, name: "Bob")
        await service.tick(now: Date(timeIntervalSince1970: 110))
        _ = service.nameForOutsideRename(deviceID: consoleID, channel: 5, name: "Amy")
        await service.tick(now: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(mappings(devices).first { $0.consoleChannel == 5 }?.shureChannel, 2)
    }

    func testPairsMadeByHandAreNeverUndone() async {
        // Input 3 (Wes) was paired by hand with Shure channel 1, now named Amy.
        consoleNames = [3: "Wes"]
        shureChannels = [shure(1, "Amy")]
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        await service.tick(now: Date(timeIntervalSince1970: 300))
        XCTAssertEqual(mappings(devices).first?.shureChannel, 1)
    }

    func testAsksTheReceiversForNamesWhileAnInputWaits() async {
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        shureChannels = [shure(1, "Wes"), shure(2, "")]
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(shureRefreshes, 0, "nothing waiting")

        _ = service.nameForOutsideRename(deviceID: consoleID, channel: 5, name: "John")
        await service.tick(now: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(shureRefreshes, 1)
        await service.tick(now: Date(timeIntervalSince1970: 130))
        XCTAssertEqual(shureRefreshes, 1, "throttled")
        await service.tick(now: Date(timeIntervalSince1970: 410))
        XCTAssertEqual(shureRefreshes, 2)

        // Once John's pack reports his name, nothing waits.
        shureChannels = [shure(1, "Wes"), shure(2, "John")]
        await service.tick(now: Date(timeIntervalSince1970: 420))
        XCTAssertNotNil(mappings(devices).first { $0.consoleChannel == 5 })
        await service.tick(now: Date(timeIntervalSince1970: 900))
        XCTAssertEqual(shureRefreshes, 2)
    }

    func testNamesMatchRules() {
        XCTAssertTrue(ConsoleBatteryAutoMapper.namesMatch("Wes", "WES"))
        XCTAssertTrue(ConsoleBatteryAutoMapper.namesMatch("Pastor Michael", "Pastor M"))
        XCTAssertTrue(ConsoleBatteryAutoMapper.namesMatch("John", "John Roller"))
        XCTAssertFalse(ConsoleBatteryAutoMapper.namesMatch("Amy", "Bob"))
        XCTAssertFalse(ConsoleBatteryAutoMapper.namesMatch("Wes", ""))
    }

    // MARK: Sharing with other Relay computers

    /// The same console and receiver as `makeDevices`, as another computer sees them: same
    /// addresses, its own ids.
    private func otherComputer(settings: ConsoleBatteryNameSettings? = nil) -> (devices: Devices, consoleID: UUID, shureID: UUID) {
        let otherConsoleID = UUID(), otherShureID = UUID()
        var console = ExternalDeviceConfig(id: otherConsoleID, name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 9000)
        console.consoleModelIdentifier = AudioConsoleModel.digico.rawValue
        console.batteryNames = settings
        let shure = ExternalDeviceConfig(id: otherShureID, name: "AD4Q", kind: .shureWireless, host: "192.0.2.2", port: 2202)
        return (Devices([console, shure]), otherConsoleID, otherShureID)
    }

    func testSharedSetupReachesAnotherComputer() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(devices.list[0].batteryNames?.updatedAt, Date(timeIntervalSince1970: 100))

        let other = otherComputer()
        let otherService = makeService(other.devices, computer: "B")
        otherService.receiveShared(service.sharedSettings())
        let adopted = other.devices.list[0].batteryNames
        XCTAssertEqual(adopted?.isEnabled, true)
        XCTAssertEqual(adopted?.mappings.first?.shureDeviceID, other.shureID)
        XCTAssertEqual(adopted?.mappings.first?.baseName, "Wes")
        // What the console shows stays with the computer that renamed it.
        XCTAssertNil(adopted?.mappings.first?.lastSentName)
        XCTAssertEqual(adopted?.updatedAt, Date(timeIntervalSince1970: 100))
    }

    func testOlderSharedSetupIsIgnoredWhateverTheClocks() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))

        // More edits there, though its clock says earlier.
        var newer = ConsoleBatteryNameSettings(isEnabled: false, stepPercent: 25)
        newer.updatedAt = Date(timeIntervalSince1970: 5)
        newer.revision = 5
        newer.revisionOrigin = "B"
        let other = otherComputer(settings: newer)
        let otherService = makeService(other.devices, computer: "B")
        otherService.receiveShared(service.sharedSettings())
        XCTAssertEqual(other.devices.list[0].batteryNames?.stepPercent, 25)
        XCTAssertEqual(other.devices.list[0].batteryNames?.isEnabled, false)
    }

    func testAdoptingKeepsWhatThisComputerShows() async {
        let other = otherComputer()
        let otherService = makeService(other.devices, computer: "B")
        // The other computer renamed input 3 and is showing "Wes 80%".
        var local = ConsoleBatteryNameSettings(isEnabled: true, mappings: [
            ConsoleBatteryNameMapping(consoleChannel: 3, shureDeviceID: other.shureID, shureChannel: 1,
                                      baseName: "Wes", lastSentName: "Wes 80%")
        ])
        local.updatedAt = Date(timeIntervalSince1970: 50)
        other.devices.list[0].batteryNames = local
        let localID = local.mappings[0].id

        let devices = makeDevices()
        devices.list[0].batteryNames?.stepPercent = 20
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        otherService.receiveShared(service.sharedSettings())

        let mapping = other.devices.list[0].batteryNames?.mappings.first
        XCTAssertEqual(other.devices.list[0].batteryNames?.stepPercent, 20)
        XCTAssertEqual(mapping?.id, localID)
        XCTAssertEqual(mapping?.lastSentName, "Wes 80%")
    }

    func testSharingDoesNotBounceBack() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        let other = otherComputer()
        let otherService = makeService(other.devices, computer: "B")
        otherService.receiveShared(service.sharedSettings())
        await otherService.tick(now: Date(timeIntervalSince1970: 200))
        // Adopting isn't a local change: the date stays the original one.
        XCTAssertEqual(other.devices.list[0].batteryNames?.updatedAt, Date(timeIntervalSince1970: 100))
        let before = devices.list[0].batteryNames
        service.receiveShared(otherService.sharedSettings())
        XCTAssertEqual(devices.list[0].batteryNames, before)
    }

    func testLocalChangesAreDated() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        await service.tick(now: Date(timeIntervalSince1970: 150))
        XCTAssertEqual(devices.list[0].batteryNames?.updatedAt, Date(timeIntervalSince1970: 100), "renaming isn't a setup change")
        devices.list[0].batteryNames?.stepPercent = 25
        await service.tick(now: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(devices.list[0].batteryNames?.updatedAt, Date(timeIntervalSince1970: 200))
    }

    func testTurningOffOnAnotherComputerRestoresNamesOnTheRenamingOne() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(sent, ["3=Wes 80%"])

        let other = otherComputer()
        let otherService = makeService(other.devices, computer: "B")
        otherService.receiveShared(service.sharedSettings())
        other.devices.list[0].batteryNames?.isEnabled = false
        otherService.trackSharedChanges(now: Date(timeIntervalSince1970: 300))

        service.receiveShared(otherService.sharedSettings())
        XCTAssertEqual(devices.list[0].batteryNames?.isEnabled, false)
        await service.tick(now: Date(timeIntervalSince1970: 302))
        XCTAssertEqual(sent.last, "3=Wes")
    }

    func testPairsOnAReceiverThisComputerLacksSurviveARoundTrip() async {
        let devices = makeDevices()
        let extraID = UUID()
        devices.list.append(ExternalDeviceConfig(id: extraID, name: "ULXD4", kind: .shureWireless, host: "192.0.2.9", port: 2202))
        devices.list[0].batteryNames?.mappings.append(
            ConsoleBatteryNameMapping(consoleChannel: 8, shureDeviceID: extraID, shureChannel: 1, baseName: "Amy")
        )
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))

        let other = otherComputer()
        let otherService = makeService(other.devices, computer: "B")
        otherService.receiveShared(service.sharedSettings())
        XCTAssertEqual(other.devices.list[0].batteryNames?.mappings.count, 1)
        XCTAssertEqual(other.devices.list[0].batteryNames?.foreignMappings.count, 1)

        other.devices.list[0].batteryNames?.stepPercent = 5
        otherService.trackSharedChanges(now: Date(timeIntervalSince1970: 300))
        service.receiveShared(otherService.sharedSettings())
        XCTAssertEqual(devices.list[0].batteryNames?.stepPercent, 5)
        XCTAssertEqual(mappings(devices).first { $0.consoleChannel == 8 }?.shureDeviceID, extraID)
    }

    func testRemovedPairsAreSharedByAddress() {
        let consoleID = UUID(), shureID = UUID()
        var console = ExternalDeviceConfig(id: consoleID, name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 9000)
        console.consoleModelIdentifier = AudioConsoleModel.digico.rawValue
        let shureDevice = ExternalDeviceConfig(id: shureID, name: "AD4Q", kind: .shureWireless, host: "192.0.2.2", port: 2202)
        var settings = ConsoleBatteryNameSettings(removedPairs: ["5#\(shureID.uuidString)#2"])
        settings.updatedAt = Date(timeIntervalSince1970: 10)
        console.batteryNames = settings
        guard let share = ConsoleBatteryNameShare.export(console: console, devices: [console, shureDevice]) else {
            return XCTFail("no share")
        }
        XCTAssertEqual(share.removedPairs, ["5#shureWireless|192.0.2.2|2202#2"])

        let other = otherComputer()
        let imported = share.settings(replacing: nil, devices: other.devices.list)
        XCTAssertEqual(imported.removedPairs, ["5#\(other.shureID.uuidString)#2"])
    }

    func testEditBuiltOnAnotherComputersVersionWinsWithASlowClock() async {
        let devices = makeDevices()
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 1000))
        let other = otherComputer()
        let otherService = makeService(other.devices, computer: "B")
        otherService.receiveShared(service.sharedSettings())
        // B's clock is far behind, but its edit comes after A's version.
        other.devices.list[0].batteryNames?.stepPercent = 5
        otherService.trackSharedChanges(now: Date(timeIntervalSince1970: 10))
        service.receiveShared(otherService.sharedSettings())
        XCTAssertEqual(devices.list[0].batteryNames?.stepPercent, 5)
    }

    func testFirstContactCombinesBothSetups() async {
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 100))

        // B set up its own pair, and turned the feature on, before the two ever talked.
        let otherSettings = ConsoleBatteryNameSettings(isEnabled: true, mappings: [])
        let other = otherComputer(settings: otherSettings)
        other.devices.list[0].batteryNames?.mappings = [
            ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: other.shureID, shureChannel: 2,
                                      baseName: "Amy", linkedByName: true)
        ]
        let otherService = makeService(other.devices, computer: "B")
        otherService.trackSharedChanges(now: Date(timeIntervalSince1970: 90))

        otherService.receiveShared(service.sharedSettings())
        service.receiveShared(otherService.sharedSettings())
        otherService.receiveShared(service.sharedSettings())

        for list in [devices.list, other.devices.list] {
            let settings = list[0].batteryNames
            XCTAssertEqual(settings?.isEnabled, true)
            XCTAssertEqual(settings?.mappings.map(\.consoleChannel).sorted(), [3, 5])
        }
        XCTAssertEqual(devices.list[0].batteryNames?.sharedFingerprint.count,
                       other.devices.list[0].batteryNames?.sharedFingerprint.count)
        XCTAssertEqual(devices.list[0].batteryNames?.revision, other.devices.list[0].batteryNames?.revision)
    }

    func testCombiningPrefersAPairMadeByHandForTheSameInput() async {
        let devices = makeDevices(enabled: false)
        devices.list[0].batteryNames?.mappings = [
            ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureID, shureChannel: 3,
                                      baseName: "Amy", linkedByName: true)
        ]
        let service = makeService(devices)
        await service.tick(now: Date(timeIntervalSince1970: 200))

        let other = otherComputer(settings: ConsoleBatteryNameSettings())
        other.devices.list[0].batteryNames?.mappings = [
            ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: other.shureID, shureChannel: 2, baseName: "Amy")
        ]
        let otherService = makeService(other.devices, computer: "B")
        otherService.trackSharedChanges(now: Date(timeIntervalSince1970: 100))
        otherService.receiveShared(service.sharedSettings())
        let input5 = other.devices.list[0].batteryNames?.mappings.first { $0.consoleChannel == 5 }
        XCTAssertEqual(input5?.shureChannel, 2)
        XCTAssertEqual(input5?.linkedByName, false)
    }

    func testEqualCountersBreakTiesTheSameWayEverywhere() {
        XCTAssertTrue(ConsoleBatteryNameShare.isNewer(revision: 2, origin: "B", than: 2, "A"))
        XCTAssertFalse(ConsoleBatteryNameShare.isNewer(revision: 2, origin: "A", than: 2, "B"))
        XCTAssertTrue(ConsoleBatteryNameShare.isNewer(revision: 3, origin: "A", than: 2, "B"))
    }

    func testComputersThatDontShareAreListed() {
        let service = makeService(makeDevices())
        service.notePeerSharing(peerID: "p1", name: "FOH Mac", sharing: false, reason: "runs an older Relay; update it there")
        service.notePeerSharing(peerID: "p2", name: "Booth", sharing: nil)
        XCTAssertEqual(service.peersNotSharing["p1"]?.name, "FOH Mac")
        XCTAssertNil(service.peersNotSharing["p2"])
        // Unreachable leaves it as it was; sharing again clears it.
        service.notePeerSharing(peerID: "p1", name: "FOH Mac", sharing: nil)
        XCTAssertNotNil(service.peersNotSharing["p1"])
        service.notePeerSharing(peerID: "p1", name: "FOH Mac", sharing: true)
        XCTAssertNil(service.peersNotSharing["p1"])
        service.notePeerSharing(peerID: "p3", name: "iPad", sharing: false, reason: "x")
        service.keepPeers([])
        XCTAssertTrue(service.peersNotSharing.isEmpty)
    }

    func testOnlyTheComputerRunningAutomationsLinksByName() async {
        gateHold = "Automations run on FOH Mac"
        consoleNames = [5: "Amy"]
        shureChannels = [shure(2, "Amy")]
        let devices = makeDevices(enabled: false)
        let service = makeService(devices)
        readConsole(service)
        await service.tick(now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(mappings(devices).count, 1)
    }

    func testNameListReadsNaturally() {
        XCTAssertEqual(ConsoleBatteryNameService.list(["Wes"]), "Wes")
        XCTAssertEqual(ConsoleBatteryNameService.list(["Wes", "Amy"]), "Wes and Amy")
        XCTAssertEqual(ConsoleBatteryNameService.list(["Wes", "Amy", "Bob"]), "Wes, Amy and Bob")
        XCTAssertEqual(ConsoleBatteryNameService.list(["Wes", "Amy", "Bob", "Jo"]), "Wes, Amy and 2 more")
    }

    func testSettingsRememberRemovedPairsUntilMatchedAgain() {
        let shureDevice = UUID()
        let amy = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureDevice, shureChannel: 2,
                                            baseName: "Amy", linkedByName: true)
        var settings = ConsoleBatteryNameSettings(mappings: [amy])
        XCTAssertTrue(settings.shouldOfferToTurnOn)
        settings.removeMapping(id: amy.id)
        XCTAssertEqual(settings.removedPairs, [amy.pairKey])
        XCTAssertFalse(settings.shouldOfferToTurnOn)
        settings.addMappings([ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureDevice, shureChannel: 2, baseName: "Amy")])
        XCTAssertEqual(settings.removedPairs, [])
    }

    func testUndoPutsARemovedInputBackWhereItWas() {
        let shureDevice = UUID()
        var wes = ConsoleBatteryNameMapping(consoleChannel: 3, shureDeviceID: shureDevice, shureChannel: 1, baseName: "Wes")
        wes.lastSentName = "Wes 80%"
        let amy = ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: shureDevice, shureChannel: 2,
                                            baseName: "Amy", linkedByName: true)
        var settings = ConsoleBatteryNameSettings(mappings: [wes, amy])
        settings.removeMapping(id: wes.id)
        settings.restoreMapping(wes, at: 0, forgetRemoval: true)
        XCTAssertEqual(settings.mappings.map(\.id), [wes.id, amy.id])
        XCTAssertEqual(settings.removedPairs, [])
        // The name is sent again, since removing may have put the plain name back.
        XCTAssertNil(settings.mappings[0].lastSentName)
        // Undo twice does nothing more.
        settings.restoreMapping(wes, at: 0, forgetRemoval: true)
        XCTAssertEqual(settings.mappings.count, 2)

        // A pair the user had already removed before stays remembered.
        settings.removedPairs = [amy.pairKey]
        settings.removeMapping(id: amy.id)
        settings.restoreMapping(amy, at: 5, forgetRemoval: false)
        XCTAssertEqual(settings.mappings.map(\.id), [wes.id, amy.id])
        XCTAssertEqual(settings.removedPairs, [amy.pairKey])
    }

    func testOlderSavedSettingsDecodeWithLinkingOn() throws {
        let json = #"{"isEnabled":true,"mappings":[{"consoleChannel":3,"shureDeviceID":"6F9619FF-8B86-D011-B42D-00C04FC964FF","shureChannel":1,"baseName":"Wes"}]}"#
        let settings = try JSONDecoder().decode(ConsoleBatteryNameSettings.self, from: Data(json.utf8))
        XCTAssertTrue(settings.autoLinkByName)
        XCTAssertEqual(settings.removedPairs, [])
        XCTAssertFalse(settings.offerDismissed)
        XCTAssertEqual(settings.mappings.first?.linkedByName, false)
    }
}

@MainActor
final class ConsoleBatteryAutoMapperTests: XCTestCase {
    private let receiver = UUID()

    private func shure(_ channel: Int, _ name: String) -> ConsoleBatteryAutoMapper.ShureChannel {
        .init(deviceID: receiver, channel: channel, name: name)
    }

    func testExactNamesMatchIgnoringCaseAndPunctuation() {
        let mappings = ConsoleBatteryAutoMapper.suggest(
            consoleNames: [1: "Kick", 5: "Wes", 6: "Amy-B"],
            shureChannels: [shure(1, "WES"), shure(2, "amy b")],
            existing: []
        )
        XCTAssertEqual(mappings.map(\.consoleChannel), [5, 6])
        XCTAssertEqual(mappings.map(\.shureChannel), [1, 2])
        XCTAssertEqual(mappings.map(\.baseName), ["Wes", "Amy-B"])
    }

    func testFirstWordMatchesWhenThereIsNoExactMatch() {
        let mappings = ConsoleBatteryAutoMapper.suggest(
            consoleNames: [5: "Wes Vox"], shureChannels: [shure(1, "Wes HH")], existing: []
        )
        XCTAssertEqual(mappings.map(\.consoleChannel), [5])
    }

    func testAmbiguousMatchesAreSkipped() {
        // Two inputs start with "Wes".
        XCTAssertEqual(ConsoleBatteryAutoMapper.suggest(
            consoleNames: [5: "Wes Vox", 6: "Wes Gtr"], shureChannels: [shure(1, "Wes HH")], existing: []
        ), [])
        // Two Shure channels claim one input.
        XCTAssertEqual(ConsoleBatteryAutoMapper.suggest(
            consoleNames: [5: "Wes"], shureChannels: [shure(1, "Wes"), shure(2, "WES")], existing: []
        ), [])
    }

    func testGenericNamesNeverMatch() {
        XCTAssertEqual(ConsoleBatteryAutoMapper.suggest(
            consoleNames: [1: "Ch 1", 2: "Input 2", 3: "AD4Q-3"],
            shureChannels: [shure(1, "CH 1"), shure(2, "Input 2"), shure(3, "AD4Q-3")],
            existing: []
        ), [])
        XCTAssertTrue(ConsoleBatteryAutoMapper.isGeneric(""))
        XCTAssertFalse(ConsoleBatteryAutoMapper.isGeneric("Wes"))
        XCTAssertFalse(ConsoleBatteryAutoMapper.isGeneric("Vox 2"))
    }

    func testExistingMappingsAreLeftAlone() {
        let existing = [ConsoleBatteryNameMapping(consoleChannel: 5, shureDeviceID: receiver, shureChannel: 9, baseName: "Wes")]
        XCTAssertEqual(ConsoleBatteryAutoMapper.suggest(
            consoleNames: [5: "Wes"], shureChannels: [shure(1, "Wes")], existing: existing
        ), [])
    }

    func testNumberedLabelsPairOnlyWithTheSameNumber() {
        let mappings = ConsoleBatteryAutoMapper.suggest(
            consoleNames: [45: "WL 1", 46: "WL 2", 54: "WL 10", 57: "WL 13"],
            shureChannels: [shure(1, "WL 1"), shure(2, "WL 10"), shure(3, "WL 2"), shure(4, "WL 3")],
            existing: []
        )
        XCTAssertEqual(mappings.map(\.consoleChannel), [45, 46, 54])
        XCTAssertEqual(mappings.map(\.shureChannel), [1, 3, 2])
        XCTAssertFalse(ConsoleBatteryAutoMapper.isGeneric("WL 3"))
        XCTAssertFalse(ConsoleBatteryAutoMapper.isGeneric("Mic 2"))
        XCTAssertTrue(ConsoleBatteryAutoMapper.isGeneric("Input 3"))
    }

    func testNamesWithDifferentNumbersNeverMatch() {
        XCTAssertFalse(ConsoleBatteryAutoMapper.namesMatch("WL 1", "WL 10"))
        XCTAssertFalse(ConsoleBatteryAutoMapper.namesMatch("ACO 1", "ACO 2"))
        XCTAssertFalse(ConsoleBatteryAutoMapper.namesMatch("Vocal 1", "Vocal 10"))
        XCTAssertFalse(ConsoleBatteryAutoMapper.namesMatch("Wes", "Wes 2"))
        XCTAssertTrue(ConsoleBatteryAutoMapper.namesMatch("WL-3", "wl 3"))
        XCTAssertTrue(ConsoleBatteryAutoMapper.namesMatch("Choir 12", "Choir 12 Sop"))
        // A first word alone doesn't pair numbered names: "BP 3" has no "BP 1" twin.
        XCTAssertEqual(ConsoleBatteryAutoMapper.suggest(
            consoleNames: [34: "BP 1"], shureChannels: [shure(1, "BP 3")], existing: []
        ), [])
    }

    func testASharedMicNameGoesToThePackThatIsOn() {
        let other = UUID()
        let report = ConsoleBatteryAutoMapper.match(
            consoleNames: [45: "WL 1"],
            shureChannels: [shure(1, "WL 1"), .init(deviceID: other, channel: 1, name: "WL 1", transmitterOn: true)],
            existing: []
        )
        XCTAssertEqual(report.mappings.map(\.shureDeviceID), [other])
        XCTAssertEqual(report.sharedMicNames, [])
    }

    func testASharedMicNameIsGuessedOnlyWhenAsked() {
        let other = UUID()
        let channels = [shure(1, "WL 1"), ConsoleBatteryAutoMapper.ShureChannel(deviceID: other, channel: 1, name: "WL 1")]
        let automatic = ConsoleBatteryAutoMapper.match(consoleNames: [45: "WL 1"], shureChannels: channels, existing: [])
        XCTAssertEqual(automatic.mappings, [])
        XCTAssertEqual(automatic.sharedMicNames, ["WL 1"])

        let byHand = ConsoleBatteryAutoMapper.match(consoleNames: [45: "WL 1"], shureChannels: channels, existing: [],
                                                     guessSharedMics: true)
        XCTAssertEqual(byHand.mappings.map(\.consoleChannel), [45])
        XCTAssertEqual(byHand.mappings.map(\.shureDeviceID), [receiver])
        XCTAssertEqual(byHand.guessedMicNames, ["WL 1"])
    }

    func testASharedInputNameIsReportedNotGuessed() {
        let report = ConsoleBatteryAutoMapper.match(
            consoleNames: [11: "BASS", 39: "Bass"], shureChannels: [shure(1, "Bass")], existing: [],
            guessSharedMics: true
        )
        XCTAssertEqual(report.mappings, [])
        XCTAssertEqual(report.sharedInputNames, ["BASS"])
    }

    func testAChurchRigWithNumberedPacksLinksEveryMic() {
        // Four single receivers and a quad both carry "WL 1"-"WL 4"; the quads go on to WL 12.
        var console: [Int: String] = [15: "ACO 1", 16: "ACO 2", 34: "BP 1", 35: "BP 2", 1: "KICK IN", 11: "BASS", 39: "BASS"]
        for n in 1...14 { console[44 + n] = "WL \(n)" }
        var channels: [ConsoleBatteryAutoMapper.ShureChannel] = []
        for n in 1...4 { channels.append(.init(deviceID: UUID(), channel: 1, name: "WL \(n)")) }
        for quad in 0..<3 {
            let id = UUID()
            for ch in 1...4 { channels.append(.init(deviceID: id, channel: ch, name: "WL \(quad * 4 + ch)")) }
        }
        for name in ["WL 13", "WL 14", "ACO 1", "ACO 2", "BP 1", "BP 2"] {
            channels.append(.init(deviceID: UUID(), channel: 1, name: name))
        }
        let report = ConsoleBatteryAutoMapper.match(consoleNames: console, shureChannels: channels, existing: [],
                                                    guessSharedMics: true)
        XCTAssertEqual(Set(report.mappings.map(\.consoleChannel)), Set([15, 16, 34, 35] + Array(45...58)))
        XCTAssertEqual(report.guessedMicNames, ["WL 1", "WL 2", "WL 3", "WL 4"])
        // With every pack off, the shared names go to the first quad, whose four channels all
        // line up, not to the single receivers listed before it.
        let firstQuad = channels[4].deviceID
        XCTAssertEqual(Set(report.mappings.filter { (45...48).contains($0.consoleChannel) }.map(\.shureDeviceID)), [firstQuad])

        // Left to itself, Relay links all but the four it can't tell apart.
        let automatic = ConsoleBatteryAutoMapper.match(consoleNames: console, shureChannels: channels, existing: [])
        XCTAssertEqual(automatic.mappings.count, 14)
        XCTAssertEqual(automatic.sharedMicNames, ["WL 1", "WL 2", "WL 3", "WL 4"])
    }

    func testAMicAddedByHandLandsOnItsNamedInput() {
        let names = [1: "KICK IN", 44: "WES", 45: "WL 1", 81: "Ch 81"]
        XCTAssertEqual(ConsoleBatteryAutoMapper.bestInput(for: shure(1, "WL 1"), consoleNames: names, existing: []), 45)
        // No input of that name: the first free input with a real name.
        let taken = [ConsoleBatteryNameMapping(consoleChannel: 1, shureDeviceID: receiver, shureChannel: 9, baseName: "KICK IN")]
        XCTAssertEqual(ConsoleBatteryAutoMapper.bestInput(for: shure(2, "Spare"), consoleNames: names, existing: taken), 44)
    }

    func testRelaysSuffixDoesntSpoilAMatch() {
        let mappings = ConsoleBatteryAutoMapper.suggest(
            consoleNames: [5: "Wes 80%"], shureChannels: [shure(1, "Wes")], existing: []
        )
        XCTAssertEqual(mappings.map(\.baseName), ["Wes"])
    }
}
