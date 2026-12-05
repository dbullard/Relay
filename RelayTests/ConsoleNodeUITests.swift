//
//  ConsoleNodeUITests.swift
//  RelayTests
//
//  Checks for the console node and settings fixes: Qu pan values (Allen & Heath Qu-5/6/7 MIDI
//  Protocol, Issue 2, "Example Pan/Balance Values"), Qu scene numbers, the warnings for Qu
//  actions that can't send, per-console channel limits, and the pan readout.
//

import XCTest
@testable import Relay

@MainActor
final class ConsoleNodeUITests: XCTestCase {

    // MARK: - Qu pan

    /// Every entry of "Example Pan/Balance Values" (VC/VF), keyed by percent: L is negative.
    private let documentPanTable: [Int: (UInt8, UInt8)] = [
        -100: (0x00, 0x00), -90: (0x06, 0x33), -80: (0x0C, 0x66), -70: (0x13, 0x19),
        -60: (0x19, 0x4C), -50: (0x1F, 0x7F), -40: (0x26, 0x32), -30: (0x2C, 0x65),
        -20: (0x33, 0x18), -15: (0x36, 0x32), -10: (0x39, 0x4B), -5: (0x3C, 0x65),
        0: (0x3F, 0x7F),
        5: (0x43, 0x18), 10: (0x46, 0x32), 15: (0x49, 0x4B), 20: (0x4C, 0x65),
        30: (0x53, 0x18), 40: (0x59, 0x4B), 50: (0x5F, 0x7F), 60: (0x66, 0x32),
        70: (0x6C, 0x65), 80: (0x73, 0x18), 90: (0x79, 0x4B), 100: (0x7F, 0x7F),
    ]

    func testQuPanValuesMatchTheDocumentTable() {
        for (percent, (vc, vf)) in documentPanTable {
            let expected = (Int(vc) << 7) | Int(vf)
            XCTAssertEqual(QuMidiProtocol.panValue(percent: percent), expected, "\(percent)%")
            XCTAssertEqual(QuMidiProtocol.panPercent(value: expected), percent, "\(percent)%")
        }
    }

    func testQuPanClampsOutOfRangeInput() {
        XCTAssertEqual(QuMidiProtocol.panValue(percent: -150), 0)
        XCTAssertEqual(QuMidiProtocol.panValue(percent: 150), 16383)
        XCTAssertEqual(QuMidiProtocol.panPercent(value: 20000), 100)
    }

    // MARK: - Qu scenes

    func testQuSceneNumbersMapToBankAndProgram() {
        XCTAssertTrue(QuMidiProtocol.bankAndProgram(forScene: 1) == (1, 1))
        XCTAssertTrue(QuMidiProtocol.bankAndProgram(forScene: 128) == (1, 128))
        XCTAssertTrue(QuMidiProtocol.bankAndProgram(forScene: 129) == (2, 1))
        XCTAssertTrue(QuMidiProtocol.bankAndProgram(forScene: 300) == (3, 44))
        XCTAssertTrue(QuMidiProtocol.bankAndProgram(forScene: 999) == (3, 44))   // clamped to 300
        XCTAssertEqual(QuMidiProtocol.scene(bank: 2, program: 1), 129)
        XCTAssertNil(QuMidiProtocol.scene(bank: nil, program: 5))
    }

    // MARK: - Actions that can't send

    private func quAction(_ kind: DashboardGraph.QuActionKind) -> DashboardGraph.QuConsoleAction {
        var action = DashboardGraph.QuConsoleAction()
        action.kind = kind
        action.useManualParameter = false
        return action
    }

    func testValidQuActionsHaveNoWarning() {
        var level = quAction(.channelLevel)
        level.sourceKind = .input
        level.sourceIndex = 1
        level.destinationKind = .lr
        XCTAssertNil(QuMidiProtocol.unsendableReason(for: level))

        var pan = quAction(.channelPan)
        pan.sourceKind = .input
        pan.sourceIndex = 24
        pan.destinationKind = .mix
        pan.destinationIndex = 5
        XCTAssertNil(QuMidiProtocol.unsendableReason(for: pan))

        var scene = quAction(.sceneRecall)
        scene.sceneRecallMode = .custom
        XCTAssertNil(QuMidiProtocol.unsendableReason(for: scene))   // empty sends scene 1
        scene.bank = 3; scene.program = 44
        XCTAssertNil(QuMidiProtocol.unsendableReason(for: scene))
    }

    func testQuActionsWithNoParameterExplainWhy() {
        var pan = quAction(.channelPan)
        pan.sourceKind = .input
        pan.sourceIndex = 1
        pan.destinationKind = .fxSend
        pan.destinationIndex = 1
        XCTAssertEqual(QuMidiProtocol.unsendableReason(for: pan), "The Qu has no pan from Input 1 to FX Send 1.")

        XCTAssertNotNil(QuMidiProtocol.unsendableReason(for: quAction(.mixAssign)))

        var scene = quAction(.sceneRecall)
        scene.sceneRecallMode = .custom
        scene.bank = 3; scene.program = 45   // scene 301
        XCTAssertEqual(QuMidiProtocol.unsendableReason(for: scene), "Qu scenes run from 1 to 300.")
    }

