import XCTest
@testable import Relay

final class OnboardingWizardControllerTests: XCTestCase {

    // MARK: Steps

    func test_start_presentsThreeSteps() {
        let controller = OnboardingWizardController()

        controller.start()

        XCTAssertTrue(controller.isPresented)
        XCTAssertEqual(controller.step, .services)
        XCTAssertEqual(controller.activeSteps, [.services, .devices, .build])
        XCTAssertTrue(controller.isFirstStep)
        XCTAssertFalse(controller.isLastStep)
    }

    func test_start_resetsBuildChoicesFromPreviousRun() {
        let controller = OnboardingWizardController()
        controller.start()
        controller.selectedStarterIDs = ["pcoRundown"]
        controller.excludedSetupKeys = ["device:abc"]
        controller.dashboardName = "Sunday"
        controller.canvasChoice = .uhd
        controller.hasSeededStarterTiles = true
        controller.next()
        controller.next()

        controller.start()

        XCTAssertEqual(controller.step, .services)
        XCTAssertTrue(controller.selectedStarterIDs.isEmpty)
        XCTAssertTrue(controller.excludedSetupKeys.isEmpty)
        XCTAssertEqual(controller.dashboardName, "Tab 1")
        XCTAssertEqual(controller.canvasChoice, .thisDisplay)
        XCTAssertFalse(controller.hasSeededStarterTiles)
    }

    func test_next_advancesInOrder_andStopsOnBuild() {
        let controller = OnboardingWizardController()
        controller.start()

        controller.next()
        XCTAssertEqual(controller.step, .devices)
        XCTAssertTrue(controller.isMovingForward)

        controller.next()
        XCTAssertEqual(controller.step, .build)
        XCTAssertTrue(controller.isLastStep)

        // Finishing is Create Dashboard's job; Continue past the end does nothing.
        controller.next()
        XCTAssertEqual(controller.step, .build)
        XCTAssertTrue(controller.isPresented)
    }

    func test_back_returnsToPreviousStep_andStopsOnServices() {
        let controller = OnboardingWizardController()
        controller.start()
        controller.next()
        controller.next()

        controller.back()
        XCTAssertEqual(controller.step, .devices)
        XCTAssertFalse(controller.isMovingForward)

        controller.back()
        XCTAssertEqual(controller.step, .services)

        controller.back()
        XCTAssertEqual(controller.step, .services)
    }

    func test_back_keepsBuildChoices() {
        let controller = OnboardingWizardController()
        controller.start()
        controller.next()
        controller.next()
        controller.selectedStarterIDs = ["clock"]
        controller.dashboardName = "Sunday"

        controller.back()
        controller.next()

        XCTAssertEqual(controller.selectedStarterIDs, ["clock"])
        XCTAssertEqual(controller.dashboardName, "Sunday")
    }

    /// The step rail opens any step, and the slide direction follows the jump.
    func test_goTo_jumpsEitherWay_andSetsDirection() {
        let controller = OnboardingWizardController()
        controller.start()

        controller.go(to: .build)
        XCTAssertEqual(controller.step, .build)
        XCTAssertTrue(controller.isMovingForward)
        XCTAssertTrue(controller.isLastStep)

        controller.go(to: .services)
        XCTAssertEqual(controller.step, .services)
        XCTAssertFalse(controller.isMovingForward)

        controller.go(to: .services)
        XCTAssertEqual(controller.step, .services)
        XCTAssertFalse(controller.isMovingForward, "Selecting the current step changes nothing")
    }

    func test_stop_dismisses() {
        let controller = OnboardingWizardController()
        controller.start()

        controller.stop()

        XCTAssertFalse(controller.isPresented)
    }

    // MARK: Canvas choice

