import SwiftUI

#if os(macOS)
import AppKit
#endif

private struct DashboardVariableValuesKey: EnvironmentKey {
    static let defaultValue: [String: String] = [:]
}

private struct DashboardVariableValuesProviderKey: EnvironmentKey {
    static let defaultValue: (() -> [String: String])? = nil
}

extension EnvironmentValues {
    var dashboardVariableValues: [String: String] {
        get { self[DashboardVariableValuesKey.self] }
        set { self[DashboardVariableValuesKey.self] = newValue }
    }

    /// Lazily computed variable values for autocomplete. When set, it wins over
    /// `dashboardVariableValues`. It's only called while the user types a `#token`,
    /// so building the values never happens (or subscribes the view to the stores
    /// behind them) during a render.
    var dashboardVariableValuesProvider: (() -> [String: String])? {
        get { self[DashboardVariableValuesProviderKey.self] }
        set { self[DashboardVariableValuesProviderKey.self] = newValue }
    }
}

#if os(macOS)
private struct PlainVariableTokenCompletionContext {
    let replacementRange: NSRange
    let query: String
    let usesBraces: Bool

    func token(for variableName: String) -> String {
        usesBraces ? "#{\(variableName)}" : "#\(variableName)"
    }
}

private func plainVariableTokenCompletionContext(in text: String, selection: NSRange) -> PlainVariableTokenCompletionContext? {
    guard selection.length == 0 else { return nil }

    let nsText = text as NSString
    let cursor = min(selection.location, nsText.length)
    let prefix = nsText.substring(to: cursor)
    guard let regex = try? NSRegularExpression(pattern: #"#(\{?)([A-Za-z0-9_]*)$"#) else {
        return nil
    }

    let range = NSRange(location: 0, length: (prefix as NSString).length)
    guard let match = regex.firstMatch(in: prefix, range: range) else { return nil }
    let queryRange = match.range(at: 2)
    guard queryRange.location != NSNotFound else { return nil }

    return PlainVariableTokenCompletionContext(
        replacementRange: match.range(at: 0),
        query: (prefix as NSString).substring(with: queryRange),
        usesBraces: match.range(at: 1).length > 0
    )
}

private final class PlainVariableSuggestingTextView: NSTextView {
    var variableValueProvider: (() -> [String: String])?
    /// Become first responder once the view is in a window (click-to-edit fields create
    /// the view in response to the click, before it has a window).
    var focusWhenAddedToWindow = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusWhenAddedToWindow, window != nil else { return }
        focusWhenAddedToWindow = false
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            self.setSelectedRange(NSRange(location: self.string.utf16.count, length: 0))
        }
    }
    fileprivate private(set) var currentVariableCompletionContext: PlainVariableTokenCompletionContext?
    private var activeCompletionMenuContext: PlainVariableTokenCompletionContext?

    func syncVariableCompletionContext() {
        currentVariableCompletionContext = plainVariableTokenCompletionContext(in: string, selection: selectedRange())
    }

    func refreshVariableCompletion() {
        syncVariableCompletionContext()
        guard window?.firstResponder === self else { return }
        guard let context = currentVariableCompletionContext else {
            activeCompletionMenuContext = nil
            updateCandidates()
            return
        }

        let normalizedQuery = normalizeGraphVariableName(context.query)
        let hasMatches = (variableValueProvider?() ?? [:]).keys.contains { variableName in
            normalizedQuery.isEmpty || variableName.hasPrefix(normalizedQuery)
        }

        if hasMatches {
            activeCompletionMenuContext = context
            complete(nil)
        } else {
            activeCompletionMenuContext = nil
            updateCandidates()
        }
    }

    fileprivate func completionWords() -> [String] {
        guard let context = currentVariableCompletionContext ?? activeCompletionMenuContext else { return [] }
        let normalizedQuery = normalizeGraphVariableName(context.query)
        return (variableValueProvider?() ?? [:])
            .filter { normalizedQuery.isEmpty || $0.key.hasPrefix(normalizedQuery) }
            .sorted { $0.key < $1.key }
            .map(\.key)
    }

    fileprivate var shouldPreselectCompletionCandidate: Bool {
        let query = (currentVariableCompletionContext ?? activeCompletionMenuContext)?.query ?? ""
        return !query.isEmpty
    }

    fileprivate func completionTokenIfNeeded(for replacementString: String?, affectedRange: NSRange) -> (range: NSRange, token: String)? {
        guard let replacementString else { return nil }
        guard let context = currentVariableCompletionContext ?? activeCompletionMenuContext else { return nil }

        let normalizedReplacement = normalizeGraphVariableName(
            replacementString
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "#", with: "")
                .replacingOccurrences(of: "{", with: "")
                .replacingOccurrences(of: "}", with: "")
        )
        guard !normalizedReplacement.isEmpty else { return nil }

        let availableNames = Set((variableValueProvider?() ?? [:]).keys)
        guard availableNames.contains(normalizedReplacement) else { return nil }

        let contextRange = context.replacementRange
        let matchesContextRange = NSEqualRanges(affectedRange, contextRange)
            || affectedRange.location == contextRange.location + 1
            || NSLocationInRange(affectedRange.location, contextRange)
        guard matchesContextRange else { return nil }

        activeCompletionMenuContext = nil
        currentVariableCompletionContext = nil
        return (contextRange, context.token(for: normalizedReplacement))
    }

    override func becomeFirstResponder() -> Bool {
        let becameFirstResponder = super.becomeFirstResponder()
        if becameFirstResponder {
            SharedValuePickerCoordinator.shared.target = self
        }
        return becameFirstResponder
    }

}

