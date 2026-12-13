//
//  NetworkMIDISessionPanel.swift
//  Relay
//
//  Network MIDI (Apple's RTP-MIDI) for a DAW on another computer: shows this computer's
//  session, finds sessions on other computers over Bonjour, connects to one, and points a
//  DAW Transport tile at the session's ports. The DAW computer's side is set up in
//  Audio MIDI Setup; the footnote walks through it.
//

import SwiftUI
import CoreMIDI
import Network
import Combine

/// One network MIDI session found on another computer.
struct NetworkMIDIPeer: Identifiable, Equatable {
    /// The Bonjour service name, which is also how a connection names its host.
    let name: String
    let domain: String
    var isConnected: Bool

    var id: String { "\(name).\(domain)" }
}

/// What a session's connections need to know, in a form tests can build without CoreMIDI.
enum NetworkMIDISessionPeers {
    /// Bonjour results minus this computer's own session, sorted, each marked connected
    /// when the session already has a connection to it.
    static func peers(
        browsed: [(name: String, domain: String)],
        localName: String?,
        connectedNames: Set<String>
    ) -> [NetworkMIDIPeer] {
        var seen: Set<String> = []
        return browsed
            .filter { $0.name != localName }
            .filter { seen.insert($0.name).inserted }
            .map { NetworkMIDIPeer(name: $0.name, domain: $0.domain, isConnected: connectedNames.contains($0.name)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// This computer's network MIDI session (the one Audio MIDI Setup shows) plus a Bonjour
/// browse for sessions on other computers. Shared, and only browses while a panel shows it.
final class NetworkMIDISessionModel: ObservableObject {
    static let shared = NetworkMIDISessionModel()

    @Published private(set) var isEnabled = false
    @Published private(set) var sessionName = ""
    @Published private(set) var peers: [NetworkMIDIPeer] = []
    /// CoreMIDI unique IDs of the session's ports, for a tile's MIDI input and output.
    @Published private(set) var sourceID: Int32?
    @Published private(set) var destinationID: Int32?

    private var browser: NWBrowser?
    private var browsed: [(name: String, domain: String)] = []
    private var viewerCount = 0
    private var observers: [NSObjectProtocol] = []

    private var session: MIDINetworkSession { MIDINetworkSession.default() }

    private init() {}

    func panelAppeared() {
        viewerCount += 1
        guard viewerCount == 1 else { return }
        let center = NotificationCenter.default
        for name in [MIDINetworkNotificationSessionDidChange, MIDINetworkNotificationContactsDidChange] {
            observers.append(center.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
        startBrowsing()
    }

    func panelDisappeared() {
        viewerCount = max(0, viewerCount - 1)
        guard viewerCount == 0 else { return }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        browser?.cancel()
        browser = nil
    }

    /// Turns this computer's session on, as the Enabled box in Audio MIDI Setup does.
    func enableSession() {
        session.isEnabled = true
        refresh()
    }

    func connect(_ peer: NetworkMIDIPeer) {
        if !session.isEnabled { session.isEnabled = true }
        let host = MIDINetworkHost(name: peer.name, netServiceName: peer.name, netServiceDomain: peer.domain)
        session.addConnection(MIDINetworkConnection(host: host))
        refresh()
    }

    func disconnect(_ peer: NetworkMIDIPeer) {
        for connection in session.connections() where connection.host.netServiceName == peer.name || connection.host.name == peer.name {
            session.removeConnection(connection)
        }
        refresh()
    }

    func refresh() {
        let session = self.session
        isEnabled = session.isEnabled
        sessionName = session.networkName
        sourceID = Self.uniqueID(of: session.sourceEndpoint())
        destinationID = Self.uniqueID(of: session.destinationEndpoint())
        let connectedNames = Set(session.connections().flatMap { [$0.host.netServiceName, $0.host.name] }.compactMap { $0 })
        let newPeers = NetworkMIDISessionPeers.peers(
            browsed: browsed,
            localName: session.localName,
            connectedNames: connectedNames
        )
        if newPeers != peers { peers = newPeers }
    }

    private func startBrowsing() {
        browser?.cancel()
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: "_apple-midi._udp", domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [(name: String, domain: String)] = results.compactMap { result in
                if case let .service(name, _, domain, _) = result.endpoint { return (name, domain) }
                return nil
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.browsed = found
                    self?.refresh()
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private static func uniqueID(of endpoint: MIDIEndpointRef) -> Int32? {
        guard endpoint != 0 else { return nil }
        var uniqueID: Int32 = 0
        guard MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID) == noErr else { return nil }
        return uniqueID
    }
}

/// The DAW Transport inspector's Network MIDI section.
struct NetworkMIDISessionPanel: View {
    let inputID: Int32?
    let outputID: Int32?
    let onUseSession: (_ inputID: Int32, _ outputID: Int32) -> Void

    @ObservedObject private var model = NetworkMIDISessionModel.shared
    /// The computer picked to connect to. A whole campus can advertise network MIDI
    /// (iPads, phones), so it's a picker rather than a row per computer.
    @State private var chosenPeerID: NetworkMIDIPeer.ID?

    private var unconnectedPeers: [NetworkMIDIPeer] { model.peers.filter { !$0.isConnected } }
    private var connectedPeers: [NetworkMIDIPeer] { model.peers.filter(\.isConnected) }
    private var chosenPeer: NetworkMIDIPeer? { unconnectedPeers.first { $0.id == chosenPeerID } }

    private var tileUsesSession: Bool {
        guard let sourceID = model.sourceID, let destinationID = model.destinationID else { return false }
        return inputID == sourceID && outputID == destinationID
    }

    var body: some View {
        Group {
            ModuleSettingsRow("This computer") {
                if model.isEnabled {
                    Text(model.sessionName.isEmpty ? "On" : "On · \(model.sessionName)")
                        .foregroundStyle(.secondary)
                } else {
                    Button("Turn on network MIDI") { model.enableSession() }
                }
            }

            ForEach(connectedPeers) { peer in
                ModuleSettingsRow(peer.name) {
                    HStack(spacing: 8) {
                        Text("Connected").foregroundStyle(.secondary)
                        Button("Disconnect") { model.disconnect(peer) }
                    }
                }
            }

            if unconnectedPeers.isEmpty {
                if connectedPeers.isEmpty {
                    Text("No network MIDI sessions found on other computers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ModuleSettingsRow("DAW computer") {
                    HStack(spacing: 8) {
                        Picker("DAW computer", selection: $chosenPeerID) {
                            Text("Choose…").tag(NetworkMIDIPeer.ID?.none)
                            ForEach(unconnectedPeers) { peer in
                                Text(peer.name).tag(NetworkMIDIPeer.ID?.some(peer.id))
                            }
                        }
                        .labelsHidden()
                        Button("Connect") {
                            if let chosenPeer { model.connect(chosenPeer) }
                            chosenPeerID = nil
                        }
                        .disabled(chosenPeer == nil)
                    }
                }
            }

            if model.isEnabled, let sourceID = model.sourceID, let destinationID = model.destinationID, !tileUsesSession {
                Button("Use network MIDI for this tile") {
                    onUseSession(sourceID, destinationID)
                }
                .dashboardLinkButtonStyle()
            }
        }
        .onAppear { model.panelAppeared() }
        .onDisappear { model.panelDisappeared() }
    }

    /// The steps for the DAW computer, shown under the section.
    static func remoteSetupHelp(for dawType: DAWTransportType) -> String {
        let shared = "DAW on another computer: on that computer open Audio MIDI Setup, choose Window › Show MIDI Studio, then click the globe (Network). Add a session with +, tick Enabled, and set Who may connect to me to Anyone. Here, turn on network MIDI, pick that computer and click Connect, then Use network MIDI for this tile."
        switch dawType {
        case .proToolsHUI:
            return shared + " In Pro Tools on that computer: Setup › MIDI › MIDI Input Devices, enable the network session; Setup › Peripherals › MIDI Controllers, Type HUI, Receive From and Send To the network session."
        default:
            return shared + " In the DAW, choose the network session as the control surface's MIDI input and output."
        }
    }
}
