import SwiftUI

struct DashboardKeyboardShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    private struct SectionModel: Identifiable {
        let id = UUID()
        let title: String
        let items: [(keys: String, action: String, notes: String?)]
    }

    private let sections: [SectionModel] = [
        SectionModel(
            title: "Tabs",
            items: [
                ("Cmd + T", "New Tab", nil),
                ("Cmd + [", "Select Previous Tab", "Also Cmd + Shift + [ or Control + Shift + Tab. Works in Live Mode"),
                ("Cmd + ]", "Select Next Tab", "Also Cmd + Shift + ] or Control + Tab. Works in Live Mode"),
                ("Cmd + Option + [", "Select First Tab", "Works in Live Mode"),
                ("Cmd + Option + ]", "Select Last Tab", "Works in Live Mode")
            ]
        ),
        SectionModel(
            title: "View",
            items: [
                ("Cmd + K", "Command Palette", "Search and run any command, or jump to a tab or tile"),
                ("Cmd + L", "Toggle Live Mode", "Live Mode ends only with this or the live menu, never with a double-tap"),
                ("Cmd + Control + H", "Hold or Resume Automations", "Works in Live Mode"),
                ("Cmd + 1", "Switch to Canvas View", nil),
                ("Cmd + 2", "Switch to Automation View", nil),
                ("Cmd + Control + S", "Show or Hide Tile or Node Overview", nil),
                ("Cmd + Option + I", "Show or Hide Inspector", nil),
                ("Cmd + + or Cmd + =", "Zoom In", nil),
                ("Cmd + -", "Zoom Out", nil),
                ("Cmd + 0", "Actual Size", nil),
                ("Cmd + '", "Toggle Show Grid", nil),
                ("Cmd + Shift + '", "Toggle Snap to Grid", nil),
                ("Cmd + ;", "Toggle Show Guides", nil),
                ("Cmd + Option + T", "Toggle Auto-Hide Toolbar", nil)
            ]
        ),
        SectionModel(
            title: "Window",
            items: [
                ("Cmd + Control + V", "Show Variables", "Mac only"),
                ("Cmd + Control + R", "Show Rosters", "Mac only")
            ]
        ),
        SectionModel(
            title: "Editing",
            items: [
                ("Cmd + Shift + N", "Add Tile or Node", "At the pointer when it's over the canvas"),
                ("Cmd + C", "Copy Selected Tiles or Nodes", nil),
                ("Cmd + X", "Cut Selected Tiles or Nodes", nil),
                ("Cmd + V", "Paste Tiles or Nodes", "Works across tabs and dashboards"),
                ("Cmd + A", "Select All Tiles or Nodes", nil),
                ("Cmd + D", "Duplicate Selected Tile or Node", nil),
                ("Cmd + Option + C", "Copy Style", "The selected tile's look, without its size or modules"),
                ("Cmd + Option + V", "Paste Style", "Onto the selected tiles. Doesn't change the clipboard"),
                ("Cmd + G", "Group Selected Tiles", nil),
                ("Delete", "Delete Selected Tiles or Nodes", "Edit Mode only"),
                ("Cmd + Shift + H", "Hide or Show Selected", nil)
            ]
        ),
        SectionModel(
            title: "File",
            items: [
                ("Cmd + N", "New Dashboard", nil),
                ("Cmd + O", "Open", nil),
                ("Cmd + Shift + 0", "Show or Close Home", nil),
                ("Cmd + S", "Save", nil),
                ("Cmd + Shift + S", "Save As", nil),
                ("Cmd + ,", "Settings", nil)
            ]
        )
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Keyboard Shortcuts")
                        .font(.title2.bold())
                    Text("Quick reference for dashboard navigation and common actions.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.title)
                                .font(.headline)

                            ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 14) {
                                    Text(item.keys)
                                        .font(.system(.body, design: .monospaced).weight(.semibold))
                                        .frame(width: 170, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.action)
                                            .foregroundStyle(.primary)
                                        if let notes = item.notes,
                                           !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            Text(notes)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.secondary.opacity(0.08))
                        )
                    }
                }
            }

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 420, idealHeight: 560)
    }
}