extension PlainVariableSuggestingTextView: SharedValueInsertionTarget {
    func insertSharedValueToken(_ token: String) -> Bool {
        guard isEditable else { return false }
        insertText(token, replacementRange: selectedRange())
        return true
    }

    var hasInsertionFocus: Bool { isEditable && window?.firstResponder === self }

    func restoreInsertionFocus() {
        window?.makeFirstResponder(self)
    }
}

private struct VariableSuggestingPlainTextInput: NSViewRepresentable {
    @Binding var text: String
    let variableValues: () -> [String: String]
    let multiline: Bool
    /// Take keyboard focus as soon as the view is in a window (click-to-edit fields).
    var activatesOnAppear = false
    /// Called when the text view stops being first responder.
    var onEndEditing: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, multiline: multiline)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PlainVariableSuggestingTextView()
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = true
        textView.isAutomaticDashSubstitutionEnabled = true
        textView.isAutomaticSpellingCorrectionEnabled = true
        textView.isAutomaticTextReplacementEnabled = true
        textView.drawsBackground = false
        textView.delegate = context.coordinator
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.textContainerInset = multiline
            ? NSSize(width: 4, height: 6)
            : VariableSuggestingTextField.singleLineInset(for: textView.font ?? .systemFont(ofSize: NSFont.systemFontSize))
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = multiline
        textView.isHorizontallyResizable = false
        // Single-line: not vertically resizable, so it never sizes itself to its text.
        // With only [.width] it stayed at its initial zero height inside the scroll view,
        // which made typed text invisible and clicks land on the scroll view instead.
        // Track the clip view's height as well.
        textView.autoresizingMask = multiline ? [.width] : [.width, .height]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: multiline ? 72 : 22)
        textView.textContainer?.widthTracksTextView = true
        if !multiline {
            textView.textContainer?.heightTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        textView.variableValueProvider = variableValues
        textView.string = text

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = multiline
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView

        context.coordinator.textView = textView
        context.coordinator.onEndEditing = onEndEditing
        textView.focusWhenAddedToWindow = activatesOnAppear
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? PlainVariableSuggestingTextView else { return }
        textView.variableValueProvider = variableValues
        context.coordinator.onEndEditing = onEndEditing
        if textView.string != text, !context.coordinator.isSynchronizingFromSwiftUI {
            context.coordinator.isSynchronizingFromSwiftUI = true
            let selectedRange = textView.selectedRange()
            textView.string = text
            textView.setSelectedRange(NSRange(location: min(selectedRange.location, textView.string.utf16.count), length: 0))
            context.coordinator.isSynchronizingFromSwiftUI = false
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        let multiline: Bool
        weak var textView: PlainVariableSuggestingTextView?
        var onEndEditing: (() -> Void)?
        var isSynchronizingFromSwiftUI = false
        var shouldTriggerVariableCompletionAfterChange = false
        var shouldSuppressNextVariableCompletionRefresh = false

        init(text: Binding<String>, multiline: Bool) {
            self._text = text
            self.multiline = multiline
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? PlainVariableSuggestingTextView else { return }
            guard !isSynchronizingFromSwiftUI else { return }
            text = textView.string
            textView.syncVariableCompletionContext()
            if shouldSuppressNextVariableCompletionRefresh {
                shouldSuppressNextVariableCompletionRefresh = false
            } else if shouldTriggerVariableCompletionAfterChange {
                DispatchQueue.main.async { [weak textView] in
                    textView?.refreshVariableCompletion()
                }
            }
            shouldTriggerVariableCompletionAfterChange = false
        }

        func textDidEndEditing(_ notification: Notification) {
            onEndEditing?()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? PlainVariableSuggestingTextView else { return }
            guard !isSynchronizingFromSwiftUI else { return }
            textView.syncVariableCompletionContext()
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !isSynchronizingFromSwiftUI else { return true }

            if !multiline, let replacementString, replacementString.contains("\n") {
                return false
            }

            if
                let variableTextView = textView as? PlainVariableSuggestingTextView,
                let completionReplacement = variableTextView.completionTokenIfNeeded(
                    for: replacementString,
                    affectedRange: affectedCharRange
                ),
                let textStorage = textView.textStorage
            {
                shouldTriggerVariableCompletionAfterChange = false
                shouldSuppressNextVariableCompletionRefresh = true
                textView.shouldChangeText(in: completionReplacement.range, replacementString: completionReplacement.token)
                textStorage.beginEditing()
                textStorage.replaceCharacters(in: completionReplacement.range, with: completionReplacement.token)
                textStorage.endEditing()
                textView.didChangeText()
                let caretLocation = completionReplacement.range.location + (completionReplacement.token as NSString).length
                textView.setSelectedRange(NSRange(location: caretLocation, length: 0))
                return false
            }

            guard let replacementString, !replacementString.isEmpty else {
                shouldTriggerVariableCompletionAfterChange = false
                return true
            }

            let existing = textView.string as NSString
            let prospective = existing.replacingCharacters(in: affectedCharRange, with: replacementString)
            let newCursorLocation = affectedCharRange.location + (replacementString as NSString).length
            let prospectiveSelection = NSRange(location: newCursorLocation, length: 0)
            shouldTriggerVariableCompletionAfterChange =
                plainVariableTokenCompletionContext(in: prospective, selection: prospectiveSelection) != nil
            return true
        }

        func textView(
            _ textView: NSTextView,
            completions words: [String],
            forPartialWordRange charRange: NSRange,
            indexOfSelectedItem index: UnsafeMutablePointer<Int>?
        ) -> [String] {
            guard let variableTextView = textView as? PlainVariableSuggestingTextView else {
                return words
            }

            let matches = variableTextView.completionWords()
            if !matches.isEmpty {
                index?.pointee = variableTextView.shouldPreselectCompletionCandidate ? 0 : -1
            }
            return matches.isEmpty ? words : matches
        }
    }
}
#endif

