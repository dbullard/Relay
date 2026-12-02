import SwiftUI

/// Popover editor for an operator-only rundown note.
/// Return saves, Shift-Return adds a line break, Esc cancels.
struct PCORundownNoteEditor: View {
    @Binding var text: String
    let onCommit: () -> Void
    let onCancel: () -> Void

    @FocusState private var isFocused: Bool

    init(text: Binding<String>, onCommit: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self._text = text
        self.onCommit = onCommit
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField("Note", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(3...8)
                .focused($isFocused)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) {
                        text.append("\n")
                    } else {
                        onCommit()
                    }
                    return .handled
                }
                #if os(macOS)
                .onExitCommand(perform: onCancel)
                #endif

            Button("Done", action: onCommit)
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
        .frame(width: 280)
        .onAppear { isFocused = true }
    }
}
