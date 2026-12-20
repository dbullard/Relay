import SwiftUI

/// Offers to add the devices and connections an opened dashboard uses that this Mac doesn't have.
/// The tiles are already open behind it, and closing it any other way changes nothing.
struct MissingSetupSheet: View {
    let missing: MissingSetup
    /// Add what's missing, using the file's address for these, or nil to change nothing.
    let onFinish: (Set<UUID>?) -> Void

    @State private var switching: Set<UUID> = []

    private var items: [MissingSetup.Item] { missing.items }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !items.isEmpty { itemList }
                    if !missing.moves.isEmpty { moveList }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            #if os(macOS)
            .frame(height: listHeight)
            #endif
            Divider()

            HStack {
                Spacer()
                Button(items.isEmpty ? "Cancel" : "Not Now") { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(addTitle) { onFinish(switching) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        #if os(macOS)
        .frame(width: 460)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    // MARK: Lists

    private var itemList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .fontWeight(.medium)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var moveList: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Different address")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("Yours stays unless you switch.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(missing.moves) { move in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(move.title)
                            .fontWeight(.medium)
                        Text(move.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Picker("Address for \(move.title)", selection: usesTheirs(move.id)) {
                        Text("\(move.here) (\(RelayDeviceWording.thisDevice))").tag(false)
                        Text("\(move.there) (\(theirs))").tag(true)
                    }
                    #if os(macOS)
                    .pickerStyle(.radioGroup)
                    #else
                    .pickerStyle(.menu)
                    #endif
                    .labelsHidden()
                }
            }
        }
    }

    private func usesTheirs(_ id: UUID) -> Binding<Bool> {
        Binding {
            switching.contains(id)
        } set: { theirs in
            if theirs { switching.insert(id) } else { switching.remove(id) }
        }
    }

    #if os(macOS)
    /// Fits a short list without empty space, and scrolls a long one.
    private var listHeight: CGFloat {
        let rows = CGFloat(items.count) * 48
        let moves = missing.moves.isEmpty ? 0 : CGFloat(missing.moves.count) * 84 + (items.isEmpty ? 0 : 60)
        return min(max(rows + moves + 28, 84), 380)
    }
    #endif

    // MARK: Wording

    private var dashboard: String {
        switch missing.source {
        case .file(let name): "“\(name)”"
        case .linkedComputer(let name): name.isEmpty ? "This tab" : "The tab from \(name)"
        }
    }

    private var theirs: String {
        switch missing.source {
        case .file: "the file"
        case .linkedComputer(let name): name.isEmpty ? "the other computer" : name
        }
    }

    private var title: String {
        let device = RelayDeviceWording.thisDevice
        guard !items.isEmpty else {
            let count = missing.moves.count
            return count == 1
                ? "\(dashboard) has another address for \(missing.moves[0].title)"
                : "\(dashboard) has other addresses for \(count) devices and connections"
        }
        return "\(dashboard) uses \(items.count) \(noun) \(device) doesn’t have"
    }

    /// "devices", "connection", or "devices and connections".
    private var noun: String {
        let devices = items.count(where: \.isDevice)
        if devices == items.count { return devices == 1 ? "device" : "devices" }
        if devices == 0 { return items.count == 1 ? "connection" : "connections" }
        return "devices and connections"
    }

    private var explanation: String {
        let device = RelayDeviceWording.thisDevice
        return items.isEmpty
            ? "Yours stays unless you switch."
            : "Adding them changes nothing else on \(device). If you wait, they stay in the dashboard and Relay asks again next time."
    }

    private var addTitle: String {
        guard items.isEmpty else {
            return noun == "devices and connections" ? "Add All \(items.count)" : "Add \(items.count) \(noun.capitalized)"
        }
        return switching.isEmpty ? "Keep Mine" : "Switch Address"
    }
}
