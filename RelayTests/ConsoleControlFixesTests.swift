//
//  ConsoleControlFixesTests.swift
//  RelayTests
//
//  Checks for the second round of console-control fixes (docs/console-control-audit.md):
//  scene numbers, Standard actions per console, X32 channel range and legacy IDs, the DiGiCo
//  snapshot offset, connector rebuild on a model change, VENUE framing and trigger values,
//  and the full Qu-5/6/7 send tables (Allen & Heath Qu-5/6/7 MIDI Protocol, Issue 2).
//

import XCTest
@testable import Relay

@MainActor
final class ConsoleControlFixesTests: XCTestCase {

    private func console(_ model: AudioConsoleModel) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: "Desk", kind: .audioConsole, host: "192.0.2.1", port: 10023)
        device.consoleModelIdentifier = model.rawValue
        return device
    }

    // MARK: - Scene numbers

    func testWholeSceneNumberAcceptsTrailingZeroDecimals() {
        XCTAssertEqual(ConsoleSceneNumber.wholeNumber(from: "12"), 12)
        XCTAssertEqual(ConsoleSceneNumber.wholeNumber(from: " 7 "), 7)
        XCTAssertEqual(ConsoleSceneNumber.wholeNumber(from: "12.0"), 12)
        XCTAssertEqual(ConsoleSceneNumber.wholeNumber(from: "1.00"), 1)   // the old default
    }

    func testWholeSceneNumberRejectsFractionsAndText() {
        XCTAssertNil(ConsoleSceneNumber.wholeNumber(from: "12.5"))
        XCTAssertNil(ConsoleSceneNumber.wholeNumber(from: "12."))
        XCTAssertNil(ConsoleSceneNumber.wholeNumber(from: "-1"))
        XCTAssertNil(ConsoleSceneNumber.wholeNumber(from: "abc"))
        XCTAssertNil(ConsoleSceneNumber.wholeNumber(from: ""))
    }

    func testSceneIndexReadsTheNumberBeforeALabel() {
        XCTAssertEqual(ConsoleSceneNumber.index(from: .name("12 | Walk-in")), 12)
        XCTAssertEqual(ConsoleSceneNumber.index(from: .name("3: Sermon")), 3)
        XCTAssertEqual(ConsoleSceneNumber.index(from: .name("4 Band")), 4)
        XCTAssertEqual(ConsoleSceneNumber.index(from: .name("1.00")), 1)
        XCTAssertEqual(ConsoleSceneNumber.index(from: .index(9)), 9)
        XCTAssertNil(ConsoleSceneNumber.index(from: .name("Walk-in")))
    }

    func testDefaultSceneNumberMatchesEachConsolesFormat() {
        XCTAssertEqual(AudioConsoleModel.yamahaDm7.defaultSceneNumber, "1.00")
        XCTAssertEqual(AudioConsoleModel.yamahaClQl.defaultSceneNumber, "1.00")
        XCTAssertEqual(AudioConsoleModel.behringerX32.defaultSceneNumber, "1")
        XCTAssertEqual(AudioConsoleModel.behringerWing.defaultSceneNumber, "1")
        XCTAssertEqual(AudioConsoleModel.allenHeathDlive.defaultSceneNumber, "1")
    }

    // MARK: - Standard actions per console

    func testSceneRecallOnlyConsolesGetStandardSceneRecall() {
        for model in [AudioConsoleModel.allenHeathDlive, .allenHeathAvantis, .allenHeathSq, .yamahaClQl] {
            XCTAssertEqual(console(model).supportedStandardActionKinds, [.sceneRecall], "\(model)")
            XCTAssertTrue(console(model).supportsStandardConsoleActions, "\(model)")
        }
    }

    func testFullConsolesGetEveryStandardAction() {
        for model in [AudioConsoleModel.behringerX32, .behringerWing, .yamahaDm7, .avidVenueS6L] {
            XCTAssertEqual(console(model).supportedStandardActionKinds, [.sceneRecall, .mute, .level, .pan], "\(model)")
        }
    }

    func testQuAndDiGiCoKeepTheirOwnActionEditors() {
        XCTAssertEqual(console(.allenHeathQu).supportedStandardActionKinds, [])
        XCTAssertEqual(console(.digico).supportedStandardActionKinds, [])
        XCTAssertFalse(console(.allenHeathQu).supportsStandardConsoleActions)
    }

    // MARK: - X32

    func testX32ChannelAddressesStopAt32() {
        XCTAssertEqual(X32OSCClient.channelAddress(channel: 1, suffix: "mix/on"), "/ch/01/mix/on")
        XCTAssertEqual(X32OSCClient.channelAddress(channel: 32, suffix: "mix/fader"), "/ch/32/mix/fader")
        XCTAssertNil(X32OSCClient.channelAddress(channel: 33, suffix: "mix/fader"))
        XCTAssertNil(X32OSCClient.channelAddress(channel: 0, suffix: "mix/on"))
    }

    func testLegacyX32IdentifiersResolve() {
        XCTAssertEqual(AudioConsoleModel.from(identifier: "X32"), .behringerX32)
        XCTAssertEqual(AudioConsoleModel.from(identifier: "Behringer X32"), .behringerX32)
        XCTAssertEqual(AudioConsoleModel.from(identifier: "M32"), .midasM32)
        XCTAssertEqual(AudioConsoleModel.from(identifier: "Midas M32"), .midasM32)
        XCTAssertTrue(X32ModelIdentifier.matches(" Midas_M32 "))
        XCTAssertTrue(X32ModelIdentifier.matches("X32"))
        XCTAssertFalse(X32ModelIdentifier.matches("Behringer_Wing"))
        XCTAssertFalse(X32ModelIdentifier.matches(nil))
    }

    // MARK: - DiGiCo

    func testDiGiCoSnapshotIndexIsUsedAsGiven() {
        // Callers already add the "existing snapshots" count; with a count of 1, items 1 and 2
        // arrive as indices 1 and 2 and must stay distinct.
        XCTAssertEqual(DiGiCoConsoleConnector.effectiveSnapshotIndex(requested: 1), 1)
        XCTAssertEqual(DiGiCoConsoleConnector.effectiveSnapshotIndex(requested: 2), 2)
        XCTAssertEqual(DiGiCoConsoleConnector.effectiveSnapshotIndex(requested: -3), 0)
    }

    // MARK: - Connector registry

    func testRegistryBuildsANewConnectorWhenTheModelChanges() {
        var device = console(.behringerX32)
        let first = ConsoleConnectorRegistry.shared.connector(for: device)
        XCTAssertTrue(first is X32ConsoleConnector)
        XCTAssertTrue(ConsoleConnectorRegistry.shared.connector(for: device) as AnyObject === first as AnyObject)

        device.consoleModelIdentifier = AudioConsoleModel.allenHeathDlive.rawValue
        let second = ConsoleConnectorRegistry.shared.connector(for: device)
        XCTAssertTrue(second is AllenHeathConsoleConnector)

        device.kind = .shureWireless
        XCTAssertNil(ConsoleConnectorRegistry.shared.connector(for: device))
    }

    // MARK: - VENUE

    func testVenueSLIPFramingEscapesEndAndEsc() {
        // Double-ended SLIP (OSC 1.1): C0 ... C0, with C0 -> DB DC and DB -> DB DD.
        let framed = VenueConsoleService.framedForTCP(Data([0x01, 0xC0, 0xDB, 0x02]), framing: .slip)
        XCTAssertEqual([UInt8](framed), [0xC0, 0x01, 0xDB, 0xDC, 0xDB, 0xDD, 0x02, 0xC0])
    }

    func testVenueLengthPrefixFraming() {
        // OSC 1.0 stream framing: big-endian int32 size, then the packet.
        let packet = Data([0x2F, 0x61, 0x00, 0x00, 0x2C, 0x00, 0x00, 0x00])
        let framed = VenueConsoleService.framedForTCP(packet, framing: .lengthPrefix)
        XCTAssertEqual([UInt8](framed), [0x00, 0x00, 0x00, 0x08] + [UInt8](packet))
    }

    func testVenueTriggerValuesAreIntegers() {
        XCTAssertEqual(VenueConsoleService.levelTriggerValue(db: -10.4), -10)
        XCTAssertEqual(VenueConsoleService.levelTriggerValue(db: -200), -90)
        XCTAssertEqual(VenueConsoleService.levelTriggerValue(db: 20), 10)
        XCTAssertEqual(VenueConsoleService.panTriggerValue(normalized: 0.5), 50)
        XCTAssertEqual(VenueConsoleService.panTriggerValue(normalized: -1), -100)
        XCTAssertEqual(VenueConsoleService.panTriggerValue(normalized: 2), 100)
    }

    // MARK: - Qu-5/6/7 send tables

    private func quLevel(_ source: DashboardGraph.QuSourceKind, _ sourceIndex: Int,
                         to destination: DashboardGraph.QuDestinationKind, _ destinationIndex: Int = 1) -> [UInt8]? {
        QuMidiProtocol.levelParameter(source: source, sourceIndex: sourceIndex,
                                      destination: destination, destinationIndex: destinationIndex)
            .map { [$0.msb, $0.lsb] }
    }

    private func quPan(_ source: DashboardGraph.QuSourceKind, _ sourceIndex: Int,
                       to destination: DashboardGraph.QuDestinationKind, _ destinationIndex: Int = 1) -> [UInt8]? {
        QuMidiProtocol.panParameter(source: source, sourceIndex: sourceIndex,
                                    destination: destination, destinationIndex: destinationIndex)
            .map { [$0.msb, $0.lsb] }
    }

    func testQuStereoAndUSBSendsMatchTheTable() {
        XCTAssertEqual(quLevel(.usb, 1, to: .lr), [0x40, 0x24])
        XCTAssertEqual(quLevel(.usb, 1, to: .mix, 5), [0x43, 0x78])      // "USB to Aux5"
        XCTAssertEqual(quLevel(.st1, 1, to: .mix, 1), [0x43, 0x44])
        XCTAssertEqual(quLevel(.st2, 1, to: .mix, 12), [0x43, 0x67])
        XCTAssertEqual(quLevel(.st1, 1, to: .fxSend, 1), [0x4D, 0x14])
        XCTAssertEqual(quLevel(.usb, 1, to: .fxSend, 4), [0x4D, 0x27])
    }

    func testQuGroupSendsMatchTheTable() {
        XCTAssertEqual(quLevel(.group, 5, to: .lr), [0x40, 0x34])           // "Grp5 to LR"
        XCTAssertEqual(quLevel(.group, 4, to: .mix, 8), [0x45, 0x2F])       // "Grp4 to Aux8"
        XCTAssertEqual(quLevel(.group, 1, to: .mix, 2), [0x45, 0x05])
        XCTAssertEqual(quLevel(.group, 11, to: .mix, 5), [0x46, 0x00])
        XCTAssertEqual(quLevel(.group, 12, to: .fxSend, 1), [0x4E, 0x00])
        XCTAssertNil(quLevel(.group, 3, to: .mix, 3))                       // "-" in the table
    }

    func testQuFXReturnSendsMatchTheTable() {
        XCTAssertEqual(quLevel(.fxReturn, 1, to: .lr), [0x40, 0x3C])
        XCTAssertEqual(quLevel(.fxReturn, 2, to: .mix, 3), [0x46, 0x22])    // "FX2Rtn to Aux3"
        XCTAssertEqual(quLevel(.fxReturn, 6, to: .mix, 12), [0x46, 0x5B])
        XCTAssertEqual(quLevel(.fxReturn, 1, to: .fxSend, 1), [0x4E, 0x04])
        XCTAssertEqual(quLevel(.fxReturn, 6, to: .fxSend, 4), [0x4E, 0x1B])
    }

    func testQuPanForStereoAuxPairsUsesTheOddAux() {
        XCTAssertEqual(quPan(.input, 24, to: .mix, 5), [0x52, 0x5C])        // "Ip24 to Aux5&6"
        XCTAssertEqual(quPan(.input, 24, to: .mix, 6), [0x52, 0x5C])        // Aux6 means Aux5&6
        XCTAssertEqual(quPan(.input, 1, to: .mix, 7), [0x50, 0x4A])         // Aux7 pans on its own
        XCTAssertEqual(quPan(.st2, 1, to: .mix, 8), [0x53, 0x63])           // "ST2 to Aux8"
    }

    func testQuGroupAndFXReturnPanMatchTheTable() {
        XCTAssertEqual(quPan(.group, 3, to: .mix, 7), [0x55, 0x22])         // "Grp3 to Aux7"
        XCTAssertEqual(quPan(.group, 1, to: .mix, 3), [0x55, 0x06])
        XCTAssertNil(quPan(.group, 3, to: .mix, 4))                         // Grp3 is in Aux3&4
        XCTAssertNil(quPan(.group, 7, to: .mix, 7))
        XCTAssertEqual(quPan(.fxReturn, 1, to: .mix, 1), [0x56, 0x14])      // FX1Rtn to Aux1&2
        XCTAssertEqual(quPan(.fxReturn, 1, to: .lr), [0x50, 0x3C])
    }
}
