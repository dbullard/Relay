import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
protocol SharedValueInsertionTarget: AnyObject {
    func insertSharedValueToken(_ token: String) -> Bool
    /// Whether the user is typing in this editor right now (it has keyboard focus).
    var hasInsertionFocus: Bool { get }
    /// Gives the editor keyboard focus back, so typing continues after the token.
    func restoreInsertionFocus()
}

extension SharedValueInsertionTarget {
    var hasInsertionFocus: Bool { false }
    func restoreInsertionFocus() {}
}

@MainActor
final class SharedValuePickerCoordinator {
    static let shared = SharedValuePickerCoordinator()

    enum Result: Equatable { case inserted, copied }

    weak var target: (any SharedValueInsertionTarget)?

    /// The editor that had keyboard focus when the command palette opened. The palette's
    /// search field takes focus as it appears, so this is captured just before.
    private(set) weak var paletteTarget: (any SharedValueInsertionTarget)?

    func capturePaletteTarget() {
        paletteTarget = target?.hasInsertionFocus == true ? target : nil
    }

    /// Inserts the variable where the user was typing when the palette opened, or copies it.
    func insertFromPalette(name: String) -> Result {
        let destination = paletteTarget
        paletteTarget = nil
        destination?.restoreInsertionFocus()
        return insertOrCopy(name: name, into: destination)
    }

    /// From the Variables window: inserts into the last editor that registered, or copies.
    func insertOrCopy(name: String) -> Result {
#if os(macOS)
        // The floating window sits beside the editor, which keeps its text and selection.
        return insertOrCopy(name: name, into: target)
#else
        // On iPad the window is a sheet that ends editing, so only an editor still being
        // typed in may take the token; otherwise it's copied (the sheet says so).
        return insertOrCopy(name: name, into: target?.hasInsertionFocus == true ? target : nil)
#endif
    }

    static func token(for name: String) -> String {
        let normalizedName: String
        if let separator = name.firstIndex(of: ":") {
            let source = String(name[..<separator]).lowercased()
            let variableName = String(name[name.index(after: separator)...])
            if ["shared", "person", "graph"].contains(source) {
                normalizedName = "\(source):\(normalizeSharedValueName(variableName))"
            } else {
                normalizedName = normalizeSharedValueName(name)
            }
        } else {
            normalizedName = normalizeSharedValueName(name)
        }
        return "#{\(normalizedName)}"
    }

    private func insertOrCopy(name: String, into destination: (any SharedValueInsertionTarget)?) -> Result {
        let token = Self.token(for: name)
        if destination?.insertSharedValueToken(token) == true { return .inserted }
#if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(token, forType: .string)
#elseif canImport(UIKit)
        UIPasteboard.general.string = token
#endif
        return .copied
    }
}

/// Retained by an editor while the floating Variables window has focus.
@MainActor
final class SharedValueBindingInsertionTarget: SharedValueInsertionTarget {
    var onInsert: ((String) -> Bool)?

    func insertSharedValueToken(_ token: String) -> Bool {
        onInsert?(token) ?? false
    }
}