    func testRawQuActionsAreNeverFlagged() {
        var raw = quAction(.mixAssign)
        raw.useManualParameter = true
        XCTAssertNil(QuMidiProtocol.unsendableReason(for: raw))
    }

    // MARK: - Channel limits

    func testStandardActionChannelLimitsMatchTheConnectors() {
        XCTAssertEqual(AudioConsoleModel.behringerX32.standardActionChannelRange, 1...32)
        XCTAssertEqual(AudioConsoleModel.midasM32.standardActionChannelRange, 1...32)
        XCTAssertEqual(AudioConsoleModel.behringerWing.standardActionChannelRange, 1...40)
        XCTAssertEqual(AudioConsoleModel.yamahaDm7.standardActionChannelRange, 1...120)
        XCTAssertEqual(AudioConsoleModel.yamahaRivage.standardActionChannelRange, 1...144)
    }

    // MARK: - Pan readout

    func testPanLabel() {
        XCTAssertEqual(ConsoleGraphNodeView.panLabel(percent: 0), "C")
        XCTAssertEqual(ConsoleGraphNodeView.panLabel(percent: -50), "L50")
        XCTAssertEqual(ConsoleGraphNodeView.panLabel(percent: 100), "R100")
    }

    // MARK: - One-line action summaries

    func testStandardActionSummaries() {
        var action = DashboardGraph.StandardConsoleAction()
        action.kind = .sceneRecall
        action.sceneNumber = " "
        XCTAssertEqual(ConsoleGraphNodeView.standardActionSummary(action, scenePlaceholder: "1"), "Scene 1")
        action.sceneNumber = "12"
        XCTAssertEqual(ConsoleGraphNodeView.standardActionSummary(action, scenePlaceholder: "1"), "Scene 12")

        action.kind = .mute
        action.channelIndex = 4
        action.muteMode = .off
        XCTAssertEqual(ConsoleGraphNodeView.standardActionSummary(action, scenePlaceholder: "1"), "Ch 4 · Unmute")

        action.kind = .level
        action.levelDb = -10
        XCTAssertEqual(ConsoleGraphNodeView.standardActionSummary(action, scenePlaceholder: "1"), "Ch 4 · -10 dB")

        action.kind = .pan
        action.panValue = -0.5
        XCTAssertEqual(ConsoleGraphNodeView.standardActionSummary(action, scenePlaceholder: "1"), "Ch 4 · L50")
    }

    func testQuRoutingLabels() {
        var action = quAction(.channelLevel)
        action.sourceKind = .input
        action.sourceIndex = 4
        action.destinationKind = .lr
        XCTAssertEqual(ConsoleGraphNodeView.quSourceLabel(action), "Input 4")
        XCTAssertEqual(ConsoleGraphNodeView.quDestinationLabel(action), "Main")
        action.sourceKind = .st1
        action.destinationKind = .mix
        action.destinationIndex = 3
        XCTAssertEqual(ConsoleGraphNodeView.quSourceLabel(action), DashboardGraph.QuSourceKind.st1.displayName)
        XCTAssertEqual(ConsoleGraphNodeView.quDestinationLabel(action), "Mix 3")
    }

    // MARK: - Missing address

    func testNeedsNetworkAddress() {
        var console = ExternalDeviceConfig(name: "FOH", kind: .audioConsole, host: "", port: 0,
                                           consoleModelIdentifier: AudioConsoleModel.behringerX32.rawValue)
        XCTAssertTrue(console.needsNetworkAddress)
        console.host = "192.0.2.10"
        XCTAssertFalse(console.needsNetworkAddress)

        let psm900 = ExternalDeviceConfig(name: "Pastor IEM", kind: .shureWireless, host: "", port: 0)
        var placeholder = psm900
        placeholder.shureModelIdentifier = "PSM900"
        XCTAssertFalse(placeholder.needsNetworkAddress)
        XCTAssertTrue(psm900.needsNetworkAddress)
    }

    /// The device page's banner says "Choose the model" first when the Network section is
    /// still hidden because no model is known.
    func testKnownModelMatchesWhenTheNetworkSectionShows() {
        var receiver = ExternalDeviceConfig(name: "Pastor IEM", kind: .shureWireless, host: "", port: 0)
        XCTAssertFalse(receiver.hasKnownModel)
        receiver.shureModelIdentifier = ShureNetworkModel.ulxd4d.rawValue
        XCTAssertTrue(receiver.hasKnownModel)

        var console = ExternalDeviceConfig(name: "FOH", kind: .audioConsole, host: "", port: 0)
        XCTAssertFalse(console.hasKnownModel)
        console.consoleModelIdentifier = AudioConsoleModel.behringerX32.rawValue
        XCTAssertTrue(console.hasKnownModel)

        XCTAssertTrue(ExternalDeviceConfig(name: "Lights", kind: .vistaConsole, host: "", port: 0).hasKnownModel)
    }
}
