import Combine
import XCTest
@testable import Relay

/// Pausing the ticker (the canvas size window does, so views stop redrawing) must not stop
/// automation: Time triggers and wireless polling run off `automationPublisher`.
final class SharedSecondTickerPauseTests: XCTestCase {
    private var cancellables: Set<AnyCancellable> = []

    override func tearDown() {
        cancellables = []
        super.tearDown()
    }

    func testPauseStopsViewTicksButNotAutomationTicks() {
        let source = PassthroughSubject<Date, Never>()
        let ticker = SharedSecondTicker(source: source.eraseToAnyPublisher())
        var viewTicks: [Date] = []
        var automationTicks: [Date] = []
        ticker.publisher.sink { viewTicks.append($0) }.store(in: &cancellables)
        ticker.automationPublisher.sink { automationTicks.append($0) }.store(in: &cancellables)

        let t0 = Date(timeIntervalSinceReferenceDate: 100)
        source.send(t0)
        ticker.setPaused(true)
        source.send(t0.addingTimeInterval(1))
        source.send(t0.addingTimeInterval(2))
        XCTAssertEqual(viewTicks, [t0], "no view ticks while paused")
        ticker.setPaused(false)
        source.send(t0.addingTimeInterval(3))

        XCTAssertEqual(viewTicks.last, t0.addingTimeInterval(3))
        XCTAssertEqual(automationTicks, (0...3).map { t0.addingTimeInterval(Double($0)) })
    }
}
