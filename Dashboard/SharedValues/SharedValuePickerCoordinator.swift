import Foundation
import SwiftUI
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

    /// The field whose Variables button opened the Variables window on iPad. The sheet
    /// ends editing, so no field has focus, but the user chose where the pick goes.
    private(set) weak var armedTarget: (any SharedValueInsertionTarget)?

    /// Sends the Variables window's picks to `target` until `disarm()`, focused or not.
    func arm(_ target: any SharedValueInsertionTarget) {
        self.target = target
        armedTarget = target
    }

    /// The Variables window closed: picks go back to the focused editor, or are copied.
    func disarm() {
        armedTarget = nil
    }

    /// From the Variables window: inserts into the last editor that registered, or copies.
    func insertOrCopy(name: String) -> Result {
#if os(macOS)
        // The floating window sits beside the editor, which keeps its text and selection.
        return insertOrCopy(name: name, into: target)
#else
        // On iPad the window is a sheet that ends editing, so only the field whose
        // Variables button opened it, or an editor still being typed in, may take the
        // token; otherwise it's copied (the sheet says so).
        return insertOrCopy(name: name, into: armedTarget ?? (target?.hasInsertionFocus == true ? target : nil))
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

/// A SwiftUI text field as an insertion target: it inserts at the field's selection and
/// says whether the field has focus. The field keeps it and updates the closures.
@MainActor
final class SharedValueTextFieldInsertionTarget: SharedValueInsertionTarget {
    var isFocused = false
    var insert: ((String) -> Void)?
    var focus: (() -> Void)?

    func insertSharedValueToken(_ token: String) -> Bool {
        guard let insert else { return false }
        insert(token)
        return true
    }

    var hasInsertionFocus: Bool { isFocused }

    func restoreInsertionFocus() {
        focus?()
    }
}

/// Puts a token into a SwiftUI text field's text at its selection.
enum SharedValueTokenInsertion {
    /// Replaces the selected text with `token`, or inserts it at the caret; with no
    /// selection (the field was never focused) it goes at the end. Returns the caret
    /// just after the token.
    static func insert(_ token: String, into text: inout String, selection: TextSelection?) -> TextSelection {
        var range = text.endIndex..<text.endIndex
        if case let .selection(selected)? = selection?.indices,
           selected.lowerBound >= text.startIndex, selected.upperBound <= text.endIndex {
            range = selected
        }
        let offset = text.distance(from: text.startIndex, to: range.lowerBound)
        text.replaceSubrange(range, with: token)
        return TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: offset + token.count))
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
