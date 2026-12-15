import XCTest
@testable import Relay

@MainActor
final class CompanionCommandQueueTests: XCTestCase {
    private let booth = CompanionEndpoint(host: "192.0.2.10")
    private let stage = CompanionEndpoint(host: "192.0.2.11")
    private let button = CompanionLocation(page: 1, row: 0, column: 3)

    /// Answers requests to `host` only once opened, so a test decides when Companion replies.
    private actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
    }

    func testCommandsReachOneCompanionInOrder() async {
        let stub = CompanionTestStub { request in
            // The first answer is slower than the second would be.
            if request.url?.path.contains("custom-variable") == true { try await Task.sleep(for: .milliseconds(50)) }
            return (200, "ok")
        }
        let queue = CompanionCommandQueue(client: stub.client)
        let set = queue.send(.setCustomVariable(name: "stage_msg", value: "Hi"), to: booth)
        let press = queue.send(.press(button), to: booth)
        _ = await press.value
        _ = await set.value
        XCTAssertEqual(stub.paths, ["/api/custom-variable/stage_msg/value", "/api/location/1/0/3/press"])
    }

    func testASecondCommandWaitsForTheFirstAnswer() async {
        let gate = Gate()
        let stub = CompanionTestStub { _ in await gate.wait(); return (200, "ok") }
        let queue = CompanionCommandQueue(client: stub.client)
        let first = queue.send(.press(button), to: booth)
        let second = queue.send(.up(button), to: booth)
        while stub.requests.isEmpty { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(stub.requests.count, 1)
        await gate.open()
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(stub.requests.count, 2)
    }

    func testTwoCompanionsDoNotWaitForEachOther() async {
        let gate = Gate()
        let stub = CompanionTestStub { request in
            if request.url?.host == "192.0.2.10" { await gate.wait() }
            return (200, "ok")
        }
        let queue = CompanionCommandQueue(client: stub.client)
        let stuck = queue.send(.press(button), to: booth)
        let other = await queue.send(.press(button), to: stage).value
        XCTAssertNil(other.companionError)
        await gate.open()
        _ = await stuck.value
    }

    func testCommandsWaitingBehindAFrozenCompanionAreDropped() async {
        let gate = Gate()
        let clock = Clock()
        let stub = CompanionTestStub { _ in await gate.wait(); throw URLError(.timedOut) }
        let queue = CompanionCommandQueue(client: stub.client, now: { clock.now })
        let first = queue.send(.press(button), to: booth)
        let waiting = (0..<5).map { _ in queue.send(.press(button), to: booth) }
        while stub.requests.isEmpty { await Task.yield() }

        clock.now += 2.1
        await gate.open()

        let firstResult = await first.value
        XCTAssertEqual(firstResult.companionError, .noAnswer)
        for task in waiting {
            let result = await task.value
            XCTAssertEqual(result.companionError, .expired)
        }
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testAPressAfterCompanionReturnsIsSent() async {
        let clock = Clock()
        let stub = CompanionTestStub { [clock] _ in
            // Only the first request finds Companion frozen.
            let frozen = await MainActor.run { clock.now == Date(timeIntervalSinceReferenceDate: 0) }
            if frozen {
                await MainActor.run { clock.now += 2.1 }
                throw URLError(.timedOut)
            }
            return (200, "ok")
        }
        let queue = CompanionCommandQueue(client: stub.client, now: { clock.now })
        _ = await queue.send(.press(button), to: booth).value
        let later = await queue.send(.press(button), to: booth).value
        XCTAssertNil(later.companionError)
        XCTAssertEqual(stub.requests.count, 2)
    }

    /// Dropping it would leave the button held down in Companion.
    func testALateReleaseOfAHeldButtonIsStillSent() async {
        let clock = Clock()
        let stub = CompanionTestStub { [clock] request in
            if request.url?.path.hasSuffix("press") == true {
                await MainActor.run { clock.now += 2.1 }
                throw URLError(.timedOut)
            }
            return (200, "ok")
        }
        let queue = CompanionCommandQueue(client: stub.client, now: { clock.now })
        _ = await queue.send(.down(button), to: booth).value
        _ = queue.send(.press(CompanionLocation(page: 9, row: 0, column: 0)), to: booth)
        let heldRelease = queue.send(.up(button), to: booth)
        let otherRelease = queue.send(.up(CompanionLocation(page: 5, row: 0, column: 0)), to: booth)
        let held = await heldRelease.value
        let other = await otherRelease.value
        XCTAssertNil(held.companionError)
        XCTAssertEqual(other.companionError, .expired)
        XCTAssertEqual(stub.paths.last, "/api/location/1/0/3/up")
    }

    /// Companion holds a pressed button down for 20 ms. It answers "ok" to another press of
    /// that button meanwhile, but ignores it.
    func testTwoQuickPressesOfOneButtonBothCount() async {
        let companion = PressHoldingCompanion()
        let stub = CompanionTestStub { request in
            companion.receive(request.url?.path ?? "")
            return (200, "ok")
        }
        let queue = CompanionCommandQueue(client: stub.client)
        let here = CompanionEndpoint(host: "192.0.2.10")
        let spot = CompanionLocation(page: 1, row: 0, column: 3)
        let sends = [CompanionCommand.press(spot), .press(spot), .down(spot)].map { queue.send($0, to: here) }
        for send in sends { _ = await send.value }
        XCTAssertEqual(companion.counted, 3)
    }

    func testPressesOfDifferentButtonsDoNotWait() async {
        let companion = PressHoldingCompanion()
        let stub = CompanionTestStub { request in
            companion.receive(request.url?.path ?? "")
            return (200, "ok")
        }
        var pauses = 0
        let queue = CompanionCommandQueue(client: stub.client, pause: { _ in pauses += 1 })
        let here = CompanionEndpoint(host: "192.0.2.10")
        for column in 0..<3 {
            _ = await queue.send(.press(CompanionLocation(page: 1, row: 0, column: column)), to: here).value
        }
        XCTAssertEqual(companion.counted, 3)
        XCTAssertEqual(pauses, 0)
    }
}

/// Ignores anything sent to a button within 20 ms of pressing it, as Companion 5.1.3 does.
private final class PressHoldingCompanion: @unchecked Sendable {
    private let lock = NSLock()
    private var heldUntil: [String: ContinuousClock.Instant] = [:]
    private(set) var counted = 0

    func receive(_ path: String) {
        lock.withLock {
            let button = (path as NSString).deletingLastPathComponent
            let now = ContinuousClock.now
            if let until = heldUntil[button], now < until { return }
            counted += 1
            if path.hasSuffix("/press") { heldUntil[button] = now + .milliseconds(20) }
        }
    }
}
