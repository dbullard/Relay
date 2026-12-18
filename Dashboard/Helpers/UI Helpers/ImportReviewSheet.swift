import SwiftUI

/// Lists what opening a file, or importing a tab, would change on this Mac for each choice.
/// Closing it any other way keeps everything as it is.
struct ImportReviewSheet: View {
    let review: ImportReview
    /// The choice, or nil to keep this Mac's setup.
    let onFinish: (ImportReview.Choice?) -> Void

    @State private var choice: ImportReview.Choice = .merge

    var body: some View {
        let changes = review.changes(for: choice)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Your tiles are already open. Choose what happens to the devices and connections on \(RelayDeviceWording.thisDevice).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker("Devices and connections", selection: $choice) {
                    Text("Merge").tag(ImportReview.Choice.merge)
                    Text("Replace").tag(ImportReview.Choice.replace)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(explanation(changes))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 12)

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("Devices", changes.devices)
                    section("Connections", changes.connections)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(choice) // Each choice's list starts at its top.
            Divider()

            buttons(changes)
                .padding(20)
        }
        #if os(macOS)
        .frame(width: 540, height: 560)
        #endif
    }

    private var title: String {
        switch review.source {
        case .file(let name):
            "“\(name)” has different devices or connections"
        case .linkedComputer(let name):
            "\(name.isEmpty ? "The other computer" : name) has different devices or connections"
        }
    }

    private func explanation(_ changes: ImportReview.Changes) -> String {
        let device = RelayDeviceWording.thisDevice
        switch choice {
        case .merge where !changes.hasChanges:
            return "Merge has nothing to add or update."
        case .merge:
            return "Adds what’s missing and updates devices you both have. Connections already set up on \(device) stay as they are, and nothing is removed."
        case .replace where !changes.hasChanges:
            return "Replace has nothing to change."
        case .replace where changes.removedCount == 0:
            return "Makes \(device) match \(review.source.noun). Nothing is removed. This can’t be undone."
        case .replace:
            return "Makes \(device) match \(review.source.noun), and removes what isn’t there. This can’t be undone."
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ changes: [ImportReview.Change]) -> some View {
        if !changes.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 6)
                ForEach(changes) { change in
                    Divider()
                    ImportReviewRow(change: change)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    private func buttons(_ changes: ImportReview.Changes) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                keepButton
                Spacer()
                applyButton(changes)
            }
            VStack(spacing: 10) {
                applyButton(changes)
                keepButton
            }
        }
    }

    private var keepButton: some View {
        Button(RelayDeviceWording.thisDevice == "this Mac" ? "Keep This Mac As It Is" : "Keep This iPad As It Is") {
            onFinish(nil)
        }
        .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder
    private func applyButton(_ changes: ImportReview.Changes) -> some View {
        switch choice {
        case .merge:
            Button(changes.hasChanges ? "Merge \(changes.changedCount) \(changes.changedCount == 1 ? "Change" : "Changes")" : "Merge") {
                onFinish(.merge)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!changes.hasChanges)
        case .replace:
            // No Return key here: it can remove devices and can't be undone.
            Button(changes.removedCount > 0 ? "Replace and Remove \(changes.removedCount)" : "Replace", role: .destructive) {
                onFinish(.replace)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!changes.hasChanges)
        }
    }
}

private struct ImportReviewRow: View {
    let change: ImportReview.Change

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label(label, systemImage: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(color)
                .frame(minWidth: 88, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(change.title)
                        .fontWeight(.medium)
                    Text(change.subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(change.details, id: \.self) { detail in
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        switch change.action {
        case .remove: "Remove"
        case .update: "Update"
        case .add: "Add"
        case .keep: "Keep"
        }
    }

    private var symbol: String {
        switch change.action {
        case .remove: "minus.circle"
        case .update: "arrow.triangle.2.circlepath"
        case .add: "plus.circle"
        case .keep: "checkmark.circle"
        }
    }

    private var color: Color {
        switch change.action {
        case .remove: .red
        case .update: .blue
        case .add: .green
        case .keep: .secondary
        }
    }
}
