import Combine
import Foundation

/// Keeps one client running for each KLANG processor set up in Settings > Devices (and turned
/// on there), and publishes what each one knows about once a second. Changes to a processor
/// go through `perform`, which checks `KLANGControlStore` first.
@MainActor
final class KLANGProcessorHub: ObservableObject {
    static let shared = KLANGProcessorHub()

    /// Newest snapshot per device, refreshed once a second and only when something changed.
    @Published private(set) var snapshots: [UUID: KLANGProcessorClient.Snapshot] = [:]

    private var clients: [UUID: KLANGProcessorClient] = [:]
    private var devicesCancellable: AnyCancellable?
    private var timer: Timer?
    private var limiters: [UUID: KLANGWriteLimiter] = [:]
    /// The mix Relay last cued on each processor (absent when off). The processor doesn't
    /// report its cue, so a cue set from KLANG:app doesn't show here.
    @Published private(set) var cuedMixes: [UUID: Int] = [:]
    let control: KLANGControlStore

    init(control: KLANGControlStore = .shared) {
        self.control = control
    }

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
        guard next != snapshots else { return }
        snapshots = next
        // Carry each change's check result into the log.
        for snapshot in next.values {
            for record in snapshot.writes where record.status != .sent {
                let (status, detail) = Self.logStatus(record.status)
                control.update(record.id, status: status, detail: detail)
            }
        }
    }

    // MARK: Control

    /// Carries out `command` on a processor if its control settings allow it, and logs what
    /// it sent. `source` says what asked ("Automation", "Button", "Cue tile").
    @discardableResult
    func perform(
        _ command: KLANGCommand,
        deviceID: UUID?,
        source: String,
        now: Date = Date()
    ) -> Result<KLANGControlLogEntry, KLANGControlRefusal> {
        let device = deviceID.flatMap { id in ExternalDevicesStore.shared.devices.first { $0.id == id } }
        let snapshot = deviceID.flatMap { snapshots[$0] ?? clients[$0]?.snapshot }
        let planned = Self.write(
            for: command, device: device,
            control: deviceID.map(control.settings(for:)) ?? KLANGControlSettings(),
            snapshot: snapshot
        )
        let write: KLANGWrite
        switch planned {
        case .failure(let refusal): return .failure(refusal)
        case .success(let planned): write = planned
        }
        guard let device, let client = clients[device.id], let snapshot else {
            return .failure(.notConnected(device?.name ?? "The processor"))
        }
        guard limiters[device.id, default: KLANGWriteLimiter()].allow(now: now) else { return .failure(.rateLimited) }

        let entry = KLANGControlLogEntry(
            id: UUID(),
            date: now,
            deviceID: device.id,
            summary: Self.summary(of: write, state: snapshot.state),
            source: source,
            status: write.isCheckable ? .sent : .delivered,
            detail: nil
        )
        control.append(entry)
        client.send(write, id: entry.id)
        if case .engineerCue(let mix) = write {
            cuedMixes[device.id] = mix == 0 ? nil : mix
        }
        return .success(entry)
    }

    static func logStatus(_ status: KLANGProcessorClient.WriteRecord.Status) -> (KLANGControlLogEntry.Status, String?) {
        switch status {
        case .sent: return (.sent, nil)
        case .confirmed: return (.confirmed, nil)
        case .notApplied: return (.notApplied, "The processor still shows the old setting.")
        case .unconfirmed: return (.unconfirmed, "Relay couldn\u{2019}t read the mix again to check.")
        case .delivered: return (.delivered, nil)
        case .notSent(let reason): return (.notSent, reason)
        }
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
            return "Relay isn't reading this processor. Check its address in Settings › External Devices."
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
