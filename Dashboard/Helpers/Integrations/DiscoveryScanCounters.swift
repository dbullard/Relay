import Foundation

/// Thread-safe integer counters for cross-thread discovery-scan diagnostics.
///
/// UDP/TCP discovery services do socket I/O and packet parsing on background
/// GCD queues, but are `@MainActor` types. A GCD read-source event handler is
/// invoked directly by libdispatch on its target queue — it never actually
/// hops through the MainActor's executor, even when the closure is written
/// inline inside a `@MainActor` method. Counter increments made there were
/// racing against reads from `stop()`/`stopScan()` on the main actor. This
/// box lives outside actor isolation and serializes access on its own queue
/// so both sides can touch it safely without an async hop.
final class DiscoveryScanCounters {
    private let queue = DispatchQueue(label: "DiscoveryScanCounters")
    private var values: [String: Int] = [:]

    func increment(_ key: String, by amount: Int = 1) {
        queue.sync { values[key, default: 0] += amount }
    }

    func value(_ key: String) -> Int {
        queue.sync { values[key, default: 0] }
    }

    func reset() {
        queue.sync { values.removeAll() }
    }
}

/// Runs a probe's completion exactly once. A TCP probe can end several ways that each want
/// to finish it (reply, error, timeout, and the `.cancelled` that follows cleaning up the
/// connection); each finish frees a slot in the sweep's concurrency semaphore, so calling it
/// twice would let more probes run at once than the sweep allows.
nonisolated final class ProbeCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var hasFired = false
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    func fire() {
        lock.lock()
        let shouldRun = !hasFired
        hasFired = true
        lock.unlock()
        if shouldRun { action() }
    }
}
