//
//  ConsoleProtocolBytesTests.swift
//  RelayTests
//
//  Byte-level checks of what Relay sends to consoles, taken from the examples in the
//  manufacturers' own protocol documents:
//  - Allen & Heath Qu-5/6/7 MIDI Protocol, Issue 2
//  - Allen & Heath dLive MIDI Over TCP/IP Protocol V1.9, SQ MIDI Protocol Issue 5,
//    Avantis MIDI TCP/IP Protocol (help-centre article)
//  - Yamaha DM Series OSC Specifications V2.0, RIVAGE PM OSC Specifications v1.02
//

import XCTest
@testable import Relay

@MainActor
final class ConsoleProtocolBytesTests: XCTestCase {

    // MARK: - Qu-5/6/7 helpers

    private typealias Action = DashboardGraph.QuConsoleAction

    private func quBytes(_ configure: (inout Action) -> Void, channel: Int = 1) -> [UInt8]? {
        var action = Action()
        configure(&action)
        return QuMidiProtocol.midiBytes(for: action, channel: channel)
    }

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

    // MARK: - Qu-5/6/7 mute

    func testQuMuteIp1OnMatchesDocumentExample() {
        // "Mute ON Ip1": B0 63 00 B0 62 00 B0 06 00 B0 26 01
        let bytes = quBytes { $0.kind = .channelMute; $0.sourceKind = .input; $0.sourceIndex = 1; $0.muteMode = .on }
        XCTAssertEqual(bytes, [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x00, 0xB0, 0x06, 0x00, 0xB0, 0x26, 0x01])
    }

    func testQuMuteLROffMatchesDocumentExample() {
        // LR is 00 44 in the mute table; off is VF = 00.
        let bytes = quBytes { $0.kind = .channelMute; $0.sourceKind = .lr; $0.muteMode = .off }
        XCTAssertEqual(bytes, [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x44, 0xB0, 0x06, 0x00, 0xB0, 0x26, 0x00])
    }

    func testQuMuteGroup4OnMidiChannel7() {
        // Mute group 4 is 04 03; MIDI channel 7 puts 6 in the status byte's low nibble.
        let bytes = quBytes({ $0.kind = .groupMute; $0.sourceKind = .muteGroup; $0.sourceIndex = 4; $0.muteMode = .on },
                            channel: 7)
        XCTAssertEqual(bytes, [0xB6, 0x63, 0x04, 0xB6, 0x62, 0x03, 0xB6, 0x06, 0x00, 0xB6, 0x26, 0x01])
    }

    func testQuMuteToggleUsesDataIncrement() {
        // Toggle is the NRPN "increment": BN 60 00 after selecting the parameter.
        let bytes = quBytes { $0.kind = .channelMute; $0.sourceKind = .input; $0.sourceIndex = 1; $0.muteMode = .toggle }
        XCTAssertEqual(bytes, [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x00, 0xB0, 0x60, 0x00])
    }

    func testQuMuteRejectsInputsPastIp32() {
        XCTAssertNil(QuMidiProtocol.muteParameter(source: .input, index: 33))
        XCTAssertNil(QuMidiProtocol.muteParameter(source: .input, index: 0))
        XCTAssertNotNil(QuMidiProtocol.muteParameter(source: .input, index: 32))
    }

    // MARK: - Qu-5/6/7 level

    func testQuLevelParameterNumbersMatchDocumentExamples() {
        XCTAssertEqual(quLevel(.input, 1, to: .lr), [0x40, 0x00])         // Ip1 to LR
        XCTAssertEqual(quLevel(.input, 24, to: .mix, 5), [0x42, 0x5C])    // Ip24 to Aux5
        XCTAssertEqual(quLevel(.input, 30, to: .fxSend, 3), [0x4D, 0x0A]) // Ip30 to FX3
    }

    func testQuMixAndLRSourcesAreMasterFaders() {
        // "Mix Sends" Output column: LR 4F 00, Mix1-12 4F 01-0C. There's no mix-to-LR send.
        XCTAssertEqual(quLevel(.mix, 1, to: .lr), [0x4F, 0x01])
        XCTAssertEqual(quLevel(.mix, 12, to: .lr), [0x4F, 0x0C])
        XCTAssertEqual(quLevel(.lr, 1, to: .lr), [0x4F, 0x00])
        XCTAssertNil(quLevel(.mix, 13, to: .lr))
        XCTAssertNil(quLevel(.mix, 1, to: .fxSend, 1))
    }