struct VariableSuggestingTextField: View {
    /// Fixed height of the single-line field; the text is centered vertically in it.
    static let height: CGFloat = 28
    /// Leading inset of the text. The placeholder and the graph's resting display
    /// (`AutomationVariableTokenField`) use the same value so the text doesn't move.
    static let horizontalInset: CGFloat = 8

    #if os(macOS)
    static func singleLineInset(for font: NSFont) -> NSSize {
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        return NSSize(width: horizontalInset, height: max(0, (height - lineHeight) / 2))
    }
    #endif

    private let title: String
    @Binding private var text: String
    private let activatesOnAppear: Bool
    private let onEndEditing: (() -> Void)?
    @Environment(\.dashboardVariableValues) private var variableValues
    @Environment(\.dashboardVariableValuesProvider) private var variableValuesProvider

    init(_ title: String, text: Binding<String>, activatesOnAppear: Bool = false, onEndEditing: (() -> Void)? = nil) {
        self.title = title
        self._text = text
        self.activatesOnAppear = activatesOnAppear
        self.onEndEditing = onEndEditing
    }

    var body: some View {
        #if os(macOS)
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(title)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Self.horizontalInset)
                    .allowsHitTesting(false)
            }

            VariableSuggestingPlainTextInput(
                text: $text,
                variableValues: variableValuesProvider ?? { [variableValues] in variableValues },
                multiline: false,
                activatesOnAppear: activatesOnAppear,
                onEndEditing: onEndEditing
            )
        }
        // Fixed height: the NSScrollView inside has no intrinsic height, so with only a
        // minimum it grew to fill whatever height it was offered (e.g. a whole graph
        // node placed with .position, which offers the full canvas height).
        .frame(height: Self.height)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.12))
        )
        #else
        TextField(title, text: $text)
        #endif
    }
}

