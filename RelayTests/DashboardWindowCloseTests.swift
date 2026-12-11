#if os(macOS)
import AppKit
import XCTest
@testable import Relay

/// ⌘W reaches the dashboard's close path from every window of the app. Only the
/// dashboard window (or a sheet or panel on it) should ask to save the dashboard;
/// pressed in the Variables window, ⌘W closes the Variables window.
@MainActor
final class DashboardWindowCloseTests: XCTestCase {
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        return window
    }

    private func trackedCoordinator(for dashboard: NSWindow) -> (DashboardWindowCloseCoordinator, WindowCloseInterceptor.Coordinator) {
        let coordinator = DashboardWindowCloseCoordinator()
        let interceptor = WindowCloseInterceptor.Coordinator(
            coordinator: coordinator,
            shouldInterceptClose: { false },
            onAttemptClose: { _ in }
        )
        interceptor.attach(to: dashboard)
        return (coordinator, interceptor)
    }

    func test_closeRequest_fromAnotherWindow_isNotTheDashboards() {
        let dashboard = makeWindow()
        let variables = makeWindow()
        let (coordinator, interceptor) = trackedCoordinator(for: dashboard)

        XCTAssertTrue(coordinator.isDashboardWindow(dashboard))
        XCTAssertFalse(coordinator.isDashboardWindow(variables))
        withExtendedLifetime(interceptor) {}
    }

    func test_closeRequest_fromAWindowOnTheDashboard_isTheDashboards() {
        let dashboard = makeWindow()
        let panel = makeWindow()
        dashboard.addChildWindow(panel, ordered: .above)
        let (coordinator, interceptor) = trackedCoordinator(for: dashboard)

        XCTAssertTrue(coordinator.isDashboardWindow(panel))
        dashboard.removeChildWindow(panel)
        withExtendedLifetime(interceptor) {}
    }

    func test_closeRequest_withNoWindowOrBeforeTracking_staysTheDashboards() {
        let coordinator = DashboardWindowCloseCoordinator()

        XCTAssertTrue(coordinator.isDashboardWindow(nil))
        XCTAssertTrue(coordinator.isDashboardWindow(makeWindow()))
    }
}
#endif
