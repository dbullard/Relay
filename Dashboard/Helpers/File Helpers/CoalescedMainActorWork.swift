import Foundation

/// Runs main-thread work once after a burst of requests instead of on every request.
///
/// Each `schedule` call pushes the run back by `delay`, but never more than `maximumDelay`
/// past the first request of the burst, so continuous editing (a slider drag, steady typing)
/// still gets a run every `maximumDelay`. `flush()` runs pending work right away, for callers
/// that need it done first (saving, replacing the document).
@MainActor
final class CoalescedMainActorWork {
    let delay: TimeInterval
    let maximumDelay: TimeInterval

    private var work: (() -> Void)?
    private var pendingTask: Task<Void, Never>?
    private var burstStartedAt: Date?

    init(delay: TimeInterval, maximumDelay: TimeInterval) {
        self.delay = max(0, delay)
        self.maximumDelay = max(self.delay, maximumDelay)
    }

    var hasPendingWork: Bool { work != nil }

    /// Replaces any pending work with `work` and (re)starts the wait.
    func schedule(now: Date = Date(), _ work: @escaping () -> Void) {
        self.work = work
        let startedAt = burstStartedAt ?? now
        burstStartedAt = startedAt
        let wait = Self.wait(delay: delay, maximumDelay: maximumDelay, burstStartedAt: startedAt, now: now)

        pendingTask?.cancel()
        pendingTask = Task { [weak self] in
            if wait > 0 {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Runs the pending work now, if there is any.
    func flush() {
        pendingTask?.cancel()
        pendingTask = nil
        burstStartedAt = nil
        guard let work else { return }
        self.work = nil
        work()
    }

    /// Drops the pending work without running it.
    func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
        burstStartedAt = nil
        work = nil
    }

    /// Seconds to wait before running: `delay`, cut short so the run lands no later
    /// than `maximumDelay` after the burst started.
    nonisolated static func wait(
        delay: TimeInterval,
        maximumDelay: TimeInterval,
        burstStartedAt: Date,
        now: Date
    ) -> TimeInterval {
        let deadline = burstStartedAt.addingTimeInterval(maximumDelay)
        return max(0, min(delay, deadline.timeIntervalSince(now)))
    }
}
