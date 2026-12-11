#if os(macOS)
import XCTest
import SwiftUI
import AppKit
@testable import Relay

/// Module settings rows put the label and the control side by side, so the widest ones must
/// still fit the fixed 380 pt inspector instead of pushing it wider.
@MainActor
final class ModuleSettingsRowWidthTests: XCTestCase {

    /// The 380 pt panel less its 24 pt side padding and a section card's 12 pt padding.
    private let rowRoom: CGFloat = 380 - 2 * 24 - 2 * 12

    private func width<V: View>(_ view: V) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.width
    }

    /// The inspector panel less its side padding.
    private let panelWidth: CGFloat = 380 - 2 * 24

    /// A whole settings view's width when offered the panel's width, as the inspector does, so
    /// footnotes wrap; anything that can't shrink to fit (a long pop-up, a fixed-size row)
    /// still pushes past it.
    private func fittedWidth<V: View>(_ view: V) -> CGFloat {
        NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: panelWidth, height: .greatestFiniteMagnitude))
            .width
    }

    func testTheSPLWeightingRowFits() {
        let row = ModuleSettingsRow("Weighting") {
            Picker("Weighting", selection: .constant(DbWeighting.ca)) {
                Text("A").tag(DbWeighting.a)
                Text("C").tag(DbWeighting.c)
                Text("Z").tag(DbWeighting.z)
                Text("C-A").tag(DbWeighting.ca)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        XCTAssertLessThanOrEqual(width(row), rowRoom, "row is \(width(row)) pt wide")
    }

    func testTheRTAStyleRowFits() {
        let row = ModuleSettingsRow("Style") {
            Picker("Style", selection: .constant(RTADisplayMode.filledCurve)) {
                ForEach(RTADisplayMode.allCases, id: \.self) { Text($0.displayTitle).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        XCTAssertLessThanOrEqual(width(row), rowRoom, "row is \(width(row)) pt wide")
    }

    /// DAW settings have the longest pop-up labels ("DAW Main Counter + MTC") of the modules that
    /// can't be opened safely in a live check, so they are measured here for every DAW type.
    func testTheDAWSettingsFitTheInspector() {
        for dawType in DAWTransportType.selectableCases {
            var config = DAWTransportModuleConfiguration()
            config.dawType = dawType
            let view = DAWTransportModuleSettingsHost(config: .constant(config), onPersist: {})
            XCTAssertLessThanOrEqual(fittedWidth(view), panelWidth, "\(dawType.title) settings are \(fittedWidth(view)) pt wide")
        }
    }

    /// Person settings with each source, and with long Planning Center names in the pop-ups.
    func testThePersonSettingsFitTheInspector() {
        let longTeam = "Production Team – Audio, Video and Lighting"
        let longPosition = "Front of House Audio Engineer (Main Service)"
        for source in [PersonTileSource.custom, .pcoTeam] {
            var model = PersonTileModel(name: "Alexandra Montgomery-Whitfield", role: "Worship Leader", initials: "")
            model.source = source
            model.pcoTeamName = longTeam
            model.pcoPositionName = longPosition
            let view = PersonModuleSettingsView(
                model: .constant(model),
                isPCOConfigured: true,
                availablePositions: [longPosition],
                availablePositionsByTeamName: [longTeam: [longPosition]],
                assignmentCandidatesByLookupKey: [:],
                onPersist: {}
            )
            XCTAssertLessThanOrEqual(fittedWidth(view), panelWidth, "\(source) settings are \(fittedWidth(view)) pt wide")
        }
    }

    /// Button settings with every optional row showing: fixed columns, a long button name,
    /// confirmation, a selected-tab state with overrides, and the result badge duration.
    func testTheButtonSettingsFitTheInspector() {
        var button = ButtonConfig(title: "Start the pre-service countdown and walk-in loop", subtitle: "Main auditorium")
        button.actions = [ButtonActionEntry(action: .internalCommand(.resyncDeviceNames)), ButtonActionEntry()]
        button.behavior.requiresConfirmation = true
        button.statePresentation.source = .selectedTab
        button.statePresentation.activeTitle = "Countdown running"
        button.statePresentation.inactiveSubtitle = "Ready"
        button.feedback.showsResultBadge = true
        var model = ButtonModuleModel(buttons: [button, ButtonConfig(title: "Stop")])
        model.layout.columnsPerRow = 2
        let view = ButtonModuleSettingsView(model: .constant(model), onPersist: {})
        XCTAssertLessThanOrEqual(fittedWidth(view), panelWidth, "Button settings are \(fittedWidth(view)) pt wide")
    }

    /// Shure Overview settings with every optional row showing: Sennheiser included, selected
    /// devices, cards, meter mode, a set end time, alerts, the frequency check and a charger.
    func testTheShureOverviewSettingsFitTheInspector() {
        var config = ShureOverviewModuleConfig.default()
        config.includeSennheiser = true
        config.deviceScope = .selectedDevices
        config.displayStyle = .cards
        config.audioActivityMode = .meter
        config.serviceCheckSource = .fixedTime
        config.alertsEnabled = true
        config.frequencyCheckEnabled = true
        config.chargers = [ShureChargerConfig()]
        let view = ShureOverviewModuleSettingsInspector(config: .constant(config), allPersonNames: [], onPersist: {})
        XCTAssertLessThanOrEqual(fittedWidth(view), panelWidth, "Shure Overview settings are \(fittedWidth(view)) pt wide")
    }

    /// The shared source picker with a long option name (a Shure channel label), with notes
    /// under it, and with nothing to pick. Built from plain options, so nothing here connects.
    func testTheSourcePickerFitsTheInspector() {
        let longName = "Worship Leader Vocal — AD4Q Rack Stage Left — CH 4"
        let picker = ModuleSourcePicker(
            "Channel",
            options: [ModuleSourceOption(id: 1, name: longName), ModuleSourceOption(id: 2, name: "CH 2")],
            selection: .constant(Optional(1)),
            emptyMessage: "No Shure channels yet. Add a Shure receiver or transmitter to pick one.",
            page: .externalDevices
        ) {
            ModuleSettingsFootnote("Plays a mix on the processor\u{2019}s cue output, as KLANG:app\u{2019}s Engineer Cue does.")
        }
        let empty = ModuleSourcePicker(
            "Input",
            options: [ModuleSourceOption<UUID>](),
            selection: .constant(nil),
            emptyMessage: "No audio inputs are set up yet.",
            page: .audioInputs
        )
        let view = ModuleSettingsSection("Channel") { picker; empty }
        XCTAssertLessThanOrEqual(fittedWidth(view), panelWidth, "source picker is \(fittedWidth(view)) pt wide")
    }

    func testASwitchRowFits() {
        let row = Toggle("Link to RTA in this tab", isOn: .constant(true))
            .toggleStyle(ModuleSettingsSwitchStyle())
        XCTAssertLessThanOrEqual(width(row), rowRoom, "row is \(width(row)) pt wide")
    }
}
#endif
