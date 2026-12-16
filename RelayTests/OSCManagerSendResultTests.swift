import XCTest
@testable import Relay

/// Button tiles show "Done" or a failure from `OSCManager.send`'s result, so a message
/// that can never leave the app must report false instead of failing silently.
final class OSCManagerSendResultTests: XCTestCase {
    func testSendRejectsAnAddressWithoutLeadingSlash() {
        let sent = OSCManager.shared.send(
            to: OSCEndpoint(host: "127.0.0.1", port: 9),
            message: OSCMessage(address: "cue/go", args: [])
        )
        XCTAssertFalse(sent)
    }

    func testSendRejectsAMissingHost() {
        let sent = OSCManager.shared.send(
            to: OSCEndpoint(host: "  ", port: 9),
            message: OSCMessage(address: "/cue/go", args: [])
        )
        XCTAssertFalse(sent)
    }

    func testSendRejectsPortZero() {
        let sent = OSCManager.shared.send(
            to: OSCEndpoint(host: "127.0.0.1", port: 0),
            message: OSCMessage(address: "/cue/go", args: [])
        )
        XCTAssertFalse(sent)
    }

    func testSendAcceptsAValidMessage() {
        // Port 9 is the discard service; UDP gives no delivery confirmation either way.
        let sent = OSCManager.shared.send(
            to: OSCEndpoint(host: "127.0.0.1", port: 9),
            message: OSCMessage(address: "/cue/go", args: [])
        )
        XCTAssertTrue(sent)
    }

    /// Two devices that refuse Relay's OSC (their app is closed, say) used to keep the Mac's
    /// shared network queue spinning, which held up messages on Relay's other connections.
    func testDevicesThatRefuseOSCDontKeepTheNetworkQueueBusy() async throws {
        for port: UInt16 in [11, 12] { // Nothing listens here, and no other test uses them.
            XCTAssertTrue(OSCManager.shared.send(
                to: OSCEndpoint(host: "127.0.0.1", port: port),
                message: OSCMessage(address: "/cue/go", args: [])
            ))
        }
        try await Task.sleep(nanoseconds: 300_000_000)

        // Spinning uses a whole core all the time, so one calm moment is enough to pass.
        var calmest = Double.infinity
        for _ in 0..<10 where calmest > 0.5 {
            let cpu = Self.cpuSeconds(), started = Date()
            try await Task.sleep(nanoseconds: 200_000_000)
            calmest = min(calmest, (Self.cpuSeconds() - cpu) / Date().timeIntervalSince(started))
        }
        XCTAssertLessThan(calmest, 0.5, "cores in use, at the calmest moment")
    }

    /// Processor time this process has used, on every thread.
    private static func cpuSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1_000_000_000
    }
}
