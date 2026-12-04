//
//  RichTextEditor_iOS.swift
//  Relay
//

#if os(iOS)
import SwiftUI
import UIKit

struct RichTextEditor_iOS: UIViewRepresentable {
    @Binding var attributedText: AttributedString
    let formattingState: RichTextToolbarState
    let tokenSections: [TokenInsertMenuSection]
    let onPersist: () -> Void

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.allowsEditingTextAttributes = true
        textView.backgroundColor = .clear
        textView.font = .preferredFont(forTextStyle: .body)
        textView.delegate = context.coordinator
        textView.isScrollEnabled = true

        // Wire formatting state to this text view synchronously
        formattingState.textView = textView

        // Text module tiles always appear on a dark background, so white is
        // the correct default.  Do NOT read UIColor.label from stored attributes
        // here — .label is adaptive and resolves to black in certain trait
        // collection contexts (e.g. inside a UIHostingController), which would
        // make the text invisible against a dark tile.
        textView.textColor = TextModuleEditorText.defaultColor
        Self.seedTypingAttributes(of: textView)

        // Build the toolbar hosted in a UIHostingController and attach it as inputAccessoryView
        let toolbar = RichTextToolbar_iOS(
            formattingState: formattingState,
            tokenSections: tokenSections
        )
        let hostingController = UIHostingController(rootView: toolbar)
        hostingController.view.backgroundColor = .clear

        // Size the accessory view to a fixed height; width is handled by the system
        let accessoryContainer = UIView()
        accessoryContainer.backgroundColor = .clear
        accessoryContainer.translatesAutoresizingMaskIntoConstraints = false
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        accessoryContainer.addSubview(hostingController.view)
        NSLayoutConstraint.activate([
            hostingController.view.leadingAnchor.constraint(equalTo: accessoryContainer.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: accessoryContainer.trailingAnchor),
            hostingController.view.topAnchor.constraint(equalTo: accessoryContainer.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: accessoryContainer.bottomAnchor),
        ])
        accessoryContainer.frame = CGRect(x: 0, y: 0, width: 0, height: 52)
        textView.inputAccessoryView = accessoryContainer

        context.coordinator.inputAccessoryHostingController = hostingController

        // Set initial content. Setting attributedText replaces textColor and the typing
        // attributes, so the content carries the defaults itself.
        Self.setContent(attributedText, of: textView)

        // Seed the toolbar immediately from the stored content so it shows the correct
        // font/size/alignment on first open — no user tap required.  typingAttributes
        // is passed as the fallback for text with no explicit stored attributes.
        formattingState.syncFromContent(attributedText, typingAttributes: textView.typingAttributes)

        // Wire onFormattingChanged so programmatic changes to tv.attributedText (alignment,
        // font family, font size, text color, token insert) sync the SwiftUI binding and
        // persist immediately — they don't fire textViewDidChange so the delegate alone
        // isn't sufficient.
        context.coordinator.wireFormattingChanged()

        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        // Commits go through the newest binding, not the one from when the editor was made.
        context.coordinator.parent = self

        // Keep the toolbar's token sections fresh (e.g. variables change)
        context.coordinator.inputAccessoryHostingController?.rootView = RichTextToolbar_iOS(
            formattingState: formattingState,
            tokenSections: tokenSections
        )

