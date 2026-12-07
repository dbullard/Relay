import XCTest
@testable import Relay

final class AllenHeathScanIdentityTests: XCTestCase {
    private let header: [UInt8] = [0xF0, 0x00, 0x00, 0x1A, 0x50, 0x10, 0x01, 0x00]

    private func nameReply(baseChannel: UInt8 = 0x0B, note: UInt8, name: String) -> [UInt8] {
        header + [baseChannel, 0x02, note] + Array(name.utf8) + [0xF7]
    }

    private func classify(_ bytes: [UInt8],
                          controlPort: Bool = true,
                          graceElapsed: Bool = false,
                          sqProbeSent: Bool = false,
                          input48WaitElapsed: Bool = false) -> AllenHeathScanIdentity.Console? {
        AllenHeathScanIdentity.classify(
            Data(bytes),
            isControlPort: controlPort,
            avantisGraceElapsed: graceElapsed,
            sqProbeSent: sqProbeSent,
            input48WaitElapsed: input48WaitElapsed
        )
    }

    /// What the console sends back for a get of Input 1's mute (00/00): unmuted, on channel 1.
    private let input1MuteReply: [UInt8] = [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x00, 0xB0, 0x06, 0x00, 0xB0, 0x26, 0x00]
    /// An SQ's answer to the Input 48 mute get (00/2F).
    private let input48MuteReply: [UInt8] = [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x2F, 0xB0, 0x06, 0x00, 0xB0, 0x26, 0x00]

    // MARK: - Probes

    func testDLiveFamilyProbeAsksForInput97BeforeInput1() {
        let messages = AllenHeathScanIdentity.sysExMessages(in: AllenHeathScanIdentity.dLiveFamilyProbe())
        XCTAssertEqual(messages.count, 24)
        XCTAssertTrue(messages.allSatisfy { $0.starts(with: header) && $0[9] == 0x01 && $0.count == 12 })
        XCTAssertEqual(messages.prefix(12).map { $0[10] }, Array(repeating: 0x60, count: 12))
        XCTAssertEqual(messages.suffix(12).map { $0[10] }, Array(repeating: 0x00, count: 12))
        XCTAssertEqual(messages.prefix(12).map { $0[8] }, Array(0...11))
    }

    func testSQProbeIsAGetOnEveryChannelAndNeverAToggle() {
        let bytes = [UInt8](AllenHeathScanIdentity.sqGetProbe)
        XCTAssertEqual(bytes.count, 16 * 9)
        for channel in 0..<16 {
            let status = UInt8(0xB0 | channel)
            let chunk = Array(bytes[(channel * 9)..<(channel * 9 + 9)])
            // 60 7F is "get"; 60 00 would toggle Input 1's mute.
            XCTAssertEqual(chunk, [status, 0x63, 0x00, status, 0x62, 0x00, status, 0x60, 0x7F])
        }
    }

    func testInput48ProbeIsAGetOnTheChannelThatAnswered() {
        XCTAssertEqual([UInt8](AllenHeathScanIdentity.input48Probe(channel: 3)),
                       [0xB3, 0x63, 0x00, 0xB3, 0x62, 0x2F, 0xB3, 0x60, 0x7F])
    }

    // MARK: - dLive and Avantis

    func testInput97ReplyIsADLive() {
        XCTAssertEqual(classify(nameReply(note: 0x60, name: "FOH Rack")), .dLive(reportedName: "FOH Rack"))
    }

    func testInput97ReplyWinsEvenAfterAnInput1Reply() {
        let bytes = nameReply(note: 0x00, name: "Kick") + nameReply(note: 0x60, name: "97")
        XCTAssertEqual(classify(bytes, graceElapsed: true), .dLive(reportedName: "97"))
    }

    func testInput1ReplyWaitsBeforeCallingItAvantis() {
        let bytes = nameReply(note: 0x00, name: "Kick")
        XCTAssertNil(classify(bytes))
        XCTAssertEqual(classify(bytes, graceElapsed: true), .avantis)
    }

    func testSurfacePortReplyIsAlwaysADLive() {
        XCTAssertEqual(
            classify(nameReply(note: 0x00, name: "Kick"), controlPort: false, graceElapsed: true),
            .dLive(reportedName: nil)
        )
    }

    func testReplySplitAcrossReadsIsNotReadEarly() {
        let reply = nameReply(note: 0x60, name: "FOH Rack")
        XCTAssertNil(classify(Array(reply.prefix(10))))
        XCTAssertEqual(classify(reply), .dLive(reportedName: "FOH Rack"))
    }