    func testQuLevelValueSplitsIntoCoarseAndFine() {
        // A 14-bit value goes out as VC = value >> 7 and VF = value & 7F (0x3100 -> 62 00).
        let bytes = quBytes { $0.kind = .channelLevel; $0.sourceKind = .input; $0.sourceIndex = 1; $0.value = 0x3100 }
        XCTAssertEqual(bytes, [0xB0, 0x63, 0x40, 0xB0, 0x62, 0x00, 0xB0, 0x06, 0x62, 0xB0, 0x26, 0x00])
    }

    // MARK: - Qu-5/6/7 pan

    func testQuPanParameterNumbersMatchDocumentExamples() {
        // Pan is its own table: the level parameter with 0x10 added to the MSB.
        XCTAssertEqual(quPan(.input, 1, to: .lr), [0x50, 0x00])           // Ip1 to LR
        XCTAssertEqual(quPan(.input, 24, to: .mix, 5), [0x52, 0x5C])      // Ip24 to Aux5&6
    }

    func testQuPanNeverUsesALevelParameter() {
        // The bug this guards against: pan was sent on the level numbers and moved the fader.
        let pan = quBytes { $0.kind = .channelPan; $0.sourceKind = .input; $0.sourceIndex = 1; $0.value = 8192 }
        XCTAssertEqual(pan?[2], 0x50)
        XCTAssertEqual(pan?[5], 0x00)
    }

    func testQuPanHasNoParameterForMastersFxSendsOrGroups() {
        XCTAssertNil(quPan(.mix, 1, to: .lr))
        XCTAssertNil(quPan(.lr, 1, to: .lr))
        XCTAssertNil(quPan(.dca, 1, to: .lr))
        XCTAssertNil(quPan(.muteGroup, 1, to: .lr))
        XCTAssertNil(quPan(.input, 1, to: .fxSend, 1))
    }

    // MARK: - Qu-5/6/7 scene recall and soft keys

    func testQuSoftKey7OnChannel5MatchesDocumentExample() {
        // Soft key 7 is note 36: 94 36 7F then 84 36 00.
        let bytes = quBytes({ $0.kind = .softKey; $0.softKey = 7 }, channel: 5)
        XCTAssertEqual(bytes, [0x94, 0x36, 0x7F, 0x84, 0x36, 0x00])
    }

    func testQuSceneRecallBankAndProgram() {
        // Scene 1 is bank 00, program 00; the last scene, 300, is bank 02, program 2B.
        XCTAssertEqual(quBytes { $0.kind = .sceneRecall; $0.bank = 1; $0.program = 1 },
                       [0xB0, 0x00, 0x00, 0xC0, 0x00])
        XCTAssertEqual(quBytes { $0.kind = .sceneRecall; $0.bank = 3; $0.program = 44 },
                       [0xB0, 0x00, 0x02, 0xC0, 0x2B])
    }

    func testQuSceneRecallRejectsScenesPast300() {
        XCTAssertNil(quBytes { $0.kind = .sceneRecall; $0.bank = 3; $0.program = 45 })  // scene 301
        XCTAssertNil(quBytes { $0.kind = .sceneRecall; $0.bank = 4; $0.program = 1 })   // no bank 03
    }

    func testQuTCPConnectorSceneRecallBytes() {
        XCTAssertEqual(QuMidiTCPConsoleConnector.sceneRecallBytes(index: 1, channel: 0), [0xB0, 0x00, 0x00, 0xC0, 0x00])
        XCTAssertEqual(QuMidiTCPConsoleConnector.sceneRecallBytes(index: 129, channel: 3), [0xB3, 0x00, 0x01, 0xC3, 0x00])
        XCTAssertEqual(QuMidiTCPConsoleConnector.sceneRecallBytes(index: 300, channel: 0), [0xB0, 0x00, 0x02, 0xC0, 0x2B])
        XCTAssertNil(QuMidiTCPConsoleConnector.sceneRecallBytes(index: 301, channel: 0))
        XCTAssertNil(QuMidiTCPConsoleConnector.sceneRecallBytes(index: 0, channel: 0))
    }

    // MARK: - dLive / Avantis / SQ

    private func ahService(_ model: AllenHeathTCPService.Model, channel: UInt8 = 0) -> AllenHeathTCPService {
        var config = AllenHeathTCPService.Config(host: "192.0.2.1", model: model)
        config.baseMidiChannelN = channel
        return AllenHeathTCPService(config: config)
    }

