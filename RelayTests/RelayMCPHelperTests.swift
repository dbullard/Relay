import XCTest
@testable import Relay

/// Starts the real helper, the way an AI app does, and talks to it.
@MainActor
final class RelayMCPHelperTests: XCTestCase {
    /// The helper running as an AI app's child, one message per line each way.
    private nonisolated final class Helper: @unchecked Sendable {
        private let process = Process()
        private let input = Pipe(), output = Pipe(), errors = Pipe()
        private let lock = NSLock()
        private var received = Data()

        init(socket: URL, relayID: String) throws {
            let app = Bundle(for: AIAccessController.self).bundleURL
            process.executableURL = app.appendingPathComponent("Contents/Helpers/relay-mcp")
            process.environment = ["RELAY_MCP_SOCKET": socket.path, "RELAY_MCP_RELAY_ID": relayID]
            (process.standardInput, process.standardOutput, process.standardError) = (input, output, errors)
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                self?.lock.withLock { self?.received.append(data) }
            }
            try process.run()
        }

        var lines: [String] {
            lock.withLock { String(decoding: received, as: UTF8.self) }.split(separator: "\n").map(String.init)
        }

        func send(_ json: String) { input.fileHandleForWriting.write(Data((json + "\n").utf8)) }

        /// The answer to the message with this id.
        func answer(_ id: Int, within seconds: TimeInterval = 10) async throws -> [String: Any] {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                for line in lines {
                    let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                    if message?["id"] as? Int == id { return try XCTUnwrap(message?["result"] as? [String: Any], line) }
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw NoAnswer()
        }

        func hangUp() { try? input.fileHandleForWriting.close() }

        func hasExited(within seconds: TimeInterval) async throws -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while process.isRunning, Date() < end { try await Task.sleep(for: .milliseconds(10)) }
            return !process.isRunning
        }

