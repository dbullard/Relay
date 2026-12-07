import SwiftUI
import Network
import Combine

// MARK: - Section cards

/// How deep a card sits inside other cards, so nested cards get a smaller radius and
/// quieter title instead of repeating the outer card's look.
private struct DeviceCardDepthKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var deviceCardDepth: Int {
        get { self[DeviceCardDepthKey.self] }
        set { self[DeviceCardDepthKey.self] = newValue }
    }
}

/// Every section of a device page is drawn as a card: a rounded surface a step lighter
/// than the page, a hairline edge, and the section title above its content.
struct DeviceCardGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        DeviceCard(label: configuration.label, content: configuration.content)
    }
}

private struct DeviceCard<Label: View, Content: View>: View {
    let label: Label
    let content: Content
    @Environment(\.deviceCardDepth) private var depth

    var body: some View {
        VStack(alignment: .leading, spacing: depth == 0 ? 12 : 8) {
            label
                .font(depth == 0 ? .headline : .subheadline.weight(.semibold))
                .foregroundStyle(depth == 0 ? .primary : .secondary)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.deviceCardDepth, depth + 1)
                // SwiftUI resets a GroupBox style for boxes nested inside one, so set it again.
                .groupBoxStyle(DeviceCardGroupBoxStyle())
        }
        .padding(depth == 0 ? 16 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeviceCardBackground(cornerRadius: depth == 0 ? 14 : 9))
    }
}

