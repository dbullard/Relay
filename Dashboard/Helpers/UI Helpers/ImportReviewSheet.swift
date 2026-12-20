import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// "Copy Setup from a Dashboard File": choose a file, see everything that would change, then
    /// make this Mac's devices and connections match it.
    func copySetupFromFile(isPresented: Binding<Bool>) -> some View {
        modifier(CopySetupFromFile(isChoosingFile: isPresented))
    }
}

private struct CopySetupFromFile: ViewModifier {
    @Binding var isChoosingFile: Bool
    @State private var review: ImportReview?
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $isChoosingFile,
                allowedContentTypes: [.prodlinkDashboard, .legacyProdlinkDashboard]
            ) { result in
                do {
                    let url = try result.get()
                    let payload = try DashboardDocument.Payload.read(from: url)
                    let mine = RelaySetup.current()
                    review = ImportReview(
                        fileName: url.deletingPathExtension().lastPathComponent, current: mine,
                        incoming: ImportedSetup(devices: payload.externalDevices, settings: payload.settings)
                            .aligned(to: mine).setup)
                } catch {
                    problem = error.localizedDescription
                }
            }
            .sheet(item: $review) { review in
                ImportReviewSheet(review: review) { copies in
                    if copies {
                        let mine = RelaySetup.current(), copy = review.result(from: mine)
                        copy.apply()
                        let kept = Set(copy.devices.devices.map(\.id))
                        DeletedDevices.note(mine.devices.devices.map(\.id).filter { !kept.contains($0) })
                    }
                    self.review = nil
                }
            }
            .alert("Couldn’t Read the File", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }
}

/// Lists what copying a file's setup changes on this Mac. Closing it any other way keeps
/// everything as it is.
private struct ImportReviewSheet: View {
    let review: ImportReview
    let onFinish: (_ copies: Bool) -> Void

    var body: some View {
        let changes = review.changes
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(changes.hasChanges
                     ? "Copy the setup from “\(review.fileName)”?"
                     : "\(RelayDeviceWording.thisDevice == "this Mac" ? "This Mac" : "This iPad") already matches “\(review.fileName)”")
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if changes.hasChanges {
                    Text(explanation(changes))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            if changes.hasChanges {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        section("Devices", changes.devices)
                        section("Connections", changes.connections)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
            }

            HStack {
                Spacer()
                Button(changes.hasChanges ? "Cancel" : "Done") { onFinish(false) }
                    .keyboardShortcut(.cancelAction)
                if changes.hasChanges {
                    // No Return key here: it can remove devices and can't be undone.
                    Button(
                        changes.removedCount > 0 ? "Copy Setup and Remove \(changes.removedCount)" : "Copy Setup",
                        role: changes.removedCount > 0 ? .destructive : nil
                    ) {
                        onFinish(true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(changes.removedCount > 0 ? .red : nil)
                }
            }
            .padding(20)
        }
        #if os(macOS)
        .frame(width: 540)
        .frame(height: changes.hasChanges ? 560 : nil)
        #endif
    }

    private func explanation(_ changes: ImportReview.Changes) -> String {
        let device = RelayDeviceWording.thisDevice
        return changes.removedCount == 0
            ? "Makes \(device)’s devices and connections match the file. Nothing is removed. This can’t be undone."
            : "Makes \(device)’s devices and connections match the file, and removes what isn’t in it. This can’t be undone."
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
        }
    }

    private var symbol: String {
        switch change.action {
        case .remove: "minus.circle"
        case .update: "arrow.triangle.2.circlepath"
        case .add: "plus.circle"
        }
    }

    private var color: Color {
        switch change.action {
        case .remove: .red
        case .update: .blue
        case .add: .green
        }
    }
}
