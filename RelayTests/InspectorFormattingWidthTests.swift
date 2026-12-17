#if os(macOS)
import XCTest
import SwiftUI
import AppKit
@testable import Relay

/// The tile inspector is a fixed 380 pt wide on macOS. A Formatting row wider than the room
/// inside it doesn't wrap or shrink: the whole tab grows past the panel, and the panel jumped
/// wider (and off the window's edge) every time Formatting was shown.
@MainActor
final class InspectorFormattingWidthTests: XCTestCase {

    /// Room for one Formatting row: the 380 pt panel less its 24 pt side padding
    /// (`applyMacInspectorChrome`) and a GroupBox's 5 pt content inset on each side.
    private let rowRoom: CGFloat = 380 - 2 * 24 - 2 * 5

    private func width<V: View>(_ view: V) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.width
    }

    /// "Background color" is the widest row label, so it sets the label column.
    private func row<Control: View>(_ control: Control) -> some View {
        HStack {
            Text("Background color").lineLimit(1).fixedSize()
            control
        }
    }

    func test_spacingRowFitsTheInspector() {
        let spacing = width(row(TileSpacingPresetPicker(selection: .constant(.compact))))
        XCTAssertLessThanOrEqual(spacing, rowRoom)
    }

    func test_spacingRowFitsWithEveryPresetSelected() {
        for preset in TileSpacingPreset.allCases {
            XCTAssertLessThanOrEqual(width(row(TileSpacingPresetPicker(selection: .constant(preset)))), rowRoom, preset.label)
        }
    }

    /// Glow pushed the panel off the screen's edge on iPad, where it was a row of segments.
    /// This target only runs on the Mac, so it guards the shared picker rather than iPad sizes.
    func test_glowRowFitsWithEveryStrengthSelected() {
        for strength in [nil] + TileGlow.Strength.allCases.map(Optional.some) {
            XCTAssertLessThanOrEqual(width(row(TileGlowPicker(selection: .constant(strength)))), rowRoom, strength?.label ?? "None")
        }
    }
}
#endif
