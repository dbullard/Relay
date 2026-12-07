#if os(macOS)
import SwiftUI

/// Device-page card for sharing a DiGiCo console's DiGiCo Pad connection with a DiGiCo iPad.
struct DiGiCoIPadShareCard: View {
    let device: ExternalDeviceConfig

    @ObservedObject private var controller = DiGiCoIPadShareController.shared
    @State private var settings = DiGiCoIPadShareSettings()
    @State private var ipadHostText = ""
    @FocusState private var ipadHostFocused: Bool

    private static let portFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.allowsFloats = false
        f.minimum = 1
        f.maximum = 65535
        f.usesGroupingSeparator = false
        return f
    }()

    private var replyPort: UInt16 { DiGiCoConsoleSyncService.consoleReplyPort(for: device) }
    private var problem: String? { settings.problem(consoleReplyPort: replyPort) }
    /// Wired and Wi-Fi can both be on the show network, so each side gets the address this Mac
    /// actually uses to reach it.
    private var macIPForIPad: String {
        DiGiCoOSCHub.localIPv4String(toward: settings.ipadHost)
            ?? NetworkUtils.currentIPv4()
            ?? "this Mac's IP address"
    }
    private var macIPForConsole: String {
        DiGiCoOSCHub.localIPv4String(toward: device.host)
            ?? NetworkUtils.currentIPv4()
            ?? "this Mac's IP address"
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Share this console with a DiGiCo iPad", isOn: Binding(
                    get: { settings.isEnabled },
                    set: { settings.isEnabled = $0; commit() }
                ))

                DeviceCardNote("The console enables only one DiGiCo Pad, and Relay uses it. With sharing on, the iPad connects to this Mac instead and Relay passes its control through, so both work at once.")

                if settings.isEnabled {
                    HStack {
                        Text("iPad IP address")
                        TextField("192.168.1.50", text: $ipadHostText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 150)
                            .focused($ipadHostFocused)
                            .onSubmit { commitHost() }
                            .onChange(of: ipadHostFocused) { _, focused in
                                if !focused { commitHost() }
                            }
                    }
                    HStack {
                        Text("iPad sends to port")
                        DeferredNumberField("Port", value: portBinding(\.relayListenPort), formatter: Self.portFormatter)
                            .frame(width: 80)
                        Text("iPad listens on port")
                            .padding(.leading, 8)
                        DeferredNumberField("Port", value: portBinding(\.ipadListenPort), formatter: Self.portFormatter)
                            .frame(width: 80)
                    }

                    Toggle("Announce this Mac to the iPad as the console", isOn: Binding(
                        get: { settings.announcesToIPad },
                        set: { settings.announcesToIPad = $0; commit() }
                    ))
                    DeviceCardNote("Passes the console's network announcement on to this iPad only, with this Mac's address in it, so the app finds a console where it connects. Turn it off if the iPad app connects without it.")

                    if let problem {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("In the DiGiCo app on the iPad, connect to this Mac instead of the console:")
                            Text("•  Console IP: \(macIPForIPad)")
                            Text("•  Port the app sends to: \(String(settings.relayListenPort))")
                            Text("•  Port the app listens on: \(String(settings.ipadListenPort))")
                            Text("On the console, the DiGiCo Pad entry points at this Mac (\(macIPForConsole)). It receives on port \(String(device.port)) and sends to port \(String(replyPort)), the Send Port and Receive Port above. Use that entry's ports here, which can differ from the console's other OSC entries.")
                                .padding(.top, 4)
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                        statusView
                    }

                    DeviceCardNote("This Mac stays awake while sharing is on. If it sleeps or Relay quits, the iPad loses the console until it's switched back to a direct connection (see DiGiCo Pad Help).")
                }
            }
        } label: {
            Label("DiGiCo iPad Sharing", systemImage: "ipad.and.arrow.forward")
        }
        .onAppear(perform: load)
        .onChange(of: device.id) { _, _ in load() }
    }

    @ViewBuilder
    private var statusView: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let _ = controller.revision
            if let stats = controller.stats(for: device.id) {
                VStack(alignment: .leading, spacing: 2) {
                    switch stats.state {
                    case .running:
                        Label("Relaying", systemImage: "arrow.left.arrow.right.circle.fill")
                            .foregroundStyle(.green)
                    case .failed(let reason):
                        Label(reason, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    case .stopped:
                        Label("Stopped", systemImage: "pause.circle")
                            .foregroundStyle(.secondary)
                    }
                    Text("From console: \(Self.summary(count: stats.packetsFromConsole, last: stats.lastFromConsoleAt, now: context.date))")
                    Text("From iPad: \(Self.summary(count: stats.packetsFromIPad, last: stats.lastFromIPadAt, now: context.date))")
                    if settings.announcesToIPad {
                        if let announcementProblem = stats.announcementProblem {
                            Text(announcementProblem)
                                .foregroundStyle(.orange)
                        } else {
                            Text("Console announcements passed on: \(stats.announcementsForwarded)")
                        }
                    }
                    if stats.relayMeterSlots > 0 || stats.meterSlotConflicts > 0 {
                        Text("Relay meters: \(stats.relayMeterSlots)" + (stats.meterSlotConflicts > 0 ? ", \(stats.meterSlotConflicts) given up to the iPad" : ""))
                    }
                    if stats.packetsFromOtherHosts > 0, let other = stats.lastOtherHost {
                        Text("Ignored \(stats.packetsFromOtherHosts) packets from \(other). Check the iPad IP address.")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.footnote)
            } else if !device.isEnabled {
                Text("Turn the console on to start sharing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func summary(count: Int, last: Date?, now: Date) -> String {
        guard let last else { return "nothing yet" }
        let seconds = max(0, Int(now.timeIntervalSince(last)))
        let ago = seconds < 1 ? "just now" : "\(seconds) s ago"
        return "\(count) packets, last \(ago)"
    }

    private func portBinding(_ keyPath: WritableKeyPath<DiGiCoIPadShareSettings, UInt16>) -> Binding<Int> {
        Binding(
            get: { Int(settings[keyPath: keyPath]) },
            set: { newValue in
                let clamped = UInt16(max(1, min(65535, newValue)))
                guard clamped != settings[keyPath: keyPath] else { return }
                settings[keyPath: keyPath] = clamped
                commit()
            }
        )
    }

    private func load() {
        settings = controller.settings(for: device.id)
        ipadHostText = settings.ipadHost
    }

    private func commitHost() {
        let trimmed = ipadHostText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != settings.ipadHost else { return }
        settings.ipadHost = trimmed
        commit()
    }

    private func commit() {
        controller.setSettings(settings, for: device.id)
    }
}
#endif
