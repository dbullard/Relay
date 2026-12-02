import XCTest
@testable import Relay

@MainActor
final class TranscriptionInputAutoAddTests: XCTestCase {
    private var savedInputs: [TranscriptionInputConfig] = []

    override func setUp() {
        super.setUp()
        savedInputs = TranscriptionInputsConfigStore.shared.inputs
    }

    override func tearDown() {
        TranscriptionInputsConfigStore.shared.inputs = savedInputs
        super.tearDown()
    }

    private func source(
        _ name: String,
        device: String? = nil,
        channel: Int = 0,
        enabled: Bool = true,
        linkedTo inputID: UUID? = nil
    ) -> LiveTranscriptionSourceConfig {
        LiveTranscriptionSourceConfig(
            kind: .microphone,
            displayName: name,
            deviceUID: device,
            channelIndex: channel,
            color: CodableColor(red: 1, green: 1, blue: 1),
            isEnabled: enabled,
            transInputID: inputID
        )
    }

    private func tab(sources: [LiveTranscriptionSourceConfig]) -> DashboardTab {
        let module = DashboardModuleModel(kind: .liveTranscription(LiveTranscriptionModuleModel(sources: sources)), order: 0)
        return DashboardTab(name: "Main", tiles: [DashboardTileModel(kind: .empty, modules: [module], offset: .zero)])
    }

    private func sources(in tab: DashboardTab) -> [LiveTranscriptionSourceConfig] {
        guard case .liveTranscription(let model)? = tab.tiles.first?.modules?.first?.kind else { return [] }
        return model.sources
    }

    // MARK: - Auto-add

    func testNewInputIsAddedAsLinkedEnabledSource() throws {
        let input = TranscriptionInputConfig(name: "Pastor", deviceUID: "dante", channelIndex: 2)
        let start = tab(sources: [source("Choir", device: "dante", channel: 0)])

        let updated = try XCTUnwrap(TranscriptionInputsConfigStore.tab(start, addingInput: input, enabledSourceLimit: 4))

        let added = try XCTUnwrap(sources(in: updated).last)
        XCTAssertEqual(sources(in: updated).count, 2)
        XCTAssertEqual(added.transInputID, input.id)
        XCTAssertEqual(added.deviceUID, "dante")
        XCTAssertEqual(added.channelIndex, 2)
        XCTAssertTrue(added.isEnabled)
        XCTAssertNil(added.channelName, "no override, so the transcript follows the input's name")
    }

    func testNewInputLinksUnlinkedSourceOnSameDeviceInsteadOfDuplicating() throws {
        // A fresh module's placeholder source and a fresh input both use the default device, ch 1.
        let input = TranscriptionInputConfig(name: "Input 1")
        let start = tab(sources: [source("Microphone")])

        let updated = try XCTUnwrap(TranscriptionInputsConfigStore.tab(start, addingInput: input, enabledSourceLimit: 4))

        XCTAssertEqual(sources(in: updated).count, 1)
        XCTAssertEqual(sources(in: updated).first?.transInputID, input.id)
    }

    func testNewInputIsNotAddedPastTheEnabledSourceLimit() {
        let input = TranscriptionInputConfig(name: "Fifth", deviceUID: "dante", channelIndex: 9)
        let full = tab(sources: (0..<4).map { source("S\($0)", device: "dante", channel: $0) })

        XCTAssertNil(TranscriptionInputsConfigStore.tab(full, addingInput: input, enabledSourceLimit: 4))
    }

    func testDisabledSourcesDoNotCountTowardTheLimit() throws {
        let input = TranscriptionInputConfig(name: "Fifth", deviceUID: "dante", channelIndex: 9)
        var existing = (0..<3).map { source("S\($0)", device: "dante", channel: $0) }
        existing.append(source("Off", device: "dante", channel: 3, enabled: false))

        let updated = try XCTUnwrap(TranscriptionInputsConfigStore.tab(tab(sources: existing), addingInput: input, enabledSourceLimit: 4))
        XCTAssertEqual(sources(in: updated).count, 5)
    }

