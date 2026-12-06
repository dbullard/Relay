import XCTest
@testable import Relay

/// A source that keeps failing must reach the "Source Unavailable" screen with Retry Now.
/// The connection loop used to reset the retry count at the start of every attempt, so the
/// count never passed 1 and the tile said "Reconnecting…" forever.
@MainActor
final class NDIReconnectRetryTests: XCTestCase {

    func test_connectedEvent_clearsRetryCountAfterFailures() async {
        let processor = NDIFrameProcessor()
        await processor.process(.failed("gone"))
        await processor.process(.failed("gone"))
        let info = NDIReceiverConnectionInfo(sourceName: "Feed", interfaceID: nil, resolution: CGSize(width: 1920, height: 1080), frameRate: 30)
        await processor.process(.connected(info))
        let snapshot = await processor.currentSnapshot()
        XCTAssertEqual(snapshot.retryCount, 0)
    }

    func test_connectionLoop_countsRetriesAcrossAttemptsUntilSourceUnavailable() async {
        let processor = NDIFrameProcessor()
        let attempts = AttemptCounter()
        let configuration = NDIReceiverConfiguration(
            sourceID: "missing-source",
            sourceName: "Missing",
            sourceURLAddress: nil,
            interfaceID: nil,
            qualityTier: .preview,
            fpsCap: 15,
            audioEnabled: false,
            preferLowLatency: true
        )

        let loop = Task.detached {
            await NDIReceiverController.runConnectionLoop(
                configuration: configuration,
                processor: processor,
                makeReceiver: { _ in
                    attempts.increment()
                    return FailingReceiver()
                },
                initialBackoffSeconds: 0.001
            )
        }

        // Wait for five failed attempts (bounded so a regression can't hang the suite).
        for _ in 0..<500 where attempts.value < 6 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        loop.cancel()
        await loop.value

        let snapshot = await processor.currentSnapshot()
        XCTAssertGreaterThanOrEqual(snapshot.retryCount, 4)
        let presentation = NDIErrorPresenter.presentation(
            for: snapshot.state,
            sourceName: "Missing",
            retryCount: snapshot.retryCount,
            onRetry: {}
        )
        XCTAssertEqual(presentation?.headline, "Source Unavailable")
        guard case .retryNow = presentation?.recoveryAction else {
            return XCTFail("Expected a Retry Now action")
        }
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// Emits connecting then failed, and ends, like a source that never answers.
private nonisolated final class FailingReceiver: NDISDKReceiving {
    let events: AsyncStream<NDIReceiverEvent>
    private let continuation: AsyncStream<NDIReceiverEvent>.Continuation

    init() {
        var captured: AsyncStream<NDIReceiverEvent>.Continuation!
        events = AsyncStream { captured = $0 }
        continuation = captured
    }

    func start() {
        continuation.yield(.connecting)
        continuation.yield(.failed("Source not found"))
        continuation.finish()
    }

    func stop() {
        continuation.finish()
    }
}