/// A translucent fill, so a card inside a card comes out a step lighter in dark mode,
/// with an optional colour wash for the status card.
struct DeviceCardBackground: View {
    var cornerRadius: CGFloat = 14
    var tint: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(Color.primary.opacity(0.045))
            .overlay {
                if let tint {
                    shape.fill(
                        LinearGradient(
                            colors: [tint.opacity(0.20), tint.opacity(0.05)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

// MARK: - Status

/// Whether a device answers on the network, checked from its settings page. The checks
/// only open a connection or ask the console who it is; they never change anything.
@MainActor
final class DeviceStatusCheck: ObservableObject {
    enum State: Equatable {
        case notChecked
        case checking
        case online(Date)
        case noResponse
    }

    @Published private(set) var state: State = .notChecked
    /// Extra detail from a failed check, for the "Details" disclosure.
    @Published private(set) var details: String?

    /// Results outlive the page, so reopening a device shows what the last check found.
    private static var remembered: [String: (state: State, details: String?)] = [:]
    private var key = ""
    private var token = UUID()

    func show(rememberedFor key: String) {
        guard key != self.key else { return }
        self.key = key
        token = UUID()
        let saved = Self.remembered[key]
        state = saved?.state ?? .notChecked
        details = saved?.details
    }

    /// Starts a check whose result arrives through `finish`. Returns the token `finish` needs.
    @discardableResult
    func begin() -> UUID {
        token = UUID()
        state = .checking
        details = nil
        return token
    }

    func finish(online: Bool, details: String? = nil, token: UUID) {
        guard token == self.token else { return }
        state = online ? .online(Date()) : .noResponse
        self.details = online ? nil : details
        Self.remembered[key] = (state, self.details)
    }

    func checkTCP(host: String, port: UInt16) {
        let token = begin()
        Task {
            let online = await Self.tcpAnswers(host: host, port: port)
            finish(online: online, token: token)
        }
    }

    func checkOSC(host: String, port: UInt16, address: String) {
        let token = begin()
        Task {
            let online = await Self.oscAnswers(host: host, port: port, address: address)
            finish(online: online, token: token)
        }
    }

    /// Asks a DiGiCo console for its name. The console replies to the port set for this Mac
    /// under External Control, not to the sending socket, so a listener is held open on
    /// `replyPort` for the length of the check.
    func checkDiGiCo(host: String, consolePort: UInt16, replyPort: UInt16, listenerOwner: String) {
        let token = begin()
        Task {
            let client = DiGiCoOSCClient()
            OSCManager.shared.setAuxiliaryListeningPorts([replyPort], owner: listenerOwner)
            var consoleName: String?
            var failure: String?
            do {
                try await client.configure(consoleHost: host, consolePort: consolePort, localPort: replyPort)
                // Give a newly opened listener a moment to bind before the reply comes back.
                try? await Task.sleep(nanoseconds: 200_000_000)
                consoleName = await client.query(address: "/Console/Name/?", timeout: 2.0)
            } catch {
                failure = error.localizedDescription
            }
            client.disconnect()
            OSCManager.shared.setAuxiliaryListeningPorts([], owner: listenerOwner)
            finish(
                online: consoleName != nil,
                details: failure ?? "The console only answers a computer set up under External Control. Check that this Mac is listed there with Send set to \(replyPort).",
                token: token
            )
        }
    }

    private nonisolated static let probeQueue = DispatchQueue(label: "Relay.DeviceStatusCheck")

    /// True when a TCP connection opens within the timeout. The connection is closed at once.
    nonisolated static func tcpAnswers(host: String, port: UInt16, timeout: TimeInterval = 3) async -> Bool {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        return await withCheckedContinuation { continuation in
            let once = ProbeOnce(continuation) { connection.cancel() }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.resolve(true)
                case .failed, .waiting, .cancelled:
                    // `.waiting` is how a refused connection or a missing route shows up.
                    once.resolve(false)
                default:
                    break
                }
            }
            connection.start(queue: probeQueue)
            probeQueue.asyncAfter(deadline: .now() + timeout) { once.resolve(false) }
        }
    }

    /// True when the device replies to a single OSC message (X32/M32 `/xinfo`) in time.
    nonisolated static func oscAnswers(host: String, port: UInt16, address: String, timeout: TimeInterval = 2) async -> Bool {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
        let probe = await OSCCodec.encode(message: OSCMessage(address: address))
        return await withCheckedContinuation { continuation in
            let once = ProbeOnce(continuation) { connection.cancel() }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: probe, completion: .contentProcessed { error in
                        if error != nil { once.resolve(false) }
                    })
                    connection.receiveMessage { data, _, _, error in
                        once.resolve(error == nil && !(data ?? Data()).isEmpty)
                    }
                case .failed, .cancelled:
                    once.resolve(false)
                default:
                    break
                }
            }
            connection.start(queue: probeQueue)
            probeQueue.asyncAfter(deadline: .now() + timeout) { once.resolve(false) }
        }
    }
}

/// Resumes a probe's continuation exactly once, whichever of the connection states or
/// the timeout gets there first.
private nonisolated final class ProbeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private let cleanup: @Sendable () -> Void

    init(_ continuation: CheckedContinuation<Bool, Never>, cleanup: @escaping @Sendable () -> Void) {
        self.continuation = continuation
        self.cleanup = cleanup
    }

    func resolve(_ value: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return }
        cleanup()
        pending.resume(returning: value)
    }
}

/// The card at the top of a device page: is it answering, where Relay reaches it, and
/// when its names were last read.
struct DeviceStatusCard: View {
    @ObservedObject var check: DeviceStatusCheck
    /// "10.11.60.114 · port 10023"
    let address: String
    /// "32 channel names read Today at 10:58 AM", when the device has names.
    let namesSummary: String?
    /// The console's Enabled switch is off: Relay won't send to it, so there's nothing to check.
    let isTurnedOff: Bool
    let onCheck: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Look {
        case online, noResponse, notChecked, checking, turnedOff
    }

    private var look: Look {
        if isTurnedOff { return .turnedOff }
        switch check.state {
        case .online: return .online
        case .noResponse: return .noResponse
        case .notChecked: return .notChecked
        case .checking: return .checking
        }
    }

    private var tint: Color {
        switch look {
        case .online: return .green
        case .noResponse: return .orange
        case .checking: return .accentColor
        case .notChecked, .turnedOff: return .gray
        }
    }

