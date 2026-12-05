import XCTest
@testable import Relay

final class SparkleUpdaterStartTests: XCTestCase {
    func testTheUpdaterStartsOnANormalLaunch() {
        XCTAssertTrue(RelayDashboardApp.shouldStartUpdater(environment: [:]))
        XCTAssertTrue(RelayDashboardApp.shouldStartUpdater(environment: ["HOME": "/Users/someone"]))
    }

    func testTheUpdaterDoesNotStartInsideATestHost() {
        for key in ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"] {
            XCTAssertFalse(RelayDashboardApp.shouldStartUpdater(environment: [key: "x"]), key)
        }
    }

    func testThisTestRunDidNotStartTheUpdater() {
        XCTAssertFalse(RelayDashboardApp.shouldStartUpdater())
    }
}