#if !os(macOS)
private struct VariableTokenInsertionTargetKey: EnvironmentKey {
    static let defaultValue: SharedValueTextFieldInsertionTarget? = nil
}

extension EnvironmentValues {
    /// Set by a field with its own Variables button, so the button and the text input
    /// share one insertion target (the button arms it; the input inserts at its cursor).
    fileprivate var variableTokenInsertionTarget: SharedValueTextFieldInsertionTarget? {
        get { self[VariableTokenInsertionTargetKey.self] }
        set { self[VariableTokenInsertionTargetKey.self] = newValue }
    }
}

/// The iPad editing input of `AutomationVariableTokenField`. It takes focus as it appears,
/// reports focus to the field's insertion target, and keeps the cursor in `selection`,
/// which the field owns so a pick still lands there after editing has ended.
private struct TokenInsertingTextInput: View {
    let title: String
    @Binding var text: String
    @Binding var selection: TextSelection?
    let multiline: Bool
    let target: SharedValueTextFieldInsertionTarget
    let onEndEditing: () -> Void
    @FocusState private var isFocused: Bool
    @State private var appearedAt = Date.distantPast

    var body: some View {
        Group {
            if multiline {
                TextEditor(text: $text, selection: $selection)
            } else {
                TextField(title, text: $text, selection: $selection)
            }
        }
        .focused($isFocused)
        .onAppear {
            appearedAt = Date()
            // Focus once the field is in the window.
            DispatchQueue.main.async { isFocused = true }
        }
        .onChange(of: isFocused) { _, focused in
            target.isFocused = focused
            if focused {
                SharedValuePickerCoordinator.shared.target = target
            } else if Date().timeIntervalSince(appearedAt) < 0.4 {
                // Something on the node took focus during the tap that opened the field.
                DispatchQueue.main.async { isFocused = true }
            } else {
                onEndEditing()
            }
        }
        .onDisappear { target.isFocused = false }
    }
}
#endif

/// A graph text input whose Variables button inserts into this specific field.
struct AutomationVariableTokenField: View {
    let title: String
    @Binding var text: String
    /// Evaluated lazily, only when autocomplete needs it. Call sites pass expressions like
    /// `GraphRuntime.universalVariableValuesByName(tab: tab)`, which read observable stores
    /// (SharedValueStore updates every second and on device telemetry) and build a large
    /// dictionary. Evaluating that during render made every graph node with one of these
    /// fields re-render continuously and dominated main-thread time.
    let variableValues: () -> [String: String]
    var multiline = false

