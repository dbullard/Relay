import SwiftUI

/// A numeric text field that buffers keystrokes in local state and only commits to
/// `value` when editing ends (blur, Return, or the view disappearing).
///
/// `TextField(_:value:formatter:)` re-parses and re-formats its text on every keystroke,
/// committing straight to `value` as you type. When `value` is also read by a live-rendered
/// view (e.g. a dashboard tile canvas), that live view visibly races the digits being typed
/// (typing "20" flashes 2, then 20). This view stages edits locally so the bound value only
/// changes once, with the final parsed number.
///
/// The bound value may clamp what it is given (a minimum height, say); because nothing is
/// written until editing ends, typing past a too-small partial number ("5" on the way to
/// "50") is never clamped mid-entry.
///
/// Input the formatter rejects reverts to the last value, with a brief hint below the
/// field (also announced to VoiceOver) so the revert isn't silent.
struct DeferredNumberField<Value: Equatable>: View {
    @Binding private var value: Value
    private let title: String
    private let parse: (String) -> Value?
    private let format: (Value) -> String
    private let invalidInputMessage: String

    @State private var text: String = ""
    @State private var invalidInputHint: String?
    @State private var hintDismissTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    fileprivate init(
        title: String,
        value: Binding<Value>,
        invalidInputMessage: String,
        parse: @escaping (String) -> Value?,
        format: @escaping (Value) -> String
    ) {
        self.title = title
        self._value = value
        self.invalidInputMessage = invalidInputMessage
        self.parse = parse
        self.format = format
    }

    /// Formatter-backed field: `toValue`/`toNumber` convert between the bound value and the
    /// `NSNumber` the formatter reads and writes.
    fileprivate init(
        title: String,
        value: Binding<Value>,
        formatter: Formatter,
        toValue: @escaping (NSNumber) -> Value,
        toNumber: @escaping (Value) -> NSNumber
    ) {
        self.init(
            title: title,
            value: value,
            invalidInputMessage: Self.invalidInputMessage(for: formatter),
            parse: { text in
                var obj: AnyObject?
                guard formatter.getObjectValue(&obj, for: text, errorDescription: nil),
                      let number = obj as? NSNumber
                else { return nil }
                return toValue(number)
            },
            format: { formatter.string(for: toNumber($0)) ?? "" }
        )
    }

    var body: some View {
        TextField(title, text: $text)
            .focused($isFocused)
            .onAppear { text = formattedText(for: value) }
            .onChange(of: value) { _, newValue in
                guard !isFocused else { return }
                text = formattedText(for: newValue)
            }
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
            .onSubmit { commit() }
            .onDisappear {
                hintDismissTask?.cancel()
                commit(showsHintOnRevert: false)
            }
            .overlay(alignment: .bottomLeading) {
                if let invalidInputHint {
                    Label(invalidInputHint, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize()
                        .alignmentGuide(.bottom) { $0[.top] - 2 }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeOut(duration: 0.15), value: invalidInputHint)
    }

    /// "Enter a number", or the allowed range when the formatter has one.
    private static func invalidInputMessage(for formatter: Formatter) -> String {
        guard let numberFormatter = formatter as? NumberFormatter else { return "Enter a number" }
        switch (numberFormatter.minimum, numberFormatter.maximum) {
        case let (min?, max?):
            return "Enter a number from \(numberFormatter.string(from: min) ?? min.stringValue) to \(numberFormatter.string(from: max) ?? max.stringValue)"
        case let (min?, nil):
            return "Enter a number of at least \(numberFormatter.string(from: min) ?? min.stringValue)"
        case let (nil, max?):
            return "Enter a number up to \(numberFormatter.string(from: max) ?? max.stringValue)"
        case (nil, nil):
            return "Enter a number"
        }
    }

    private func showInvalidInputHint() {
        let message = invalidInputMessage
        invalidInputHint = message
        AccessibilityNotification.Announcement(message).post()
        hintDismissTask?.cancel()
        hintDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            invalidInputHint = nil
        }
    }

    private func formattedText(for value: Value) -> String {
        format(value)
    }

    private func commit(showsHintOnRevert: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = parse(trimmed) else {
            let reverted = formattedText(for: value)
            if showsHintOnRevert, text != reverted {
                showInvalidInputHint()
            }
            text = reverted
            return
        }
        invalidInputHint = nil
        // Only write when the number changed, so leaving an untouched field adds no undo step.
        if parsed != value {
            value = parsed
        }
        // Show what the binding kept, which may be clamped to its allowed range.
        text = formattedText(for: value)
    }
}

extension DeferredNumberField where Value == Double {
    init(_ title: String = "", value: Binding<Double>, formatter: Formatter) {
        self.init(
            title: title,
            value: value,
            formatter: formatter,
            toValue: { $0.doubleValue },
            toNumber: { NSNumber(value: $0) }
        )
    }
}

extension DeferredNumberField where Value == Int {
    init(_ title: String = "", value: Binding<Int>, formatter: Formatter) {
        self.init(
            title: title,
            value: value,
            formatter: formatter,
            toValue: { $0.intValue },
            toNumber: { NSNumber(value: $0) }
        )
    }
}

extension DeferredNumberField {
    /// Format-style field, the deferred counterpart of `TextField(_:value:format:)`.
    init<F: ParseableFormatStyle>(
        _ title: String = "",
        value: Binding<Value>,
        format: F
    ) where F.FormatInput == Value, F.FormatOutput == String {
        self.init(
            title: title,
            value: value,
            invalidInputMessage: "Enter a number",
            parse: { try? format.parseStrategy.parse($0) },
            format: { format.format($0) }
        )
    }
}