    func testAllenHeathSceneRecallBankAndProgram() throws {
        // dLive V1.9: scene recall is BN 00 Bank, CN SS, 128 scenes per bank.
        let service = ahService(.dLiveMixRack, channel: 0)
        XCTAssertEqual(try service.buildSceneRecallMessages(index: 1), [[0xB0, 0x00, 0x00], [0xC0, 0x00]])
        XCTAssertEqual(try service.buildSceneRecallMessages(index: 129), [[0xB0, 0x00, 0x01], [0xC0, 0x00]])
        XCTAssertEqual(try service.buildSceneRecallMessages(index: 500), [[0xB0, 0x00, 0x03], [0xC0, 0x73]])
        XCTAssertThrowsError(try service.buildSceneRecallMessages(index: 501))
    }

    func testAvantisSceneRecallUsesBaseChannel12() throws {
        // Avantis defaults to MIDI channel 12, so N = 0x0B.
        let service = ahService(.avantis, channel: 0x0B)
        XCTAssertEqual(try service.buildSceneRecallMessages(index: 2), [[0xBB, 0x00, 0x00], [0xCB, 0x01]])
    }

    func testSQSceneRecallStopsAt300() throws {
        // SQ MIDI Protocol Issue 5: 300 scenes.
        let service = ahService(.sq)
        XCTAssertEqual(service.maxSceneNumber, 300)
        XCTAssertEqual(try service.buildSceneRecallMessages(index: 300), [[0xB0, 0x00, 0x02], [0xC0, 0x2B]])
        XCTAssertThrowsError(try service.buildSceneRecallMessages(index: 301))
    }

    func testDLiveSetNameMessageMatchesDocumentFormat() throws {
        // dLive V1.9: F0 00 00 1A 50 10 01 00 0N 03 CH Name F7
        let service = ahService(.dLiveMixRack, channel: 0)
        XCTAssertEqual(
            try service.buildSetNameMessage(kind: .input, index: 1, name: "Vox"),
            [0xF0, 0x00, 0x00, 0x1A, 0x50, 0x10, 0x01, 0x00, 0x00, 0x03, 0x00, 0x56, 0x6F, 0x78, 0xF7]
        )
    }

    func testAvantisAcceptsInputs1To96() throws {
        // Avantis V2.0+: Inputs 1-96 are 00-5F. Names are cut to 8 characters.
        let service = ahService(.avantis, channel: 0x0B)
        let input96 = try service.buildSetNameMessage(kind: .input, index: 96, name: "Overheads L")
        XCTAssertEqual(input96[8], 0x0B)
        XCTAssertEqual(input96[10], 0x5F)
        XCTAssertEqual(Array(input96[11..<(input96.count - 1)]), Array("Overhead".utf8))
        XCTAssertThrowsError(try service.buildSetNameMessage(kind: .input, index: 97, name: "x"))
    }

    // MARK: - Scan: base MIDI channel

    private func nameReply(channel: UInt8, note: UInt8, name: String) -> [UInt8] {
        AllenHeathScanIdentity.sysExHeader + [channel, 0x02, note] + Array(name.utf8) + [0xF7]
    }

    func testScanReadsDLiveBaseChannelFromInput97Reply() {
        let data = Data(nameReply(channel: 0x04, note: 0x00, name: "Kick") + nameReply(channel: 0x05, note: 0x60, name: "dLive"))
        XCTAssertEqual(AllenHeathScanIdentity.baseMidiChannel(in: data, console: .dLive(reportedName: "dLive")), 0x05)
    }

    func testScanReadsAvantisBaseChannelFromInput1Reply() {
        let data = Data(nameReply(channel: 0x0B, note: 0x00, name: "Kick"))
        XCTAssertEqual(AllenHeathScanIdentity.baseMidiChannel(in: data, console: .avantis), 0x0B)
    }

    func testScanReadsSQChannelFromNRPNReply() {
        // The SQ answers the get on its own channel: BN 63 00 BN 62 00 BN 06 VC BN 26 VF.
        let data = Data([0xB2, 0x63, 0x00, 0xB2, 0x62, 0x00, 0xB2, 0x06, 0x00, 0xB2, 0x26, 0x01])
        XCTAssertEqual(AllenHeathScanIdentity.baseMidiChannel(in: data, console: .sq), 0x02)
    }