    init(
        title: String,
        text: Binding<String>,
        variableValues: @autoclosure @escaping () -> [String: String],
        multiline: Bool = false
    ) {
        self.title = title
        self._text = text
        self.variableValues = variableValues
        self.multiline = multiline
    }

    /// Graph nodes show the value as text and create the AppKit text view only while it
    /// is being edited: AppKit views re-measure on every canvas zoom step (see
    /// GraphNodeControls.swift).
    @State private var isEditing = false
    @State private var editingStartedAt = Date.distantPast
    @State private var editingEndedAt = Date.distantPast
    #if os(macOS)
    @FocusState private var isDisplayFocused: Bool
    #endif
    @Environment(\.isEnabled) private var isEnabled

    /// Ends editing when the text view loses focus, except during the click that started
    /// editing (another view may briefly take focus then; the text view is still there to
    /// click into).
    private func endEditing() {
        guard Date().timeIntervalSince(editingStartedAt) >= 0.4 else { return }
        isEditing = false
        editingEndedAt = Date()
    }

    private func beginEditing() {
        guard isEnabled, !isEditing else { return }
        GraphTextEditingClaim.claim()
        editingStartedAt = Date()
        isEditing = true
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Group {
                #if os(macOS)
                if !isEditing {
                    display
                } else if multiline {
                    VariableSuggestingTextEditor(text: $text, activatesOnAppear: true) { endEditing() }
                        .frame(minHeight: 64)
                } else {
                    VariableSuggestingTextField(title, text: $text, activatesOnAppear: true) { endEditing() }
                }
                #else
                // Like GraphTextField: a graph node takes taps meant for a text field, so
                // the value shows as text and the field appears when it's tapped.
                if !isEditing {
                    touchDisplay
                } else {
                    TokenInsertingTextInput(
                        title: title,
                        text: $text,
                        selection: $selection,
                        multiline: multiline,
                        target: insertionTarget,
                        onEndEditing: endEditing
                    )
                    .frame(minHeight: multiline ? 64 : nil)
                }
                #endif
            }
            .environment(\.dashboardVariableValuesProvider, { [variableValues] in
                variableValues().filter { !$0.key.contains(":") }
            })

            AutomationVariableInsertButton(title: title, text: $text)
        }
        #if !os(macOS)
        .environment(\.variableTokenInsertionTarget, insertionTarget)
        .onAppear(perform: connectInsertionTarget)
        #endif
    }

    #if !os(macOS)
    @State private var insertionTarget = SharedValueTextFieldInsertionTarget()
    /// The cursor, kept while not editing so a variable picked from the Variables sheet
    /// (which ends editing) goes where the user left it.
    @State private var selection: TextSelection?

    /// Picks go into the text at the cursor whether or not the field is being edited;
    /// giving focus back reopens the editor.
    private func connectInsertionTarget() {
        let text = $text
        let selection = $selection
        insertionTarget.insert = { token in
            var value = text.wrappedValue
            let caret = SharedValueTokenInsertion.insert(token, into: &value, selection: selection.wrappedValue)
            text.wrappedValue = value
            selection.wrappedValue = caret
        }
        insertionTarget.focus = { beginEditing() }
    }

    private var touchDisplay: some View {
        Group {
            if text.isEmpty {
                Text(title).foregroundStyle(.tertiary)
            } else {
                Text(verbatim: text).foregroundStyle(isEnabled ? .primary : .secondary)
            }
        }
        .lineLimit(multiline ? nil : 1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, minHeight: multiline ? 64 : 28, alignment: multiline ? .topLeading : .leading)
        .contentShape(Rectangle())
        .onTapGesture { beginEditing() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: text))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { beginEditing() }
    }
    #endif

    #if os(macOS)
    /// Same size and frame as the editing views, so clicking in doesn't shift the layout.
    private var display: some View {
        let cornerRadius: CGFloat = multiline ? 8 : 6
        return Group {
            if text.isEmpty {
                Text(title).foregroundStyle(.secondary)
            } else {
                Text(verbatim: text).foregroundStyle(isEnabled ? .primary : .secondary)
            }
        }
        .font(.system(size: NSFont.systemFontSize))
        .lineLimit(multiline ? nil : 1)
        .truncationMode(.tail)
        .padding(.horizontal, multiline ? 4 : VariableSuggestingTextField.horizontalInset)
        .padding(.vertical, multiline ? 6 : 0)
        .frame(
            maxWidth: .infinity,
            minHeight: multiline ? 96 : VariableSuggestingTextField.height,
            maxHeight: multiline ? 96 : VariableSuggestingTextField.height,
            alignment: multiline ? .topLeading : .leading
        )
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(multiline ? Color.clear : Color(nsColor: .textBackgroundColor).opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(multiline ? Color.white.opacity(0.10) : Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            beginEditing()
        }
        // Reachable with Tab like a text field: `.edit` focus is in the key loop even
        // without Keyboard Navigation turned on. Focusing it swaps in the real editor,
        // which takes focus as it appears.
        .focusable(isEnabled, interactions: .edit)
        .focused($isDisplayFocused)
        .onChange(of: isDisplayFocused) { _, focused in
            // Ignore focus coming straight back as editing ends (e.g. Esc), which
            // would otherwise reopen the editor at once.
            guard focused, Date().timeIntervalSince(editingEndedAt) >= 0.3 else { return }
            beginEditing()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: text))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            beginEditing()
        }
    }
    #endif
}

