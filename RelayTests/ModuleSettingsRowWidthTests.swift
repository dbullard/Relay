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

    func testASwitchRowFits() {
        let row = Toggle("Link to RTA in this tab", isOn: .constant(true))
            .toggleStyle(ModuleSettingsSwitchStyle())
        XCTAssertLessThanOrEqual(width(row), rowRoom, "row is \(width(row)) pt wide")
    }
}
#endif
