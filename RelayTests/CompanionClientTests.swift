import XCTest
@testable import Relay

final class CompanionClientTests: XCTestCase {
    private let booth = CompanionEndpoint(host: "192.0.2.10")
    private let button = CompanionLocation(page: 1, row: 0, column: 3)

    // MARK: Buttons

    func testPressUsesPageRowColumn() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        let result = await stub.client.send(.press(button), to: booth)
        XCTAssertNoThrow(try result.get())
        XCTAssertEqual(stub.requests.count, 1)
        XCTAssertEqual(stub.requests.last?.httpMethod, "POST")
        XCTAssertEqual(stub.requests.last?.url?.absoluteString, "http://192.0.2.10:8000/api/location/1/0/3/press")
        XCTAssertEqual(stub.requests.last?.timeoutInterval, 2)
    }

    func testEveryButtonCommandHasItsOwnPath() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        let spot = CompanionLocation(page: 2, row: -1, column: 4)
        for command in [CompanionCommand.down(spot), .up(spot), .rotateLeft(spot), .rotateRight(spot)] {
            _ = await stub.client.send(command, to: booth)
        }
        XCTAssertEqual(stub.paths, [
            "/api/location/2/-1/4/down", "/api/location/2/-1/4/up",
            "/api/location/2/-1/4/rotate-left", "/api/location/2/-1/4/rotate-right",
        ])
    }

    func testEmptyPositionIsAFailureEvenThoughCompanionSaysSuccess() async {
        let result = await CompanionTestStub(status: 204, body: "No control").client.send(.press(button), to: booth)
        XCTAssertEqual(result.companionError, .noButton(button))
        XCTAssertEqual(result.companionError?.localizedDescription,
                       "There's no button at 1/0/3 in Companion. Check the page, row and column.")
    }

    func testBadPosition() async {
        let result = await CompanionTestStub(status: 400).client.send(.press(button), to: booth)
        XCTAssertEqual(result.companionError, .badLocation)
    }

    func testUnexpectedAnswerNamesItsNumber() async {
        let result = await CompanionTestStub(status: 500).client.send(.press(button), to: booth)
        XCTAssertEqual(result.companionError, .unexpected(500))
        XCTAssertEqual(result.companionError?.localizedDescription, "Companion answered with an error (500).")
    }

    // MARK: Connection problems

    func testRemoteControlOff() async {
        let client = CompanionTestStub(status: 403).client
        let sent = await client.send(.press(button), to: booth)
        let value = await client.value(of: .custom(name: "x"), at: booth)
        let devices = await client.devices(at: booth)
        XCTAssertEqual(sent.companionError, .remoteControlOff)
        XCTAssertEqual(value.companionError, .remoteControlOff)
        XCTAssertEqual(devices.companionError, .remoteControlOff)
    }

    func testTimeoutIsNotRetried() async {
        let stub = CompanionTestStub(throwing: .timedOut)
        let result = await stub.client.send(.press(button), to: booth)
        XCTAssertEqual(result.companionError, .noAnswer)
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testUnreachableSaysWhy() async {
        let result = await CompanionTestStub(throwing: .cannotConnectToHost).client.send(.press(button), to: booth)
        guard case .unreachable(let reason)? = result.companionError else { return XCTFail("\(String(describing: result))") }
        XCTAssertEqual(result.companionError?.localizedDescription, "Relay couldn't reach Companion: \(reason)")
    }

    // MARK: Variables

    func testSetCustomVariableSendsTheWholeText() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        _ = await stub.client.send(.setCustomVariable(name: "stage_msg", value: " Señor & co + 1/2 = ok? "), to: booth)
        let request = stub.requests.last
        XCTAssertEqual(request?.httpMethod, "POST")
        XCTAssertEqual(request?.url?.absoluteString,
                       "http://192.0.2.10:8000/api/custom-variable/stage_msg/value?value=%20Se%C3%B1or%20%26%20co%20%2B%201%2F2%20%3D%20ok%3F%20")
    }

    /// Companion refuses an empty body, so the value goes in the address instead.
    func testACustomVariableCanBeCleared() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        let result = await stub.client.send(.setCustomVariable(name: "stage_msg", value: ""), to: booth)
        XCTAssertNoThrow(try result.get())
        XCTAssertEqual(stub.requests.last?.url?.absoluteString, "http://192.0.2.10:8000/api/custom-variable/stage_msg/value?value=")
    }

    func testMissingCustomVariableIsNamed() async {
        let result = await CompanionTestStub(status: 404).client.send(.setCustomVariable(name: "stage_msg", value: "x"), to: booth)
        XCTAssertEqual(result.companionError, .variableNotFound("stage_msg"))
        XCTAssertEqual(result.companionError?.localizedDescription, "Companion has no variable called “stage_msg”.")
    }

    func testVariableNamesAreEscapedInThePath() async {
        let stub = CompanionTestStub(status: 200, body: "7")
        _ = await stub.client.value(of: .custom(name: "a/b c"), at: booth)
        XCTAssertEqual(stub.requests.last?.url?.absoluteString, "http://192.0.2.10:8000/api/custom-variable/a%2Fb%20c/value")
    }

    func testReadsADevicesVariable() async {
        let stub = CompanionTestStub(status: 200, body: "Cam 1")
        let value = await stub.client.value(of: .connection(label: "atem", name: "pgm1_input"), at: booth)
        XCTAssertEqual(try? value.get(), "Cam 1")
        XCTAssertEqual(stub.paths, ["/api/variable/atem/pgm1_input/value"])
    }

    // MARK: Devices

    func testDevicesDecodeWithNullStatusAndExtraKeys() async throws {
        let body = """
        [{"id":"a","label":"atem","moduleId":"bmd-atem","enabled":true,"sortOrder":1,
          "status":{"category":"good","level":"ok","message":"Connected"}},
         {"id":"b","label":"old","moduleId":"x","enabled":false,"status":null}]
        """
        let devices = try await CompanionTestStub(status: 200, body: body).client.devices(at: booth).get()
        XCTAssertEqual(devices.map(\.label), ["atem", "old"])
        XCTAssertEqual(devices[0].status?.category, "good")
        XCTAssertNil(devices[1].status)
        XCTAssertFalse(devices[1].enabled)
    }

    func testDevicesFromAnOlderCompanion() async {
        let missing = await CompanionTestStub(status: 404).client.devices(at: booth)
        let webPage = await CompanionTestStub(status: 200, body: "<html></html>").client.devices(at: booth)
        XCTAssertEqual(missing.companionError, .notSupported)
        XCTAssertEqual(webPage.companionError, .notSupported)
    }

    // MARK: Address

    func testEndpointFromPastedAddress() {
        XCTAssertEqual(CompanionEndpoint(userInput: " http://192.0.2.10:8888/tablet "), .init(host: "192.0.2.10", port: 8888))
        XCTAssertEqual(CompanionEndpoint(userInput: "192.0.2.10:8888"), .init(host: "192.0.2.10", port: 8888))
        XCTAssertEqual(CompanionEndpoint(userInput: "companion.local"), .init(host: "companion.local", port: 8000))
        XCTAssertNil(CompanionEndpoint(userInput: "http://"))
        XCTAssertNil(CompanionEndpoint(userInput: "   "))
    }

    /// Reads the built app's own Info.plist. `Bundle.main` is the app only when Relay hosts the
    /// tests; in an isolated run it is Apple's `xctest` tool.
    func testRelayMayTalkToLocalAddresses() {
        let app = Bundle(for: AIAccessController.self)
        let rules = app.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]
        XCTAssertEqual(rules?["NSAllowsLocalNetworking"] as? Bool, true)
    }
}