struct AutomationVariableInsertButton: View {
    let title: String
    @Binding var text: String
    @State private var insertionTarget = SharedValueBindingInsertionTarget()

    var body: some View {
        #if os(macOS)
        Button {
            insertionTarget.onInsert = { token in
                text += token
                return true
            }
            SharedValuePickerCoordinator.shared.target = insertionTarget
            NotificationCenter.default.post(name: .relayShowSharedValues, object: nil)
        } label: {
            Image(systemName: "number.square")
        }
        .buttonStyle(GraphBorderlessButtonStyle())
        .help("Insert a variable")
        .accessibilityLabel("Insert variable into \(title)")
        #else
        Button {
            // A field's own input shares its target, so the pick lands at its cursor.
            // Used beside some other input, the pick is appended.
            let target = fieldTarget ?? appendingTarget
            if fieldTarget == nil {
                appendingTarget.insert = { [$text] token in $text.wrappedValue += token }
            }
            // The Variables sheet ends editing; arming sends its pick here anyway.
            SharedValuePickerCoordinator.shared.arm(target)
            NotificationCenter.default.post(name: .relayShowSharedValues, object: nil)
        } label: {
            Image(systemName: "number.square")
        }
        .buttonStyle(GraphBorderlessButtonStyle())
        .accessibilityLabel("Insert variable into \(title)")
        #endif
    }

    #if !os(macOS)
    @Environment(\.variableTokenInsertionTarget) private var fieldTarget
    @State private var appendingTarget = SharedValueTextFieldInsertionTarget()
    #endif
}

struct VariableSuggestingTextEditor: View {
    @Binding private var text: String
    private let activatesOnAppear: Bool
    private let onEndEditing: (() -> Void)?
    @Environment(\.dashboardVariableValues) private var variableValues
    @Environment(\.dashboardVariableValuesProvider) private var variableValuesProvider

    init(text: Binding<String>, activatesOnAppear: Bool = false, onEndEditing: (() -> Void)? = nil) {
        self._text = text
        self.activatesOnAppear = activatesOnAppear
        self.onEndEditing = onEndEditing
    }

    var body: some View {
        #if os(macOS)
        VariableSuggestingPlainTextInput(
            text: $text,
            variableValues: variableValuesProvider ?? { [variableValues] in variableValues },
            multiline: true,
            activatesOnAppear: activatesOnAppear,
            onEndEditing: onEndEditing
        )
            // Bounded for the same reason as VariableSuggestingTextField; it scrolls.
            .frame(minHeight: 96, maxHeight: 96)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
        #else
        TextEditor(text: $text)
        #endif
    }
}
