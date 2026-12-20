import XCTest
@testable import Relay

/// The per-tile Resolume connection: structure polls, WebSocket position updates, the estimate
/// used without the socket, and going stale or failing. No network: fetch and socket are fakes.
@MainActor
final class ResolumePlaybackMonitorTests: XCTestCase {

    final class FakeSocket: ResolumeSocketing {
        var connectedURL: URL?
        var sent: [String] = []
        var closed = false
        var onMessage: ((String) -> Void)?
        func connect(url: URL, onMessage: @escaping (String) -> Void, onClose: @escaping (Error?) -> Void) {
            connectedURL = url
            self.onMessage = onMessage
        }
        func send(_ text: String) { sent.append(text) }
        func close() { closed = true }
    }

    private var clock = Date(timeIntervalSince1970: 1_000)
    private var results: [Result<[String: Any], Error>] = []
    private var sockets: [FakeSocket] = []
    private let endpoint = ResolumeEndpoint(host: "192.0.2.20", port: 8080)

    /// The parser fixture as Resolume would send it, with the playing clip's position parameter id swapped.
    private func composition(paramID: Int64 = 9001) -> [String: Any] {
        ResolumeCompositionParserTests.json(
            ResolumeCompositionParserTests.fixtureText.replacingOccurrences(of: "9001", with: "\(paramID)")
        )
    }

    private func makeMonitor() -> ResolumePlaybackMonitor {
        ResolumePlaybackMonitor(
            fetchComposition: { [unowned self] _ in
                guard !self.results.isEmpty else { throw URLError(.cannotConnectToHost) }
                return try self.results.removeFirst().get()
            },
            makeSocket: { [unowned self] in
                let socket = FakeSocket()
                self.sockets.append(socket)
                return socket
            },
            now: { [unowned self] in self.clock }
        )
    }

    private var playingClip: ResolumeClipSlot { ResolumeComposition.parse(composition()).layers[0].playingClip! }

    func test_pollSubscribesToPlayingClipsOnly() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        XCTAssertEqual(monitor.subscribedParamIDs, [9001], "the previewing clip (9002) isn't subscribed")
        XCTAssertEqual(sockets.first?.connectedURL?.absoluteString, "ws://192.0.2.20:8080/api/v1")
        XCTAssertEqual(sockets.first?.sent, [#"{"action":"subscribe","parameter":"/parameter/by-id/9001"}"#])
    }

    /// Only `active_clip` names a clip started from a deck that is no longer open.
    func test_pollSubscribesToAClipFromAnotherDeck() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(ResolumeCompositionParserTests.json("""
        {"layers":[{"id":1,"clips":[],"active_clip":{"id":9,"connected":{"value":"Connected"},
        "transport":{"position":{"id":9300,"value":0,"min":0,"max":10000}}}}]}
        """))]
        await monitor.pollOnce()
        XCTAssertEqual(monitor.subscribedParamIDs, [9300])
    }

    func test_parameterUpdateMovesPosition() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        monitor.handleSocketMessage(#"{"type":"parameter_update","id":9001,"value":120000}"#)
        XCTAssertEqual(monitor.positionMs(for: playingClip), 120_000)
        XCTAssertTrue(monitor.isSocketLive)
    }

    func test_subscribedReplyCarriesTheCurrentPosition() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        monitor.handleSocketMessage(#"{"type":"parameter_subscribed","id":9001,"valuetype":"ParamRange","value":95000}"#)
        XCTAssertEqual(monitor.positionMs(for: playingClip), 95_000)
    }

    func test_compositionStateMessageIsIgnored() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        monitor.handleSocketMessage(ResolumeCompositionParserTests.fixtureText)
        XCTAssertEqual(monitor.positionMs(for: playingClip), 79_000)
        XCTAssertTrue(monitor.isSocketLive, "any message shows the socket is up")
    }

    func test_unknownParamIDIsIgnored() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        monitor.handleSocketMessage(#"{"type":"parameter_update","id":5555,"value":1}"#)
        monitor.handleSocketMessage("not json")
        XCTAssertEqual(monitor.positionMs(for: playingClip), 79_000)
    }

    func test_newParamIDsAfterReload_resubscribe() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition()), .success(composition(paramID: 9101))]
        await monitor.pollOnce()
        await monitor.pollOnce()
        XCTAssertEqual(monitor.subscribedParamIDs, [9101])
        XCTAssertEqual(sockets.first?.sent.suffix(2), [
            #"{"action":"unsubscribe","parameter":"/parameter/by-id/9001"}"#,
            #"{"action":"subscribe","parameter":"/parameter/by-id/9101"}"#
        ])
    }

    func test_withoutSocketEstimatesFromLastPoll() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        XCTAssertFalse(monitor.isSocketLive)
        clock += 2
        XCTAssertEqual(monitor.positionMs(for: playingClip), 81_000)
    }

    func test_threeFailedPollsGoStale_keepingLastComposition() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        for _ in 0..<3 {
            clock += 1.5
            await monitor.pollOnce()
        }
        XCTAssertNotNil(monitor.composition)
        XCTAssertEqual(monitor.staleness, .stale(secondsAgo: 4))
    }

    func test_twoFailedPollsAreStillLive() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        await monitor.pollOnce()
        await monitor.pollOnce()
        XCTAssertEqual(monitor.staleness, .live)
    }

    func test_thirtySecondsWithoutSuccessFails() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        results = [.success(composition())]
        await monitor.pollOnce()
        clock += 31
        await monitor.pollOnce()
        guard case .failed(let message) = monitor.staleness else {
            return XCTFail("expected .failed, got \(monitor.staleness)")
        }
        XCTAssertFalse(message.isEmpty)
    }

    func test_successAfterFailuresIsLiveAgain() async {
        let monitor = makeMonitor()
        monitor.prepare(endpoint: endpoint)
        for _ in 0..<3 { await monitor.pollOnce() }
        results = [.success(composition())]
        await monitor.pollOnce()
        XCTAssertEqual(monitor.staleness, .live)
        XCTAssertEqual(monitor.consecutiveFailures, 0)
    }

    func test_startTwiceWithSameEndpointDoesNotRestart() {
        let monitor = makeMonitor()
        monitor.start(endpoint: endpoint, pollInterval: 1.5)
        monitor.start(endpoint: endpoint, pollInterval: 1.5)
        XCTAssertEqual(sockets.count, 1)
        monitor.start(endpoint: ResolumeEndpoint(host: "192.0.2.21", port: 8080), pollInterval: 1.5)
        XCTAssertEqual(sockets.count, 2)
        XCTAssertTrue(sockets[0].closed)
        monitor.stop()
    }

    func test_effectiveProfile_byIDThenFirstEnabled() {
        let a = ResolumeProfilesStore.Profile(id: UUID(), name: "A", endpoint: endpoint, isEnabled: false)
        let b = ResolumeProfilesStore.Profile(id: UUID(), name: "B", endpoint: endpoint, isEnabled: true)
        XCTAssertEqual(ResolumeProfilesStore.effectiveProfile(for: a.id, in: [a, b])?.name, "A")
        XCTAssertEqual(ResolumeProfilesStore.effectiveProfile(for: nil, in: [a, b])?.name, "B")
        XCTAssertNil(ResolumeProfilesStore.effectiveProfile(for: UUID(), in: [a, b]))
    }
}