    func testScanReadsSQChannelWithRunningStatus() {
        let data = Data([0xB9, 0x63, 0x00, 0x62, 0x00, 0x06, 0x00, 0x26, 0x00])
        XCTAssertEqual(AllenHeathScanIdentity.sqGetReplyChannel(data), 0x09)
    }

    func testScanIgnoresNRPNForOtherParameters() {
        let data = Data([0xB0, 0x63, 0x40, 0xB0, 0x62, 0x00, 0xB0, 0x06, 0x62])
        XCTAssertNil(AllenHeathScanIdentity.sqGetReplyChannel(data))
    }

    // MARK: - Yamaha DM / RIVAGE PM

    func testYamahaDMAddressHasOneChannelIndex() {
        // DM Series OSC Specifications V2.0: /yosc:req/set/MIXER:Current/InCh/Fader/On/1
        XCTAssertEqual(
            YamahaConsoleService.parameterAddress(family: .dm7, path: "InCh/Fader/On", channel: 1),
            "/yosc:req/set/MIXER:Current/InCh/Fader/On/1"
        )
    }

    func testYamahaRivageAddressHasXAndYIndexes() {
        // RIVAGE PM OSC Specifications v1.02: /yosc:req/set/MIXER:Current/InCh/Fader/Level/1/1
        XCTAssertEqual(
            YamahaConsoleService.parameterAddress(family: .rivage, path: "InCh/Fader/Level", channel: 1),
            "/yosc:req/set/MIXER:Current/InCh/Fader/Level/1/1"
        )
        XCTAssertEqual(
            YamahaConsoleService.parameterAddress(family: .rivage, path: "InCh/Label/Name", channel: 12),
            "/yosc:req/set/MIXER:Current/InCh/Label/Name/12/1"
        )
    }

    func testYamahaOSCEncodesInt32BigEndian() {
        // "-inf" on the fader is int -32768, sent as type tag "i" and FF FF 80 00.
        let data = YamahaConsoleService.encodeOSCMessage(
            address: "/yosc:req/set/MIXER:Current/InCh/Fader/Level/1/1",
            args: [.int32(-32768)]
        )
        let address = "/yosc:req/set/MIXER:Current/InCh/Fader/Level/1/1"
        var expected = Array(address.utf8) + [0x00]
        while expected.count % 4 != 0 { expected.append(0x00) }
        expected += [0x2C, 0x69, 0x00, 0x00]            // ",i" padded to 4
        expected += [0xFF, 0xFF, 0x80, 0x00]            // -32768
        XCTAssertEqual([UInt8](data), expected)
    }

    func testYamahaOSCEncodesSceneRecallStrings() {
        // RIVAGE PM: /yosc:req/ssrecallt_ex "MIXER:Lib/Scene" "5.00"
        let data = YamahaConsoleService.encodeOSCMessage(
            address: "/yosc:req/ssrecallt_ex",
            args: [.string("MIXER:Lib/Scene"), .string("5.00")]
        )
        var expected = Array("/yosc:req/ssrecallt_ex".utf8) + [0x00, 0x00]  // 22 chars + 2 pad = 24
        expected += [0x2C, 0x73, 0x73, 0x00]                                // ",ss"
        expected += Array("MIXER:Lib/Scene".utf8) + [0x00]                  // 15 + 1 = 16
        expected += Array("5.00".utf8) + [0x00, 0x00, 0x00, 0x00]            // 4 + 4 = 8
        XCTAssertEqual([UInt8](data), expected)
    }

    func testYamahaSceneRanges() {
        XCTAssertEqual(YamahaConsoleService.sceneRange(family: .dm7), 1.0...499.99)
        XCTAssertEqual(YamahaConsoleService.sceneRange(family: .rivage), 1.0...999.99)
    }

    // MARK: - Execution results

    func testExecutionResultSummary() {
        var result = ConsoleExecutionResult()
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.summary, "")

        result.fail("Couldn't connect to FOH")
        XCTAssertFalse(result.isSuccess)
        XCTAssertEqual(result.summary, "Couldn't connect to FOH")

        var other = ConsoleExecutionResult()
        other.fail("Scene 301 is out of range (1...300)")
        other.fail("Channel names aren't supported on SQ")
        result.merge(other)
        XCTAssertEqual(result.failures.count, 3)
        XCTAssertEqual(result.summary, "Couldn't connect to FOH (and 2 more)")
    }
}
