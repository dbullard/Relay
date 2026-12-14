//
//  ProPresenterControlCommandTests.swift
//  RelayTests
//
//  The ProPresenter action node's commands: the request each sends (paths checked against
//  ProPresenter's published API) and how they save and read back.
//

import XCTest
@testable import Relay

@MainActor
final class ProPresenterControlCommandTests: XCTestCase {
    private typealias Command = ProPresenterControlCommand
    private typealias Config = DashboardGraph.ProPresenterTriggerActionConfig

    private func roundTrip(_ command: Command, file: StaticString = #filePath, line: UInt = #line) {
        let config = command.config(from: Config())
        XCTAssertEqual(Command(config: config), command, file: file, line: line)
        // And through JSON, as a dashboard file stores it.
        let decoded = try! JSONDecoder().decode(Config.self, from: try! JSONEncoder().encode(config))
        XCTAssertEqual(Command(config: decoded), command, file: file, line: line)
    }

    func testEveryCommandSavesAndReadsBack() {
        let commands: [Command] = [
            .slideNext, .slidePrevious, .mediaNext, .mediaPrevious, .audioNext, .audioPrevious,
            .activePresentationCue(index: 3), .activePlaylistItem(index: 0),
            .clearAllLayers, .clearLayer(.videoInput), .clearGroup(id: "AB-12"),
            .macro(id: "M1"), .look(id: "L1"), .timer(id: "T1", .reset), .allTimers(.stop),
            .showMessage(id: "MSG"), .hideMessage(id: "MSG"),
            .showStageMessage(text: "Wrap it up"), .hideStageMessage
        ]
        for command in commands { roundTrip(command) }
    }

    func testRequestsMatchTheProPresenterAPI() throws {
        XCTAssertEqual(try Command.macro(id: "M1").request(), .init(path: "/v1/macro/M1/trigger", method: "GET"))
        XCTAssertEqual(try Command.look(id: "L1").request(), .init(path: "/v1/look/L1/trigger", method: "GET"))
        XCTAssertEqual(try Command.clearGroup(id: "G").request(), .init(path: "/v1/clear/group/G/trigger", method: "GET"))
        XCTAssertEqual(try Command.clearLayer(.videoInput).request(), .init(path: "/v1/clear/layer/video_input", method: "GET"))
        XCTAssertEqual(try Command.timer(id: "T", .start).request(), .init(path: "/v1/timer/T/start", method: "GET"))
        XCTAssertEqual(try Command.allTimers(.reset).request(), .init(path: "/v1/timers/reset", method: "GET"))
        XCTAssertEqual(try Command.showMessage(id: "M").request(), .init(path: "/v1/message/M/trigger", method: "POST", body: .emptyArray))
        XCTAssertEqual(try Command.hideMessage(id: "M").request(), .init(path: "/v1/message/M/clear", method: "GET"))
        XCTAssertEqual(try Command.showStageMessage(text: "Hi").request(), .init(path: "/v1/stage/message", method: "PUT", body: .string("Hi")))
        XCTAssertEqual(try Command.hideStageMessage.request(), .init(path: "/v1/stage/message", method: "DELETE"))
        XCTAssertEqual(try Command.activePresentationCue(index: 4).request().path, "/v1/presentation/active/4/trigger")
        XCTAssertEqual(try Command.activePlaylistItem(index: 2).request().path, "/v1/playlist/active/presentation/2/trigger")
    }

    func testClearAllSendsOneClearPerLayer() throws {
        let paths = try Command.clearAllLayers.requests().map(\.path)
        XCTAssertEqual(Set(paths), Set(ProPresenterClearLayer.allCases.map { "/v1/clear/layer/\($0.rawValue)" }))
        XCTAssertEqual(paths.count, 7)
    }

    func testAnUnchosenItemIsAnErrorButStillReadsBackAsItsKind() {
        XCTAssertThrowsError(try Command.macro(id: "").request())
        let config = Command.macro(id: "").config(from: Config())
        XCTAssertEqual(Command(config: config), .macro(id: ""))
    }

    func testIDsAreLeftForTheHTTPClientToEscape() throws {
        // ProPresenterHTTPClient builds the URL with appendingPathComponent, which escapes;
        // escaping here too would send "%2520".
        XCTAssertEqual(try Command.macro(id: "Pre Service").request().path, "/v1/macro/Pre Service/trigger")
        roundTrip(.macro(id: "Pre Service"))
        let url = URL(string: "http://127.0.0.1:1025/")!.appendingPathComponent("v1/macro/Pre Service/trigger")
        XCTAssertEqual(url.absoluteString, "http://127.0.0.1:1025/v1/macro/Pre%20Service/trigger")
    }

    func testExistingSavedNodesKeepWorking() throws {
        // A node saved before this change: just a path, no method.
        let old = #"{"id":"6F1D2A40-0000-4000-8000-000000000002","triggerPath":"/v1/trigger/media/next"}"#
        let config = try JSONDecoder().decode(Config.self, from: Data(old.utf8))
        XCTAssertEqual(Command(config: config), .mediaNext)
        XCTAssertNil(config.method)
        // A GET command saves no method, so an older Relay sends exactly what it always did.
        XCTAssertNil(Command.macro(id: "M").config(from: Config()).method)
        XCTAssertEqual(Command.showMessage(id: "M").config(from: Config()).method, "POST")
    }

    func testAPathThisRelayDoesNotKnowIsLeftAlone() {
        XCTAssertNil(Command(config: Config(triggerPath: "/v1/prop/P/trigger")))
    }

    func testListEntriesAreReadLeniently() {
        let json = #"[{"id":{"uuid":"A","name":"Walk-in","index":0},"color":{}},{"oops":1},{"id":{"uuid":"B","name":"","index":1}}]"#
        let items = ProPresenterNamedItem.list(from: Data(json.utf8))
        XCTAssertEqual(items, [ProPresenterNamedItem(uuid: "A", name: "Walk-in"), ProPresenterNamedItem(uuid: "B", name: "B")])
    }
}