        // Only update content from outside if the coordinator is not currently editing
        guard !context.coordinator.isEditing,
              !context.coordinator.typingBuffer.hasPendingChanges else { return }
        let incoming = TextModuleEditorText.attributedString(for: attributedText)
        if textView.attributedText != incoming {
            textView.attributedText = incoming
            Self.seedTypingAttributesIfEmpty(of: textView)
        }
    }

    private static func setContent(_ content: AttributedString, of textView: UITextView) {
        textView.attributedText = TextModuleEditorText.attributedString(for: content)
        seedTypingAttributesIfEmpty(of: textView)
    }

    /// With text present, typing takes the attributes of the text beside the cursor, which
    /// `TextModuleEditorText` has filled in. An empty editor has none, so give it the defaults.
    private static func seedTypingAttributesIfEmpty(of textView: UITextView) {
        guard textView.attributedText.length == 0 else { return }
        seedTypingAttributes(of: textView)
    }

    private static func seedTypingAttributes(of textView: UITextView) {
        var attributes = textView.typingAttributes
        attributes[.foregroundColor] = TextModuleEditorText.defaultColor
        attributes[.font] = TextModuleEditorText.defaultFont
        textView.typingAttributes = attributes
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        // Closing the inspector or switching tiles mid-pause: write the typing once this
        // update finishes. The binding finds its tile by ID, so it still lands correctly.
        guard coordinator.typingBuffer.hasPendingChanges else { return }
        DispatchQueue.main.async { coordinator.typingBuffer.flush() }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: RichTextEditor_iOS
        let typingBuffer = TextModuleTypingBuffer()
        var isEditing = false
        var inputAccessoryHostingController: UIHostingController<RichTextToolbar_iOS>?

        init(parent: RichTextEditor_iOS) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            isEditing = true
            parent.formattingState.syncFromCursor()
            // So the command palette and Variables can insert where the user is typing.
            SharedValuePickerCoordinator.shared.target = parent.formattingState
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            parent.formattingState.syncFromCursor()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            isEditing = false
            typingBuffer.cancel()
            syncToBinding(textView)
        }

        func textViewDidChange(_ textView: UITextView) {
            // Holds `textView` strongly so a commit queued as the editor closes still reads it.
            typingBuffer.noteChange { [weak self] in
                self?.syncToBinding(textView)
            }
        }

        /// Called once from makeUIView to close the loop for programmatic attributedText
        /// mutations (alignment, font, color, token insert) that bypass textViewDidChange.
        func wireFormattingChanged() {
            parent.formattingState.onFormattingChanged = { [weak self] in
                guard let self, let tv = self.parent.formattingState.textView else { return }
                // Formatting writes the full text now, typing included.
                self.typingBuffer.cancel()
                self.syncToBinding(tv)
            }
        }

        func syncToBinding(_ textView: UITextView) {
            let nsAttr = textView.attributedText ?? NSAttributedString()
            if let converted = try? AttributedString(nsAttr, including: \.uiKit) {
                parent.attributedText = converted
            } else {
                // Fallback: preserve text, drop attributes
                parent.attributedText = AttributedString(nsAttr.string)
            }
            parent.onPersist()
        }
    }
}

/// Converts a Text module's content for the iPad editor, the counterpart of the Mac
/// editor's `applyingDefaultTypingAttributesIfMissing`.
///
/// `NSAttributedString(AttributedString)` keeps only Foundation/UIKit attributes, so the
/// default text's SwiftUI white was lost and `UITextView` drew it black. Typing then
/// inherited no colour, and the edit was saved without one, which the tile drew black
/// on black. This keeps a SwiftUI colour as a UIKit one and otherwise fills any missing
/// colour or font with the defaults, so what is saved carries them.
enum TextModuleEditorText {
    static let defaultFontSize: CGFloat = 16
    static let defaultColor = UIColor.white
    static var defaultFont: UIFont { .systemFont(ofSize: defaultFontSize) }

    static func attributedString(for content: AttributedString) -> NSAttributedString {
        var adjusted = content
        for run in content.runs where run.uiKit.foregroundColor == nil {
            if let swiftUIColor = run.swiftUI.foregroundColor {
                adjusted[run.range].uiKit.foregroundColor = UIColor(swiftUIColor)
            }
        }

        let converted = NSMutableAttributedString(adjusted)
        let fullRange = NSRange(location: 0, length: converted.length)
        guard fullRange.length > 0 else { return converted }
        converted.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            if attrs[.foregroundColor] == nil {
                converted.addAttribute(.foregroundColor, value: defaultColor, range: range)
            }
            if attrs[.font] == nil {
                converted.addAttribute(.font, value: defaultFont, range: range)
            }
        }
        return converted
    }
}

extension RichTextToolbarState: SharedValueInsertionTarget {
    func insertSharedValueToken(_ token: String) -> Bool {
        guard textView != nil else { return false }
        insertToken(token)
        return true
    }

    var hasInsertionFocus: Bool { textView?.isFirstResponder == true }

    func restoreInsertionFocus() {
        textView?.becomeFirstResponder()
    }
}

#endif
