import SwiftUI

struct DashboardTileAccessibilityModifier: ViewModifier {
    let tile: DashboardTileModel
    let modules: [DashboardModuleModel]
    let isSelected: Bool
    let isLiveMode: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onExitLiveMode: () -> Void
    var onMove: ((DashboardTileAccessibilityAdjustment.Move) -> Void)?
    var onResize: ((DashboardTileAccessibilityAdjustment.Resize) -> Void)?
    /// Nil on a tile that doesn't collapse. In Live Mode the bar itself is the button.
    var foldActionName: String?
    var onToggleFold: () -> Void = {}

    private var title: String {
        let tileName = tile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tileName.isEmpty {
            return tileName
        }

        guard !modules.isEmpty else {
            return "Empty Tile"
        }

        let moduleNames = modules
            .prefix(3)
            .map { DashboardTileModuleMetadata.label(for: $0) }

        if modules.count > moduleNames.count {
            return moduleNames.joined(separator: ", ") + ", and \(modules.count - moduleNames.count) more"
        }

        return moduleNames.joined(separator: ", ")
    }

    private var value: String {
        var parts: [String] = []

        if isSelected {
            parts.append("Selected")
        }

        if isLiveMode {
            parts.append("Live Mode")
        }

        if !modules.isEmpty {
            let moduleText = modules.count == 1 ? "1 module" : "\(modules.count) modules"
            parts.append(moduleText)
        }

        parts.append("Position \(Int(tile.offset.width.rounded())), \(Int(tile.offset.height.rounded()))")
        if let size = tile.size {
            parts.append("Size \(Int(size.width.rounded())) by \(Int(size.height.rounded()))")
        }
        return parts.joined(separator: ", ")
    }

    private var hint: String {
        if isLiveMode {
            return "Use the Exit Live Mode action to edit this tile."
        }
        return "Use actions to select, edit, move, resize, or delete this tile."
    }

    /// While editing, the tile is one button that VoiceOver selects. In Live Mode a click
    /// on the tile itself does nothing (its gestures only reach its controls), so it is a
    /// plain group: VoiceOver can then move into it and reach the module's own buttons and
    /// sliders, which a button would hide.
    static func traits(isSelected: Bool, isLiveMode: Bool) -> AccessibilityTraits {
        var traits: AccessibilityTraits = isLiveMode ? [] : .isButton
        if isSelected {
            _ = traits.insert(.isSelected)
        }
        return traits
    }

    private var traits: AccessibilityTraits {
        Self.traits(isSelected: isSelected, isLiveMode: isLiveMode)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let accessibleContent = content
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(value))
            .accessibilityHint(Text(hint))
            .accessibilityAddTraits(traits)

        if isLiveMode {
            accessibleContent
                .accessibilityAction(named: Text("Exit Live Mode"), onExitLiveMode)
        } else {
            accessibleContent
                .accessibilityAction(named: Text("Select"), onSelect)
                .accessibilityAction(named: Text("Edit"), onEdit)
                .accessibilityAction(named: Text("Delete"), onDelete)
                .accessibilityActions {
                    if let foldActionName {
                        Button(foldActionName, action: onToggleFold)
                    }
                }
                .modifier(MoveResizeActions(onMove: onMove, onResize: onResize))
        }
    }
}

/// The VoiceOver "Move …" and "Make …" actions, one per direction.
private struct MoveResizeActions: ViewModifier {
    let onMove: ((DashboardTileAccessibilityAdjustment.Move) -> Void)?
    let onResize: ((DashboardTileAccessibilityAdjustment.Resize) -> Void)?

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if let onMove {
                ForEach(DashboardTileAccessibilityAdjustment.Move.allCases, id: \.self) { move in
                    Button(move.actionName) { onMove(move) }
                }
            }
            if let onResize {
                ForEach(DashboardTileAccessibilityAdjustment.Resize.allCases, id: \.self) { resize in
                    Button(resize.actionName) { onResize(resize) }
                }
            }
        }
    }
}
