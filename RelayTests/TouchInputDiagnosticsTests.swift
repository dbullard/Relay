import XCTest
@testable import Relay

final class TouchInputDiagnosticsTests: XCTestCase {
    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = TestDefaults.suiteName("TouchInputDiagnosticsTests")
        suite = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        TestDefaults.remove(suiteName)
        suite = nil
        super.tearDown()
    }

    func testDisabledByDefault() {
        XCTAssertFalse(TouchInputDiagnostics.isEnabled(defaults: suite))
    }

    func testEnabledWhenFlagSet() {
        suite.set(true, forKey: TouchInputDiagnostics.defaultsKey)
        XCTAssertTrue(TouchInputDiagnostics.isEnabled(defaults: suite))
    }
}