    func testQuSysExIsNotMistakenForADLive() {
        let quReply: [UInt8] = [0xF0, 0x00, 0x00, 0x1A, 0x50, 0x11, 0x01, 0x00, 0x00, 0x02, 0x60, 0x41, 0x42, 0x43, 0xF7]
        XCTAssertNil(classify(quReply, graceElapsed: true))
    }

    func testDLiveDisplayName() {
        XCTAssertEqual(AllenHeathScanIdentity.dLiveDisplayName(reported: "FOH Rack", fallback: "dLive MixRack"), "FOH Rack")
        XCTAssertEqual(AllenHeathScanIdentity.dLiveDisplayName(reported: "97", fallback: "dLive MixRack"), "dLive MixRack")
        XCTAssertEqual(AllenHeathScanIdentity.dLiveDisplayName(reported: "123", fallback: "dLive MixRack"), "dLive MixRack")
        XCTAssertEqual(AllenHeathScanIdentity.dLiveDisplayName(reported: nil, fallback: "dLive Surface"), "dLive Surface")
    }

    // MARK: - SQ

    func testAnInput48AnswerMakesItAnSQ() {
        XCTAssertEqual(classify(input1MuteReply + input48MuteReply, sqProbeSent: true), .sq)
    }

    func testSQReplyWithRunningStatusOnAnotherChannel() {
        let reply: [UInt8] = [0xB3, 0x63, 0x00, 0x62, 0x00, 0x06, 0x00, 0x26, 0x00,
                              0x63, 0x00, 0x62, 0x2F, 0x06, 0x01, 0x26, 0x00]
        XCTAssertEqual(classify(reply, sqProbeSent: true), .sq)
    }

    func testAnInput1AnswerAloneWaitsForTheInput48Answer() {
        XCTAssertNil(classify(input1MuteReply, sqProbeSent: true))
    }

    // MARK: - Qu-5/6/7

    func testNoInput48AnswerMakesItAQu567() {
        // The bytes a Qu-5D sent back for the get of Input 1's mute.
        XCTAssertEqual(classify(input1MuteReply, sqProbeSent: true, input48WaitElapsed: true), .qu)
    }

    func testALateInput48AnswerStillMakesItAnSQ() {
        XCTAssertEqual(classify(input1MuteReply + input48MuteReply, sqProbeSent: true, input48WaitElapsed: true), .sq)
    }

    func testAnInput48AnswerWithoutTheInput1AnswerIsNothing() {
        XCTAssertNil(classify(input48MuteReply, sqProbeSent: true, input48WaitElapsed: true))
    }

    func testQu567KeepsTheChannelItAnsweredOn() {
        let reply: [UInt8] = [0xB4, 0x63, 0x00, 0xB4, 0x62, 0x00, 0xB4, 0x06, 0x00, 0xB4, 0x26, 0x00]
        XCTAssertEqual(AllenHeathScanIdentity.baseMidiChannel(in: Data(reply), console: .qu), 0x04)
    }

    func testNRPNBeforeTheGetWentOutDoesNotCount() {
        let reply: [UInt8] = [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x00, 0xB0, 0x06, 0x00]
        XCTAssertNil(classify(reply, sqProbeSent: false))
    }

    func testOtherNRPNParametersAreNotAnSQReply() {
        let lrMute: [UInt8] = [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x44, 0xB0, 0x06, 0x00]
        XCTAssertFalse(AllenHeathScanIdentity.containsSQGetReply(Data(lrMute)))
        let dataWithoutSelection: [UInt8] = [0xB0, 0x06, 0x00]
        XCTAssertFalse(AllenHeathScanIdentity.containsSQGetReply(Data(dataWithoutSelection)))
    }

    func testSQReplyIsFoundAfterSysExAndRealTimeBytes() {
        let bytes: [UInt8] = [0xF0, 0x7E, 0xB0, 0x63, 0xF7, 0xFE, 0xB1, 0x63, 0x00, 0xF8, 0x62, 0x00, 0x06, 0x01]
        XCTAssertTrue(AllenHeathScanIdentity.containsSQGetReply(Data(bytes)))
    }

    func testSQIsOnlyReadOnTheControlPort() {
        XCTAssertNil(classify(input1MuteReply + input48MuteReply, controlPort: false, sqProbeSent: true))
        XCTAssertNil(classify(input1MuteReply, controlPort: false, sqProbeSent: true, input48WaitElapsed: true))
    }
}