    func test_canvasChoice_sizes() {
        let screen = CGSize(width: 2560, height: 1440)
        XCTAssertEqual(OnboardingCanvasChoice.thisDisplay.size(screen: screen), screen)
        XCTAssertEqual(OnboardingCanvasChoice.hd.size(screen: screen), CGSize(width: 1920, height: 1080))
        XCTAssertEqual(OnboardingCanvasChoice.uhd.size(screen: screen), CGSize(width: 3840, height: 2160))
    }

    // MARK: Build plan

    private let canvas = CGSize(width: 1920, height: 1080)

    private func shure(_ name: String = "Shure Rack", enabled: Bool = true) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: name, kind: .shureWireless, host: "192.168.1.50", port: 2202)
        device.isEnabled = enabled
        return device
    }

    private func console() -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: "FOH", kind: .audioConsole, host: "192.168.1.60", port: 10023)
    }

    func test_plan_setupTilesStartIncluded_startersStartExcluded() throws {
        let entry = try XCTUnwrap(OnboardingStarterTileCatalog.availableEntries().first)
        let plan = OnboardingBuildPlan.make(
            devices: [shure()],
            inputs: [],
            starterEntries: [entry],
            excludedSetupKeys: [],
            selectedStarterIDs: [],
            canvasSize: canvas
        )

        XCTAssertEqual(plan.setupCandidates.count, 1)
        XCTAssertEqual(plan.starterCandidates.count, 1)
        XCTAssertEqual(plan.includedCandidates.map(\.title), ["Shure Rack"])
        XCTAssertEqual(plan.frames.count, 1)
        XCTAssertTrue(plan.fits)
    }

    func test_plan_honorsExclusionsAndStarterPicks() throws {
        let entry = try XCTUnwrap(OnboardingStarterTileCatalog.availableEntries().first)
        let device = shure()
        let plan = OnboardingBuildPlan.make(
            devices: [device],
            inputs: [],
            starterEntries: [entry],
            excludedSetupKeys: ["device:\(device.id.uuidString)"],
            selectedStarterIDs: [entry.id],
            canvasSize: canvas
        )

        XCTAssertEqual(plan.includedCandidates.map(\.key), [OnboardingTileCandidateFactory.starterKey(entry.id)])
    }

    func test_plan_skipsDisabledDevices_andCountsConsoles() {
        let plan = OnboardingBuildPlan.make(
            devices: [shure("Off", enabled: false), console(), shure("On")],
            inputs: [],
            starterEntries: [],
            excludedSetupKeys: [],
            selectedStarterIDs: [],
            canvasSize: canvas
        )

        XCTAssertEqual(plan.setupCandidates.map(\.title), ["On"])
        XCTAssertEqual(plan.devicesWithoutTiles, 1)
    }

    func test_plan_keysAreStableAcrossBuilds() {
        let device = shure()
        let make = {
            OnboardingBuildPlan.make(
                devices: [device], inputs: [], starterEntries: [],
                excludedSetupKeys: [], selectedStarterIDs: [], canvasSize: self.canvas
            )
        }
        XCTAssertEqual(make().setupCandidates.map(\.key), make().setupCandidates.map(\.key))
    }

    func test_plan_doesNotFit_whenTooManyTilesForCanvas() {
        let devices = (0..<200).map { shure("Rack \($0)") }
        let plan = OnboardingBuildPlan.make(
            devices: devices,
            inputs: [],
            starterEntries: [],
            excludedSetupKeys: [],
            selectedStarterIDs: [],
            canvasSize: CGSize(width: 800, height: 450)
        )

        XCTAssertFalse(plan.fits)
        XCTAssertTrue(plan.frames.isEmpty)
    }

    func test_plan_emptyWhenNothingPicked() {
        let plan = OnboardingBuildPlan.make(
            devices: [], inputs: [], starterEntries: [],
            excludedSetupKeys: [], selectedStarterIDs: [], canvasSize: canvas
        )

        XCTAssertTrue(plan.includedCandidates.isEmpty)
        XCTAssertTrue(plan.fits)
        XCTAssertTrue(plan.frames.isEmpty)
    }
}
