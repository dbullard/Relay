import Combine
import Foundation

/// Keeps one read-only client running for each KLANG processor set up in Settings > Devices
/// (and turned on there), and publishes what each one knows about once a second.
@MainActor
final class KLANGProcessorHub: ObservableObject {
    static let shared = KLANGProcessorHub()

    /// Newest snapshot per device, refreshed once a second and only when something changed.
    @Published private(set) var snapshots: [UUID: KLANGProcessorClient.Snapshot] = [:]

    private var clients: [UUID: KLANGProcessorClient] = [:]
    private var devicesCancellable: AnyCancellable?
    private var timer: Timer?

    init() {}

    func start() {
        guard devicesCancellable == nil else { return }
        devicesCancellable = ExternalDevicesStore.shared.$devices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in self?.reconcile(devices) }
    }

    func client(for deviceID: UUID) -> KLANGProcessorClient? { clients[deviceID] }

    func snapshot(for deviceID: UUID) -> KLANGProcessorClient.Snapshot? { snapshots[deviceID] }

    /// The client configuration for `device`, or nil when Relay shouldn't read it.
    static func configuration(for device: ExternalDeviceConfig, uid: String) -> KLANGProcessorClient.Configuration? {
        guard device.kind == .klangProcessor, device.isEnabled else { return nil }
        let host = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        return KLANGProcessorClient.Configuration(
            host: host,
            port: device.port > 0 ? device.port : KLANGProtocol.processorPort,
            uid: uid
        )
    }

    private func reconcile(_ devices: [ExternalDeviceConfig]) {
        var wanted: [UUID: KLANGProcessorClient.Configuration] = [:]
        // The UID is only made (and saved) once there's a processor to read.
        if devices.contains(where: { $0.kind == .klangProcessor }) {
            let uid = KLANGClientIdentity.uid()
            for device in devices {
                if let configuration = Self.configuration(for: device, uid: uid) { wanted[device.id] = configuration }
            }
        }
        for (id, client) in clients where wanted[id] != client.configuration {
            client.stop()
            clients.removeValue(forKey: id)
        }
        for (id, configuration) in wanted where clients[id] == nil {
            let client = KLANGProcessorClient(configuration: configuration)
            clients[id] = client
            client.start()
        }
        refresh()

        if clients.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func refresh() {
        let next = clients.mapValues(\.snapshot)
        if next != snapshots { snapshots = next }
    }
}

// MARK: - Console Meters

/// Per-mix output levels for the Console Meters module, read from the hub's client for the
/// device (so the meters and the device page share one connection). "Channel" n is mix n.
@MainActor
final class KLANGMeterSource: ConsoleMeterSource {
    private let deviceID: UUID

    init(deviceID: UUID) {
        self.deviceID = deviceID
    }

    var latestFrame: ConsoleMeterFrame? {
        guard let client = KLANGProcessorHub.shared.client(for: deviceID) else { return nil }
        let meters = client.meters
        guard let at = meters.outputsAt else { return nil }
        return ConsoleMeterFrame(levelsDB: meters.mixLevelsDB, receivedAt: at)
    }

    var failureReason: String? {
        guard let client = KLANGProcessorHub.shared.client(for: deviceID) else {
            return "Relay isn't reading this processor. Check its address in Settings > Devices."
        }
        switch client.snapshot.phase {
        case .failed(let reason): return reason
        case .versionMismatch: return "The processor refused Relay's KLANG version. Update the processor to KOS 6.1 or later."
        default: return nil
        }
    }

    /// Meters arrive about 4–10 times a second, sometimes in bursts.
    var staleAfter: TimeInterval { 2 }

    func start() {}
    func stop() {}
    func setChannels(_ channels: [Int]) {}
}
