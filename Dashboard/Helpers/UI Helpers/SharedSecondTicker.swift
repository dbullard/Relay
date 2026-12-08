import Combine
import Foundation
import SwiftUI

/// One tick a second for the whole app, on the whole second.
///
/// Clocks, countdowns, status-badge ages and meters all tick on the same instant, so
/// the window does one update pass a second instead of one per timer, each at its
/// own phase.
final class SharedSecondTicker {
    static let shared = SharedSecondTicker()

    @Published private var isPaused: Bool = false
    private let source: AnyPublisher<Date, Never>

    /// Ticks for views; stops while paused.
    lazy var publisher: AnyPublisher<Date, Never> = {
        source
            .combineLatest($isPaused)
            .filter { _, paused in !paused }
            .map { date, _ in date }
            .eraseToAnyPublisher()
    }()

    /// The same ticks, never paused: Time triggers and wireless polling must keep running
    /// while a window that pauses the view ticks is open.
    var automationPublisher: AnyPublisher<Date, Never> { source }

    init(source: AnyPublisher<Date, Never> = WholeSecondTimer.publisher()) {
        self.source = source
    }

    /// Pauses view ticks only (see `automationPublisher`).
    func setPaused(_ paused: Bool) {
        isPaused = paused
    }
}

/// A repeating one-second main-thread timer whose ticks land on whole seconds.
enum WholeSecondTimer {
    /// The next whole second strictly after `date`.
    static func nextWholeSecond(after date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate + 1).rounded(.down))
    }

    /// Shared among subscribers; the timer runs while anyone is subscribed.
    static func publisher() -> AnyPublisher<Date, Never> {
        WholeSecondTimerPublisher().share().eraseToAnyPublisher()
    }
}

/// Emits the time from a `Timer` scheduled on the main run loop (common modes) at the
/// next whole second, repeating every second. NSTimer schedules repeats from its first
/// fire date, so the ticks don't drift off the whole second.
private struct WholeSecondTimerPublisher: Publisher {
    typealias Output = Date
    typealias Failure = Never

    func receive<S: Subscriber>(subscriber: S) where S.Input == Date, S.Failure == Never {
        subscriber.receive(subscription: Subscription(subscriber: subscriber))
    }

    private final class Subscription<S: Subscriber>: Combine.Subscription where S.Input == Date, S.Failure == Never {
        private var subscriber: S?
        private var timer: Timer?

        init(subscriber: S) {
            self.subscriber = subscriber
        }

        func request(_ demand: Subscribers.Demand) {
            guard timer == nil, demand > 0 else { return }
            let timer = Timer(
                fire: WholeSecondTimer.nextWholeSecond(after: Date()),
                interval: 1,
                repeats: true
            ) { [weak self] _ in
                _ = self?.subscriber?.receive(Date())
            }
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func cancel() {
            // A timer must be invalidated on the run loop thread it was added to.
            let timer = self.timer
            self.timer = nil
            subscriber = nil
            if Thread.isMainThread {
                timer?.invalidate()
            } else {
                DispatchQueue.main.async { timer?.invalidate() }
            }
        }
    }
}

extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    /// Once a second, on the whole second, in step with `SharedSecondTicker`.
    /// `.periodic(from: .now, by: 1)` starts each view at its own phase instead, so a
    /// window with many of them redraws many times a second.
    static var wholeSeconds: PeriodicTimelineSchedule {
        .periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)
    }
}