    func testInputAlreadyOnModuleIsLeftAlone() {
        let input = TranscriptionInputConfig(name: "Pastor")
        let start = tab(sources: [source("Pastor", linkedTo: input.id)])

        XCTAssertNil(TranscriptionInputsConfigStore.tab(start, addingInput: input, enabledSourceLimit: 4))
    }

    func testTabWithoutTranscriptionModuleIsLeftAlone() {
        let empty = DashboardTab(name: "Main", tiles: [DashboardTileModel(kind: .empty, modules: [], offset: .zero)])

        XCTAssertNil(TranscriptionInputsConfigStore.tab(empty, addingInput: TranscriptionInputConfig(name: "X"), enabledSourceLimit: 4))
    }

    // MARK: - Restart bindings

    func testRenamingOrFilteringAnInputDoesNotChangePipelineBindings() {
        let store = TranscriptionInputsConfigStore.shared
        let input = TranscriptionInputConfig(name: "Input 1", deviceUID: "dante", channelIndex: 1)
        store.inputs = [input]
        let sources = [source("Input 1", device: "dante", channel: 1, linkedTo: input.id)]
        let before = store.pipelineBindings(for: sources)

        store.inputs[0].name = "Pastor"
        store.inputs[0].color = CodableColor(red: 1, green: 0, blue: 0)
        store.inputs[0].wordFilters = [WordReplacementFilter(from: "relay", to: "Relay")]
        store.inputs[0].profanitySettings.mode = .mask

        XCTAssertEqual(store.pipelineBindings(for: sources), before)
    }

    func testChangingAnInputsDeviceOrGainChangesPipelineBindings() {
        let store = TranscriptionInputsConfigStore.shared
        let input = TranscriptionInputConfig(name: "Input 1", deviceUID: "dante", channelIndex: 1)
        store.inputs = [input]
        let sources = [source("Input 1", device: "dante", channel: 1, linkedTo: input.id)]
        let before = store.pipelineBindings(for: sources)

        store.inputs[0].channelIndex = 2
        XCTAssertNotEqual(store.pipelineBindings(for: sources), before)

        store.inputs[0].channelIndex = 1
        store.inputs[0].sensitivity = 0.9
        XCTAssertNotEqual(store.pipelineBindings(for: sources), before)
    }

    // MARK: - Linked sources follow their input

    func testLinkedSourceCapturesFromItsInputsDevice() {
        let store = TranscriptionInputsConfigStore.shared
        var input = TranscriptionInputConfig(name: "Input 1")
        input.deviceUID = "dante"
        input.channelIndex = 5
        store.inputs = [input]

        let linked = source("Input 1", linkedTo: input.id)
        XCTAssertEqual(store.captureDevice(for: linked).deviceUID, "dante")
        XCTAssertEqual(store.captureDevice(for: linked).channelIndex, 5)

        // Linked to an input from another computer: keep the source's own device.
        let foreign = source("Remote", device: "usb", channel: 1, linkedTo: UUID())
        XCTAssertEqual(store.captureDevice(for: foreign).deviceUID, "usb")
        XCTAssertEqual(store.captureDevice(for: foreign).channelIndex, 1)
    }

    func testTranscriptNameFollowsLinkedInputUnlessOverridden() {
        let store = TranscriptionInputsConfigStore.shared
        let input = TranscriptionInputConfig(name: "Pastor")
        store.inputs = [input]

        XCTAssertEqual(store.transcriptDisplayName(for: source("Input 2", linkedTo: input.id)), "Pastor")

        var overridden = source("Input 2", linkedTo: input.id)
        overridden.channelName = "Lead"
        XCTAssertEqual(store.transcriptDisplayName(for: overridden), "Lead")

        XCTAssertEqual(store.transcriptDisplayName(for: source("Choir")), "Choir")
    }
}