        var exitCode: Int32 { process.terminationStatus }
        func kill() { if process.isRunning { process.terminate() } }
    }

    private struct NoAnswer: Error {}

    private var folder = URL(fileURLWithPath: "/")
    private var socketURL: URL { folder.appendingPathComponent("ai.sock") }
    private var servers: [AIAccessServer] = []
    private var helpers: [Helper] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AI-\(UUID().uuidString.prefix(6))")
    }

    override func tearDown() async throws {
        helpers.forEach { $0.kill() }
        servers.forEach { $0.stop() }
        (helpers, servers) = ([], [])
        try? FileManager.default.removeItem(at: folder)
    }

    /// `relayID` names an app that isn't running, unless the test says otherwise.
    private func helper(relayID: String = "app.relay.Relay.not-running") throws -> Helper {
        let helper = try Helper(socket: socketURL, relayID: relayID)
        helpers.append(helper)
        return helper
    }

    private func serve(_ handler: @escaping @Sendable (AIAccessRequest) async -> AIAccessReply) throws {
        let server = AIAccessServer(socketURL: socketURL, relayBuild: "1", timeout: 60, handler: handler)
        servers.append(server)
        try server.start()
    }

    private static let new = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","#
        + #""io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"New App","version":"1"}}"#

    private static func call(_ id: Int, _ tool: String = "relay_status", _ arguments: String = "{}") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments),\#(new)}}"#
    }

    private func text(_ result: [String: Any]) throws -> String {
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return try XCTUnwrap(content.first?["text"] as? String)
    }

    private func checkTools(_ result: [String: Any]) throws {
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), Set(AIToolCatalog.tools.map(\.name)))
        for tool in tools {
            let hints = try XCTUnwrap(tool["annotations"] as? [String: Any])
            XCTAssertEqual(hints["readOnlyHint"] as? Bool, true)
            XCTAssertEqual(hints["openWorldHint"] as? Bool, false)
            XCTAssertEqual((tool["inputSchema"] as? [String: Any])?["type"] as? String, "object")
        }
    }

    func testANewAppCanListAndCallTools() async throws {
        try serve { .init(relayBuild: "1", resultJSON: #"{"tool":"\#($0.tool)","client":"\#($0.client)","arguments":\#($0.argumentsJSON)}"#) }
        let helper = try helper()
        helper.send(#"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{\#(Self.new)}}"#)
        let about = try await helper.answer(1)
        XCTAssertEqual(about["instructions"] as? String, AIToolCatalog.instructions)
        helper.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(Self.new)}}"#)
        try checkTools(await helper.answer(2))
        helper.send(Self.call(3, "get_tab", #"{"tab_id":"A 1"}"#))
        let result = try await helper.answer(3)
        XCTAssertEqual(try text(result), #"{"tool":"get_tab","client":"New App","arguments":{"tab_id":"A 1"}}"#)
        XCTAssertNotEqual(result["isError"] as? Bool, true)
    }

    func testAnOlderAppCanListAndCallTools() async throws {
        try serve { .init(relayBuild: "1", resultJSON: #"{"client":"\#($0.client)"}"#) }
        let helper = try helper()
        helper.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Old App","version":"1"}}}"#)
        let about = try await helper.answer(1)
        XCTAssertEqual(about["protocolVersion"] as? String, "2025-11-25")
        helper.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        helper.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        try checkTools(await helper.answer(2))
        helper.send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"relay_status"}}"#)
        let saidhelper = try await helper.answer(3)
        XCTAssertEqual(try text(saidhelper), #"{"client":"Old App"}"#)
    }

    func testToolsAreListedWithRelayClosed() async throws {
        let helper = try helper()
        helper.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(Self.new)}}"#)
        try checkTools(await helper.answer(1))
    }

    func testACallWithRelayClosedSaysSo() async throws {
        let closed = try helper()
        closed.send(Self.call(1))
        let result = try await closed.answer(1)
        XCTAssertEqual(try text(result), "Relay isn't open on this Mac. Open Relay and try again.")
        XCTAssertEqual(result["isError"] as? Bool, true)
        // Finder is always running.
        let off = try helper(relayID: "com.apple.finder")
        off.send(Self.call(1))
        let saidoff = try await off.answer(1)
        XCTAssertEqual(try text(saidoff), "AI Access is off. Turn it on in Relay > Settings > AI Access.")
    }

    func testRelaysOwnErrorsArePassedOn() async throws {
        try serve { _ in .init(relayBuild: "1", errorCode: "not_found", errorMessage: "No tab has that ID.") }
        let helper = try helper()
        helper.send(Self.call(1))
        let result = try await helper.answer(1)
        XCTAssertEqual(try text(result), "No tab has that ID.")
        XCTAssertEqual(result["isError"] as? Bool, true)
    }

    func testARelayOfAnotherVersionSaysItWasUpdated() async throws {
        try serve { _ in .init(version: 2, relayBuild: "9", resultJSON: "{}") }
        let helper = try helper()
        helper.send(Self.call(1))
        let saidhelper = try await helper.answer(1)
        XCTAssertEqual(try text(saidhelper), "Relay was updated. Quit and reopen your AI app.")
    }

    func testOnlyProtocolMessagesReachStdout() async throws {
        try serve { _ in .init(relayBuild: "1", resultJSON: "{}") }
        let helper = try helper()
        helper.send(Self.call(1))
        helper.send("not a message")
        helper.send(Self.call(2, "no_such_tool"))
        helper.send(Self.call(3))
        _ = try await helper.answer(3)
        helper.hangUp()
        _ = try await helper.hasExited(within: 5)
        for line in helper.lines {
            let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            XCTAssertEqual(message?["jsonrpc"] as? String, "2.0", line)
        }
    }

    func testItExitsWhenTheAIAppCloses() async throws {
        try serve { _ in
            try? await Task.sleep(for: .seconds(30))
            return .init(relayBuild: "1", resultJSON: "{}")
        }
        let idle = try helper(), busy = try helper()
        idle.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(Self.new)}}"#)
        busy.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(Self.new)}}"#)
        _ = try await idle.answer(1)
        _ = try await busy.answer(1)
        busy.send(Self.call(2))
        try await Task.sleep(for: .milliseconds(200))
        idle.hangUp()
        busy.hangUp()
        let idleExited = try await idle.hasExited(within: 1), busyExited = try await busy.hasExited(within: 1)
        XCTAssertTrue(idleExited)
        XCTAssertTrue(busyExited, "even while waiting for Relay")
        XCTAssertEqual(idle.exitCode, 0)
    }

    func testARelayThatStopsAnsweringDoesNotHang() async throws {
        try serve { _ in
            try? await Task.sleep(for: .seconds(60))
            return .init(relayBuild: "1", resultJSON: "{}")
        }
        let helper = try helper()
        helper.send(Self.call(1))
        // The helper gives up after 15 seconds. The rest is room for a busy Mac.
        let result = try await helper.answer(1, within: 60)
        XCTAssertEqual(try text(result), "Relay is busy. Try again in a moment.")
    }
}
