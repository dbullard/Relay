import XCTest
@testable import Relay

/// `effectiveShureChannelCount` is what every tile, menu, automation node and shared value
/// uses for a Shure device's channels.
final class ShureChannelCountTests: XCTestCase {
    private func count(model: String?, name: String = "Device") -> Int {
        var config = ExternalDeviceConfig(name: name, kind: .shureWireless, host: "", port: 2202)
        config.shureModelIdentifier = model
        return config.effectiveShureChannelCount
    }

    func testPSM900HasOneChannel() {
        XCTAssertEqual(count(model: "PSM900"), 1)
        XCTAssertEqual(count(model: nil, name: "PSM 900"), 1)
        XCTAssertEqual(count(model: nil, name: "Drums PSM900"), 1)
    }

    func testP10TStillHasTwoChannels() {
        XCTAssertEqual(count(model: "P10T"), 2)
        XCTAssertEqual(count(model: "P10T", name: "PSM 900 spare"), 2)
    }

    /// The count agrees with the model list for every model Relay knows.
    func testCountMatchesEveryModelsFixedCount() {
        for model in ShureNetworkModel.allCases {
            XCTAssertEqual(count(model: model.rawValue), model.channelCount, model.rawValue)
        }
    }
}