    private var symbol: String {
        switch look {
        case .online: return "checkmark"
        case .noResponse: return "exclamationmark"
        case .checking: return "ellipsis"
        case .notChecked: return "questionmark"
        case .turnedOff: return "pause.fill"
        }
    }

    private var title: String {
        switch look {
        case .online: return "Online"
        case .noResponse: return "No Response"
        case .checking: return "Checking…"
        case .notChecked: return "Not Checked"
        case .turnedOff: return "Turned Off"
        }
    }

    private func subtitle(now: Date) -> String {
        switch look {
        case .online:
            if case .online(let at) = check.state {
                let seconds = now.timeIntervalSince(at)
                let when = seconds < 60 ? "just now" : at.formatted(date: .omitted, time: .shortened)
                return "\(address) · checked \(when)"
            }
            return address
        case .noResponse:
            return "Check that it's on and on the same network as this \(DeviceStatusCard.thisDevice), and that the IP is right."
        case .turnedOff:
            return "Relay won't send anything to this console until you turn it back on."
        case .checking, .notChecked:
            return address
        }
    }

    static var thisDevice: String {
        #if os(macOS)
        return "Mac"
        #else
        return "iPad"
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.18))
                    Circle()
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.pulse, options: .repeating, isActive: look == .checking && !reduceMotion)
                }
                .frame(width: 42, height: 42)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .contentTransition(.opacity)
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(subtitle(now: context.date))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)

                Spacer(minLength: 8)

                if look != .turnedOff {
                    Button(action: onCheck) {
                        Label("Check Now", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(look == .checking)
                }
            }

            if let namesSummary, look != .turnedOff {
                Divider().opacity(0.6)
                Label(namesSummary, systemImage: "character.textbox")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if look == .noResponse, let details = check.details, !details.isEmpty {
                DisclosureGroup("Details") {
                    Text(details)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
            }
        }
        .padding(16)
        .background(DeviceCardBackground(cornerRadius: 14, tint: tint))
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: look)
    }
}

// MARK: - Channel names

/// "Today at 10:58 AM", "Yesterday at 6:02 PM", "Dec 1, 2026 at 9:15 AM".
enum DeviceReadTime {
    static func string(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// A channel number in a small tinted capsule, shared by the read-only and editable tiles.
private struct ChannelNumberBadge: View {
    let channel: Int

    var body: some View {
        Text("\(channel)")
            .font(.caption.weight(.bold).monospacedDigit())
            .foregroundStyle(.tint)
            .frame(minWidth: 26, minHeight: 20)
            .padding(.horizontal, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            .accessibilityLabel("Channel \(channel)")
    }
}

/// Names read from a device, as a grid of tiles. Long lists start folded to the first rows.
struct ChannelNameGrid: View {
    let names: [(channel: Int, name: String)]
    var foldedCount: Int = 12

    @State private var showsAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visible: [(channel: Int, name: String)] {
        showsAll || names.count <= foldedCount ? names : Array(names.prefix(foldedCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(visible, id: \.channel) { row in
                    HStack(spacing: 8) {
                        ChannelNumberBadge(channel: row.channel)
                        let trimmed = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        Text(trimmed.isEmpty ? "No name" : trimmed)
                            .font(.callout)
                            .foregroundStyle(trimmed.isEmpty ? .tertiary : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .accessibilityElement(children: .combine)
                }
            }

            if names.count > foldedCount {
                Button(showsAll ? "Show Fewer" : "Show All \(names.count)") {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { showsAll.toggle() }
                }
                .buttonStyle(.borderless)
                .font(.footnote)
            }
        }
    }
}

/// One editable channel name. The prompt shows what the device itself calls the channel,
/// so a blank field visibly means "use that name".
struct ChannelNameField: View {
    let channel: Int
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 8) {
            ChannelNumberBadge(channel: channel)
            TextField("Channel \(channel) name", text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .font(.callout)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
    }
}

/// A short note under a card's controls: readable size, secondary colour, wraps.
struct DeviceCardNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
