import XCTest
@testable import Relay

/// The private connection between the helper and Relay, in a folder of its own.
@MainActor
final class AIAccessServerTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private var socketURL: URL { folder.appendingPathComponent("ai.sock") }
    private var servers: [AIAccessServer] = []
    private var suite = ""

    override func setUp() async throws {
        // Short, because a socket's path may be 103 bytes at most.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AI-\(UUID().uuidString.prefix(6))")
        suite = "AIAccessServerTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        servers = []
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func server(timeout: TimeInterval = 10, _ handler: @escaping @Sendable (AIAccessRequest) async -> AIAccessReply = {
        .init(relayBuild: "1", resultJSON: #"{"tool":"\#($0.tool)"}"#)
    }) -> AIAccessServer {
        let server = AIAccessServer(socketURL: socketURL, relayBuild: "1", timeout: timeout, handler: handler)
        servers.append(server)
        return server
    }

    private nonisolated static func line(_ tool: String = "list_tabs", version: Int = 1) -> Data {
        let request = AIAccessRequest(version: version, helperBuild: "1", client: "Test", tool: tool, argumentsJSON: "{}")
        return ((try? JSONEncoder().encode(request)) ?? Data()) + [0x0A]
    }

    private nonisolated static func connect(_ url: URL) -> Int32? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard AIAccessSocket.withAddress(url.path, { Darwin.connect(descriptor, $0, $1) }) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Everything until the other side hangs up.
    private nonisolated static func read(_ descriptor: Int32) -> Data {
        var all = Data(), buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return all }
            all.append(contentsOf: buffer[..<count])
        }
    }

    /// Nil when it was hung up on.
    private nonisolated static func send(_ data: Data, to url: URL) async -> AIAccessReply? {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                guard let descriptor = connect(url) else { return done.resume(returning: nil) }
                defer { close(descriptor) }
                _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
                done.resume(returning: try? JSONDecoder().decode(AIAccessReply.self, from: read(descriptor)))
            }
        }
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    // MARK: The socket

    func testARequestGetsOneReply() async throws {
        try server().start()
        let reply = await Self.send(Self.line(), to: socketURL)
        XCTAssertEqual(reply?.resultJSON, #"{"tool":"list_tabs"}"#)
    }

    func testALongReplyArrivesWhole() async throws {
        let long = String(repeating: "x", count: 200_000)
        try server { _ in .init(relayBuild: "1", resultJSON: long) }.start()
        let reply = await Self.send(Self.line(), to: socketURL)
        XCTAssertEqual(reply?.resultJSON?.count, 200_000)
    }

    func testTheSocketIsPrivateToThisUser() throws {
        try server().start()
        XCTAssertEqual(try mode(socketURL), 0o600)
        XCTAssertEqual(try mode(folder), 0o700)
    }

    func testASecondCopyLeavesTheFirstAlone() async throws {
        try server { _ in .init(relayBuild: "first") }.start()
        let second = server()
        XCTAssertThrowsError(try second.start()) { XCTAssertEqual($0 as? AIAccessServerError, .anotherCopyIsRunning) }
        second.stop()
        let reply = await Self.send(Self.line(), to: socketURL)
        XCTAssertEqual(reply?.relayBuild, "first")
    }

    func testALeftoverSocketIsReplaced() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let left = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertEqual(AIAccessSocket.withAddress(socketURL.path) { Darwin.bind(left, $0, $1) }, 0)
        close(left)
        try server().start()
        let reply = await Self.send(Self.line(), to: socketURL)
        XCTAssertNotNil(reply)
    }

    func testTurningItOffRemovesTheSocketAndClosesConnections() async throws {
        let server = server()
        try server.start()
        let open = try XCTUnwrap(Self.connect(socketURL))
        defer { close(open) }
        try await Task.sleep(for: .milliseconds(50))
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))
        let heard = await Task.detached { Self.read(open) }.value
        XCTAssertEqual(heard, Data(), "hung up without a word")
        try server.start()
        let reply = await Self.send(Self.line(), to: socketURL)
        XCTAssertNotNil(reply, "on again")
    }

    func testOversizedSlowAndBrokenRequestsAreDropped() async throws {
        try server(timeout: 0.3).start()
        let oversized = await Self.send(Data(repeating: 0x61, count: AIAccessSocket.maxRequestBytes + 10), to: socketURL)
        XCTAssertNil(oversized)
        let broken = await Self.send(Data("not json\n".utf8), to: socketURL)
        XCTAssertNil(broken)
        let start = ContinuousClock.now
        let slow = await Self.send(Data("{".utf8), to: socketURL)
        XCTAssertNil(slow)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        let reply = await Self.send(Self.line(), to: socketURL)
        XCTAssertNotNil(reply, "still answering")
    }

    func testAnAnswerThatTakesTooLongSaysRelayIsBusy() async throws {
        try server(timeout: 0.3) { _ in
            try? await Task.sleep(for: .seconds(1))
            return .init(relayBuild: "1", resultJSON: "{}")
        }.start()
        let reply = await Self.send(Self.line(), to: socketURL)
        XCTAssertEqual(reply?.errorMessage, "Relay is busy. Try again in a moment.")
        try await Task.sleep(for: .seconds(1))
    }

    func testOneQuestionIsAnsweredAtATimeAndTooManyAreTurnedAway() async throws {
        actor Count {
            var now = 0, most = 0, total = 0
            func begin() { now += 1; most = max(most, now); total += 1 }
            func end() { now -= 1 }
        }
        let count = Count()
        try server(timeout: 5) { _ in
            await count.begin()
            try? await Task.sleep(for: .milliseconds(100))
            await count.end()
            return .init(relayBuild: "1", resultJSON: "{}")
        }.start()
        let url = socketURL
        let replies = await withTaskGroup(of: AIAccessReply?.self) { group in
            for _ in 0..<15 { group.addTask { await Self.send(Self.line(), to: url) } }
            return await group.reduce(into: [AIAccessReply?]()) { $0.append($1) }
        }
        let (most, total) = await (count.most, count.total)
        XCTAssertEqual(most, 1)
        XCTAssertEqual(total, replies.filter { $0?.resultJSON != nil }.count)
        XCTAssertEqual(replies.filter { $0?.errorCode == "busy" }.count, 15 - total)
        XCTAssertGreaterThanOrEqual(total, AIAccessServer.mostConnections)
        XCTAssertLessThan(total, 15)
    }

    func testAPathThatIsTooLongSaysSo() {
        let server = AIAccessServer(socketURL: folder.appendingPathComponent(String(repeating: "a", count: 120))) { _ in .init(relayBuild: "") }
        XCTAssertThrowsError(try server.start()) { XCTAssertEqual($0 as? AIAccessServerError, .pathTooLong) }
    }

    // MARK: The controller

    private struct Source: AIFactsSource {
        func facts(policy: AIAccessPolicy, parts: Set<AIFactsPart>) -> AIFacts { AIFactsFixture.facts(policy, parts: parts) }
    }

    private func controller(isLive: Bool = false, clock: @escaping () -> Date = Date.init) throws -> AIAccessController {
        AIAccessController(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), socketURL: socketURL, source: Source(), history: nil,
                           clock: clock, isLive: { isLive })
    }

    private func request(_ tool: String, _ arguments: String = "{}", client: String = "Test") -> AIAccessRequest {
        .init(helperBuild: "1", client: client, tool: tool, argumentsJSON: arguments)
    }

    func testLiveModeLowersTheRate() async throws {
        var now = Date()
        let controller = try controller(isLive: true, clock: { now })
        for _ in 0..<30 {
            let reply = await controller.answer(request("relay_status"))
            XCTAssertNil(reply.errorCode)
        }
        let refused = await controller.answer(request("relay_status"))
        XCTAssertEqual(refused.errorMessage, "Relay is in Live Mode, so it answers more slowly. Try again in a minute.")
        now += 61
        let later = await controller.answer(request("relay_status"))
        XCTAssertNil(later.errorCode)
    }

    func testActivityRecordsTheAskAndNotTheAnswer() async throws {
        let controller = try controller()
        _ = await controller.answer(request("search_variables", #"{"query":"cue"}"#, client: "Claude\n" + String(repeating: "x", count: 90)))
        _ = await controller.answer(request("explain_trigger", #"{"id":"\#(AIFactsFixture.overview)"}"#, client: ""))
        _ = await controller.answer(request("press_button"))
        XCTAssertEqual(controller.activity.map(\.tool), ["press_button", "explain_trigger", "search_variables"], "newest first")
        let search = try XCTUnwrap(controller.activity.last)
        XCTAssertEqual(search.subject, "cue")
        XCTAssertEqual(search.client.count, 60)
        XCTAssertTrue(search.client.hasPrefix("Claude x"))
        XCTAssertGreaterThan(search.bytes, 0)
        XCTAssertEqual(search.outcome, "answered")
        XCTAssertFalse("\(controller.activity)".contains("cue_count"), "the answer isn't kept")
        XCTAssertEqual(controller.activity[1].subject, "All mics")
        XCTAssertEqual(controller.activity[1].client, "An AI app")
        XCTAssertEqual(controller.activity[0].outcome, "Relay has no tool called press_button.")
    }

    func testAnEarlierVersionGetsAClearMessage() async throws {
        var old = request("list_tabs")
        old.version = 0
        let reply = await (try controller()).answer(old)
        XCTAssertEqual(reply.errorMessage, "Relay was updated. Quit and reopen your AI app.")
    }

    func testTheSwitchOpensAndClosesTheSocket() async throws {
        let controller = try controller()
        controller.start()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path), "off to start with")
        controller.isOn = true
        XCTAssertNil(controller.problem)
        let reply = await Self.send(Self.line("relay_status"), to: socketURL)
        XCTAssertTrue(reply?.resultJSON?.contains("live_mode") == true)
        let second = try self.controller()
        second.start()
        XCTAssertTrue(second.problem?.contains("Another copy") == true)
        controller.isOn = false
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))
    }

    /// A switch turned on applies to the very next question.
    func testThePolicyIsTheOneSetNow() async throws {
        let controller = try controller()
        let before = await controller.answer(request("list_devices"))
        XCTAssertFalse(before.resultJSON?.contains("192.0.2.77") == true)
        controller.policy.showsAddresses = true
        let after = await controller.answer(request("list_devices"))
        XCTAssertTrue(after.resultJSON?.contains("192.0.2.77") == true)
    }

    func testUnitTestsAndCaptureRunsNeverOpenTheRealSocket() {
        XCTAssertNil(AIAccessController.liveSocketURL(), "this is a unit test")
        XCTAssertNil(AIAccessController.liveSocketURL(environment: [:], arguments: ["Relay", "-RelayTutorialCapture"]))
        XCTAssertEqual(AIAccessController.liveSocketURL(environment: [:], arguments: ["Relay"])?.lastPathComponent, "ai-access.sock")
        XCTAssertNoThrow(AIAccessController.shared.start())
    }
}
