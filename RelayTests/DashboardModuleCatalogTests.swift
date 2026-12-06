import XCTest
@testable import Relay

final class DashboardModuleCatalogTests: XCTestCase {

    func test_ndiModule_isAvailableInCatalogAndMarkedPreview() {
        let items = DashboardModuleCatalog.all(
            initialPerson: nil,
            tileID: UUID(),
            ndiModuleCount: 0
        )

        let ndiItem = items.first { $0.id == "ndi" }

        XCTAssertNotNil(ndiItem)
        XCTAssertEqual(ndiItem?.title, "NDI® Feed")
        XCTAssertTrue(ndiItem?.isPreview == true)
    }

    func test_resolumeModule_isInCatalogAndMarkedPreview() {
        let items = DashboardModuleCatalog.all(initialPerson: nil, tileID: UUID(), ndiModuleCount: 0)
        let item = items.first { $0.id == "resolume" }

        XCTAssertNotNil(item)
        XCTAssertEqual(item?.title, "Resolume")
        XCTAssertEqual(item?.category, .videoPlayback)
        XCTAssertTrue(item?.isPreview == true)
    }
}
