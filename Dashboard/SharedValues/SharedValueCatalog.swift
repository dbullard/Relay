import Foundation

struct ClockFormatPreference: Codable, Equatable {
    var pattern: String
    /// Nil follows the device's current time zone.
    var timeZoneIdentifier: String? = nil

    func formatted(_ date: Date, defaultTimeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? defaultTimeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

enum ClockFormatPreferences {
    private static let storageKey = "relay_clock_variable_formats_v1"

    static func load() -> [String: ClockFormatPreference] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let preferences = try? JSONDecoder().decode([String: ClockFormatPreference].self, from: data) else { return [:] }
        return preferences
    }

    static func save(_ preference: ClockFormatPreference, for key: String) {
        var preferences = load()
        preferences[key] = preference
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}

/// What the catalog reports for one KLANG processor.
struct KLANGSharedValueSource: Equatable {
    var deviceID: UUID
    var deviceName: String
    var snapshot: KLANGProcessorClient.Snapshot
    /// Live level per mix (louder side), mix 1 first, or empty.
    var mixLevelsDB: [Float] = []
}

/// What a KLANG processor's per-channel values are built from. It leaves out read times
/// and meters, so it only changes when a channel's gain, mute or visibility does (or the
/// processor goes on or offline), and the values can ride the stable catalog path.
struct KLANGChannelValuesInput: Equatable {
    var deviceID: UUID
    var deviceName: String
    var isOnline: Bool
    /// Channels by input, by mix number.
    var channelsByMix: [Int: [Int: KLANGChannel]]

    init(_ source: KLANGSharedValueSource) {
        deviceID = source.deviceID
        deviceName = source.deviceName
        isOnline = source.snapshot.phase == .online
        channelsByMix = source.snapshot.state.mixes.mapValues(\.channels)
    }
}

struct SharedValueCatalogObservation: Equatable {
    let key: String
    let name: String
    let payload: SharedValuePayload
    let status: SharedValueStatus

    init(key: String, name: String, payload: SharedValuePayload, status: SharedValueStatus = .live) {
        self.key = key
        self.name = name
        self.payload = payload
        self.status = status
    }
}

/// Builds the app-wide, read-only variables from state Relay already holds locally.
/// Keys contain persisted source identities; names are labels and can change safely.
enum SharedValueCatalog {
    /// Everything the catalog reports: `liveObservations` then `stableObservations`.
    static func observations(
        now: Date,
        timeZone: TimeZone = .current,
        clockFormats: [String: ClockFormatPreference] = [:],
        tabs: [DashboardTab],
        devices: [ExternalDeviceConfig] = [],
        proPresenterStatuses: [UUID: ProPresenterSlideStatus] = [:],
        disconnectedGroupIDs: Set<String> = [],
        transcriptionPayloads: [UUID: TranscriptOutputPayload] = [:],
        klangSources: [KLANGSharedValueSource] = [],
        music: [(app: MusicPlayerApp, snapshot: MusicPlayerSnapshot)] = [],
        pcoLiveSources: [PCOLiveSharedValueSource] = []
    ) -> [SharedValueCatalogObservation] {
        liveObservations(
            now: now, timeZone: timeZone, clockFormats: clockFormats,
            proPresenterStatuses: proPresenterStatuses, transcriptionPayloads: transcriptionPayloads,
            klangSources: klangSources, music: music, pcoLiveSources: pcoLiveSources
        ) + stableObservations(tabs: tabs, devices: devices, disconnectedGroupIDs: disconnectedGroupIDs)
    }

    /// Each DAW Transport tile's transport: `daw_<id>_state` (stopped, playing, recording),
    /// `_playing`, `_recording` and `_counter`. Nothing for a tile whose DAW hasn't sent its
    /// transport lights yet.
    static func dawTransportObservations(_ statuses: [UUID: DAWTransportStatus]) -> [SharedValueCatalogObservation] {
        var result: [SharedValueCatalogObservation] = []
        for (moduleID, status) in statuses {
            guard let phase = status.phase else { continue }
            let prefix = "daw_\(moduleID.uuidString.prefix(8))"
            let base = "daw:\(moduleID):"
            let dataStatus: SharedValueStatus = status.connection == .connected || status.connection == .paused ? .live : .disconnected
            result.append(.init(key: base + "state", name: prefix + "_state", payload: .text(phase.rawValue), status: dataStatus))
            result.append(.init(key: base + "playing", name: prefix + "_playing", payload: .boolean(phase.isRolling), status: dataStatus))
            result.append(.init(key: base + "recording", name: prefix + "_recording", payload: .boolean(phase == .recording), status: dataStatus))
            if let counter = status.counter {
                result.append(.init(key: base + "counter", name: prefix + "_counter", payload: .text(counter), status: dataStatus))
            }
        }
        return result
    }

    /// Whether each device Relay is watching answers. A device that's still connecting has no
    /// reading, so its last one goes out of date instead of claiming it's offline.
    /// Companion has its own value for this, ending in `_connected`.
    static func onlineObservations(_ entries: [ConnectionHealthEntry]) -> [SharedValueCatalogObservation] {
        entries.compactMap { entry in
            // "shure.<device id>"
            let parts = entry.id.split(separator: ".", maxSplits: 1).map(String.init)
            guard entry.state != .connecting, parts.count == 2, parts[0] != "companion", UUID(uuidString: parts[1]) != nil else { return nil }
            return SharedValueCatalogObservation(
                key: "integration:\(parts[1]):\(parts[0])\(onlineKeySuffix)",
                name: "integration_\(entry.name)_online",
                payload: .boolean(entry.state == .online)
            )
        }
    }

    private static let onlineKeySuffix = "_online"

    /// The device and its kind ("shure") when `binding` is one of the values above.
    static func onlineDevice(of binding: SharedValueBinding) -> (id: UUID, kind: String)? {
        guard case let .system(key) = binding, key.hasPrefix("integration:"), key.hasSuffix(onlineKeySuffix) else { return nil }
        let parts = key.split(separator: ":")
        guard parts.count == 3, let id = UUID(uuidString: String(parts[1])) else { return nil }
        return (id, String(parts[2].dropLast(onlineKeySuffix.count)))
    }

    /// Values that change from pass to pass: clocks, ProPresenter, transcription, KLANG
    /// and the music player.
    static func liveObservations(
        now: Date,
        timeZone: TimeZone = .current,
        clockFormats: [String: ClockFormatPreference] = [:],
        proPresenterStatuses: [UUID: ProPresenterSlideStatus] = [:],
        transcriptionPayloads: [UUID: TranscriptOutputPayload] = [:],
        klangSources: [KLANGSharedValueSource] = [],
        music: [(app: MusicPlayerApp, snapshot: MusicPlayerSnapshot)] = [],
        pcoLiveSources: [PCOLiveSharedValueSource] = [],
        midiTimecode: LinkTimecodeFollowerClock.Reading? = nil,
        companion: [(profile: CompanionProfile, reading: CompanionReading)] = []
    ) -> [SharedValueCatalogObservation] {
        var result: [SharedValueCatalogObservation] = []
        let dateFormatter = posixFormatter("yyyy-MM-dd", timeZone: timeZone)
        let timeFormatter = posixFormatter("HH:mm:ss", timeZone: timeZone)
        let weekdayFormatter = posixFormatter("EEEE", timeZone: timeZone)
        let formattedDate = clockFormats["clock:date"]?.formatted(now, defaultTimeZone: timeZone) ?? dateFormatter.string(from: now)
        let formattedTime = clockFormats["clock:time"]?.formatted(now, defaultTimeZone: timeZone) ?? timeFormatter.string(from: now)
        result.append(.init(key: "clock:date", name: "clock_local_date", payload: .text(formattedDate)))
        result.append(.init(key: "clock:time", name: "clock_local_time", payload: .text(formattedTime)))
        result.append(.init(key: "clock:weekday", name: "clock_weekday", payload: .text(weekdayFormatter.string(from: now))))
        result.append(.init(key: "clock:unix", name: "clock_unix_timestamp", payload: .number(now.timeIntervalSince1970.rounded(.towardZero))))
        result.append(.init(key: "clock:timezone", name: "clock_timezone", payload: .text(timeZone.identifier)))

        for (moduleID, status) in proPresenterStatuses {
            let prefix = "propresenter_\(moduleID.uuidString.prefix(8))"
            let base = "propresenter:\(moduleID):"
            result.append(.init(key: base + "connected", name: prefix + "_connected", payload: .boolean(status.isConnected)))
            let dataStatus: SharedValueStatus = status.isConnected ? .live : .disconnected
            if let name = status.presentationName, !name.isEmpty {
                result.append(.init(key: base + "presentation", name: prefix + "_presentation", payload: .text(name), status: dataStatus))
            }
            if let index = status.slideIndex {
                result.append(.init(key: base + "slide_number", name: prefix + "_slide_number", payload: .number(Double(index + 1)), status: dataStatus))
            }
            if let total = status.slideTotal {
                result.append(.init(key: base + "slide_total", name: prefix + "_slide_total", payload: .number(Double(total)), status: dataStatus))
            }
            if let text = status.slideText, !text.isEmpty {
                result.append(.init(key: base + "slide_text", name: prefix + "_slide_text", payload: .text(text), status: dataStatus))
            }
            if let group = status.groupName, !group.isEmpty {
                result.append(.init(key: base + "group", name: prefix + "_group", payload: .text(group), status: dataStatus))
            }
        }

        for (tileID, payload) in transcriptionPayloads {
            let prefix = "transcription_\(tileID.uuidString.prefix(8))"
            if let entry = payload.latestEntry {
                result.append(.init(key: "transcription:\(tileID):text", name: prefix + "_latest_text", payload: .text(entry.displayText)))
                result.append(.init(key: "transcription:\(tileID):source", name: prefix + "_source", payload: .text(entry.sourceDisplayName)))
                result.append(.init(key: "transcription:\(tileID):final", name: prefix + "_is_final", payload: .boolean(entry.isFinal)))
            }
            result.append(.init(key: "transcription:\(tileID):input_level", name: prefix + "_input_level", payload: .number(payload.inputLevel)))
        }

        for source in klangSources {
            result.append(contentsOf: klangObservations(source))
        }
        for player in music {
            result.append(contentsOf: musicObservations(app: player.app, snapshot: player.snapshot))
        }
        for source in pcoLiveSources {
            result.append(contentsOf: pcoLiveObservations(source, now: now))
        }
        if let midiTimecode {
            result.append(contentsOf: midiTimecodeObservations(midiTimecode))
        }
        for source in companion {
            result.append(contentsOf: companionObservations(profile: source.profile, reading: source.reading))
        }
        return result
    }

    /// The values chosen from a Companion, and whether it's answering; nothing if none are chosen. Keys use what Companion
    /// calls each value, so taking one away and choosing it again brings back the same variable.
    static func companionObservations(profile: CompanionProfile, reading: CompanionReading) -> [SharedValueCatalogObservation] {
        guard !profile.watchedValues.isEmpty else { return [] }
        let isConnected = reading.link == .connected
        let key = "companion:\(profile.id):"
        let connection = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Always live, so an automation can act on Companion going away.
        var result: [SharedValueCatalogObservation] = [.init(
            key: key + "connected",
            name: connection.isEmpty || connection.lowercased() == "companion" ? "companion_connected" : "companion_\(connection)_connected",
            payload: .boolean(isConnected)
        )]
        for variable in profile.watchedValues {
            guard let payload = reading.values[variable] else { continue }
            result.append(.init(
                key: companionKey(for: variable, profileID: profile.id), name: companionValueName(for: variable),
                payload: payload, status: isConnected ? .live : .disconnected
            ))
        }
        return result
    }

    static func companionValueName(for variable: CompanionVariable) -> String {
        switch variable {
        case .connection(let label, let variableName): "companion_\(label)_\(variableName)"
        case .custom(let variableName): "companion_\(variableName)"
        }
    }

    static func companionKey(for variable: CompanionVariable, profileID: UUID) -> String {
        switch variable {
        case .connection(let label, let name): return "companion:\(profileID):variable:\(label):\(name)"
        case .custom(let name): return "companion:\(profileID):custom:\(name)"
        }
    }

    /// A music player (Spotify on this Mac, or on the account's device): whether Relay can read it, what's playing and the volume.
    /// Track values are left out while nothing is loaded rather than set to empty text.
    static func musicObservations(app: MusicPlayerApp, snapshot: MusicPlayerSnapshot) -> [SharedValueCatalogObservation] {
        let key = "music:\(app.rawValue):"
        let name = app.valueNamePrefix
        let ready = snapshot.availability == .ready
        let status: SharedValueStatus = ready ? .live : .disconnected
        var result: [SharedValueCatalogObservation] = [
            .init(key: key + "connected", name: name + "_connected", payload: .boolean(ready)),
            .init(key: key + "playing", name: name + "_playing", payload: .boolean(snapshot.isPlaying), status: status),
            .init(key: key + "state", name: name + "_state", payload: .text(ready ? snapshot.playback.rawValue : "unavailable"), status: status)
        ]
        if let volume = snapshot.volume {
            result.append(.init(key: key + "volume", name: name + "_volume", payload: .number(Double(volume)), status: status))
        }
        if let track = snapshot.track {
            result.append(.init(key: key + "title", name: name + "_title", payload: .text(track.title), status: status))
            result.append(.init(key: key + "artist", name: name + "_artist", payload: .text(track.artist), status: status))
            result.append(.init(key: key + "album", name: name + "_album", payload: .text(track.album), status: status))
            result.append(.init(key: key + "now_playing", name: name + "_now_playing", payload: .text(track.summary), status: status))
        }
        if let from = snapshot.contextName, !from.isEmpty {
            result.append(.init(key: key + "playing_from", name: name + "_playing_from", payload: .text(from), status: status))
        }
        return result
    }

    /// The incoming MIDI timecode (every MIDI input merged, as a Timecode tile's Automatic
    /// source shows it). Nothing until timecode has arrived at least once. Refreshed with the
    /// other values (every 0.5\u{2013}2 s), so for cues use the Timecode trigger, not these.
    static func midiTimecodeObservations(_ reading: LinkTimecodeFollowerClock.Reading) -> [SharedValueCatalogObservation] {
        guard let frame = reading.frame, let rate = reading.rate else { return [] }
        let running = reading.status == .locked || reading.status == .freewheel
        let status: SharedValueStatus = reading.status == .noSignal || reading.status == .lost ? .disconnected : .live
        let seconds = (reading.position ?? Double(frame)) / max(1, rate.framesPerSecond)
        return [
            .init(key: "timecode:midi:value", name: "timecode_midi", payload: .text(TimecodeMath.format(frame: frame, rate: rate)), status: status),
            .init(key: "timecode:midi:running", name: "timecode_midi_running", payload: .boolean(running), status: status),
            .init(key: "timecode:midi:seconds", name: "timecode_midi_seconds", payload: .number((seconds * 100).rounded() / 100), status: status)
        ]
    }

    /// A tab's Planning Center LIVE values, while something on this computer follows its plan.
    /// Keys sit under the tab's other Planning Center values. The countdown is the item's full
    /// length (LIVE tiles can show other countdowns).
    static func pcoLiveObservations(_ source: PCOLiveSharedValueSource, now: Date) -> [SharedValueCatalogObservation] {
        var result: [SharedValueCatalogObservation] = []
        let key = "planningcenter:\(source.tabID):live:"
        let name = "planning_center_\(source.tabName)_live_"
        let status: SharedValueStatus = source.isFresh ? .live : .stale
        let state = source.state
        result.append(.init(key: key + "running", name: name + "running", payload: .boolean(state.isRunning), status: status))
        let serverNow = now.addingTimeInterval(source.serverClockOffset)
        guard let readout = PCOLiveClock.readout(state: state, outline: source.outline, mode: .fullItemLength, now: serverNow) else {
            return result
        }
        func text(_ field: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            result.append(.init(key: key + field, name: name + field, payload: .text(value), status: status))
        }
        text("current_title", readout.current?.title)
        text("current_type", readout.current?.type)
        text("next_title", readout.next?.title)
        text("controller", state.controller?.name)
        text("service_time", readout.serviceTimeName)
        if let remaining = readout.remainingSeconds {
            result.append(.init(key: key + "remaining_seconds", name: name + "remaining_seconds", payload: .number(Double(remaining)), status: status))
            text("remaining", PCOLiveClock.format(seconds: remaining, signed: true))
            result.append(.init(key: key + "overrun", name: name + "overrun", payload: .boolean(remaining < 0), status: status))
        }
        if let elapsed = readout.itemElapsedSeconds {
            result.append(.init(key: key + "elapsed_seconds", name: name + "elapsed_seconds", payload: .number(Double(max(0, elapsed))), status: status))
        }
        if let drift = readout.driftSeconds {
            result.append(.init(key: key + "drift_seconds", name: name + "drift_seconds", payload: .number(Double(drift)), status: status))
        }
        return result
    }

    /// A KLANG processor's connection, unit, mixes and input names. Keys use the device id
    /// and mix/input numbers, so renaming a mix keeps the same value.
    static func klangObservations(_ source: KLANGSharedValueSource) -> [SharedValueCatalogObservation] {
        var result: [SharedValueCatalogObservation] = []
        let key = "klang:\(source.deviceID):"
        let name = "klang_\(source.deviceName)"
        let snapshot = source.snapshot
        let isOnline = snapshot.phase == .online
        let status: SharedValueStatus = isOnline ? .live : .disconnected
        result.append(.init(key: key + "connected", name: name + "_connected", payload: .boolean(isOnline)))
        if let unit = snapshot.state.unit {
            if !unit.unitName.isEmpty {
                result.append(.init(key: key + "unit_name", name: name + "_unit_name", payload: .text(unit.unitName), status: status))
            }
            if !unit.kos.isEmpty {
                result.append(.init(key: key + "kos", name: name + "_kos", payload: .text(unit.kos), status: status))
            }
        }
        for mix in snapshot.state.sortedMixes {
            let mixKey = key + "mix:\(mix.number):"
            let mixName = name + "_mix_\(mix.number)"
            if !mix.name.isEmpty {
                result.append(.init(key: mixKey + "name", name: mixName + "_name", payload: .text(mix.name), status: status))
            }
            if let level = mix.outputLevelDB {
                result.append(.init(key: mixKey + "output_level_db", name: mixName + "_output_level_db", payload: .number(level), status: status))
            }
            let index = mix.number - 1
            if isOnline, index >= 0, index < source.mixLevelsDB.count {
                let level = (Double(source.mixLevelsDB[index]) * 10).rounded() / 10
                result.append(.init(key: mixKey + "meter_db", name: mixName + "_meter_db", payload: .number(level)))
            }
        }
        for (input, inputName) in snapshot.state.inputNames.sorted(by: { $0.key < $1.key }) {
            result.append(.init(key: key + "input:\(input):name", name: name + "_input_\(input)_name", payload: .text(inputName), status: status))
        }
        return result
    }

    /// Per mix: how many channels are muted, and each shown channel's gain and mute.
    /// About 1,000 values on a 12-mix processor, so they go through the stable catalog path
    /// (re-applied only when `input` changes) instead of every live pass.
    static func klangChannelObservations(_ input: KLANGChannelValuesInput) -> [SharedValueCatalogObservation] {
        var result: [SharedValueCatalogObservation] = []
        let key = "klang:\(input.deviceID):"
        let name = "klang_\(input.deviceName)"
        let status: SharedValueStatus = input.isOnline ? .live : .disconnected
        for (mix, channels) in input.channelsByMix.sorted(by: { $0.key < $1.key }) where !channels.isEmpty {
            let mixKey = key + "mix:\(mix):"
            let mixName = name + "_mix_\(mix)"
            let muted = channels.values.filter(\.isMuted).count
            result.append(.init(key: mixKey + "muted_count", name: mixName + "_muted_count", payload: .number(Double(muted)), status: status))
            for channel in channels.values.sorted(by: { $0.input < $1.input }) where channel.isVisible {
                let channelKey = mixKey + "input:\(channel.input):"
                let channelName = mixName + "_input_\(channel.input)"
                let gain = (channel.gainDB * 10).rounded() / 10
                result.append(.init(key: channelKey + "gain_db", name: channelName + "_gain_db", payload: .number(gain), status: status))
                result.append(.init(key: channelKey + "muted", name: channelName + "_muted", payload: .boolean(channel.isMuted), status: status))
            }
        }
        return result
    }

    /// Creating a DateFormatter is slow, and this runs every pass: keep one per format and zone.
    private static var posixFormatters: [String: DateFormatter] = [:]

    private static func posixFormatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let key = format + "|" + timeZone.identifier
        if let formatter = posixFormatters[key] { return formatter }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        posixFormatters[key] = formatter
        return formatter
    }

    /// Values that change only when their inputs do: synced computers, rosters, Planning
    /// Center and integrations. The coordinator rebuilds these only when tabs, devices or
    /// disconnected sync groups change.
    static func stableObservations(
        tabs: [DashboardTab],
        devices: [ExternalDeviceConfig] = [],
        disconnectedGroupIDs: Set<String> = []
    ) -> [SharedValueCatalogObservation] {
        var result: [SharedValueCatalogObservation] = []
        for tab in tabs {
            if let groupID = tab.syncGroupID, !tab.syncIsOwner {
                let label = tab.syncOwnerDeviceName.isEmpty ? tab.name : tab.syncOwnerDeviceName
                result.append(.init(
                    key: "computer:\(groupID):connected",
                    name: "computer_\(label)_connected",
                    payload: .boolean(!disconnectedGroupIDs.contains(groupID))
                ))
            }
            for (rowIndex, row) in tab.rosterRows.enumerated() {
                let rowStatus: SharedValueStatus = tab.syncGroupID.map(disconnectedGroupIDs.contains) == true && !tab.syncIsOwner ? .disconnected : .live
                var structuredRow: [String: String] = [:]
                for column in tab.rosterColumns {
                    let text = row.values[column.id.uuidString]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !text.isEmpty else { continue }
                    structuredRow[column.title] = text
                    result.append(.init(
                        key: "roster:\(tab.id):\(row.id):\(column.id)",
                        name: "roster_\(tab.name)_row_\(rowIndex + 1)_\(column.title)",
                        payload: .text(text), status: rowStatus
                    ))
                }
                if let json = canonicalJSON(structuredRow), !structuredRow.isEmpty {
                    result.append(.init(
                        key: "roster:\(tab.id):\(row.id):json",
                        name: "roster_\(tab.name)_row_\(rowIndex + 1)_data",
                        payload: .payload(json), status: rowStatus
                    ))
                }
            }
            result.append(contentsOf: planningCenterObservations(for: tab))
        }

        for device in devices {
            result.append(.init(
                key: "integration:\(device.id):enabled",
                name: "integration_\(device.name)_enabled",
                payload: .boolean(device.isEnabled)
            ))
        }

        for device in devices where device.kind == .audioConsole {
            for channel in device.digicoInputChannels {
                let name = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                result.append(.init(
                    key: "console:\(device.id):input:\(channel.channel):name",
                    name: "console_\(device.name)_input_\(channel.channel)_name",
                    payload: .text(name)
                ))
            }
            for channel in device.digicoDiscoveredChannels {
                let name = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                result.append(.init(
                    key: "console:\(device.id):\(channel.channelType.rawValue):\(channel.index):name",
                    name: "console_\(device.name)_\(channel.channelType.rawValue)_\(channel.index)_name",
                    payload: .text(name)
                ))
            }
        }

        return result
    }

    private static func planningCenterObservations(for tab: DashboardTab) -> [SharedValueCatalogObservation] {
        guard tab.serviceTypeID != nil || tab.planID != nil else { return [] }
        var result: [SharedValueCatalogObservation] = []
        let keyPrefix = "planningcenter:\(tab.id):"
        let namePrefix = "planning_center_\(tab.name)"

        func add(_ field: String, _ label: String, _ text: String?) {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            result.append(.init(key: keyPrefix + field, name: namePrefix + "_" + label, payload: .text(text)))
        }

        add("service_type_id", "service_type_id", tab.serviceTypeID)
        add("service_type_name", "service_type_name", tab.serviceTypeName)
        add("plan_id", "plan_id", tab.planID)
        add("plan_title", "plan_title", tab.planTitle)
        add("plan_date", "plan_date", tab.planDateLabel)
        add("service_time", "service_time", tab.serviceTimeName)
        add("team_name", "team_name", tab.teamName)

        let currentSnapshotKey = PCOTileView.makeTabSnapshotKey(
            serviceTypeID: tab.serviceTypeID, planID: tab.planID, serviceTimeName: tab.serviceTimeName
        )
        guard tab.pcoSnapshotKey == currentSnapshotKey else { return result }

        for (index, row) in tab.pcoCachedRundownRows.enumerated() {
            let key = "rundown:\(row.id):"
            let label = "rundown_\(row.order ?? index + 1)"
            add(key + "title", label + "_title", row.title)
            add(key + "key", label + "_key", row.keyText)
            add(key + "type", label + "_type", row.type)
            add(key + "length", label + "_length", row.lengthText)
            add(key + "arrangement", label + "_arrangement", row.arrangementText)
            add(key + "leader", label + "_leader", row.leaderText)
            add(key + "bpm", label + "_bpm", row.bpmText)
            add(key + "ccli", label + "_ccli", row.ccliText)
            add(key + "sequence", label + "_sequence", row.sequenceText)
            add(key + "notes", label + "_notes", row.notesText)
            let selectedTime = tab.serviceTimeName.flatMap { row.timeTextsByLabel[$0] }
                ?? row.timeTextsByLabel.sorted(by: { $0.key < $1.key }).first?.value
            add(key + "time", label + "_time", selectedTime)
            if let order = row.order {
                result.append(.init(key: keyPrefix + key + "order", name: namePrefix + "_" + label + "_order", payload: .number(Double(order))))
            }
            result.append(.init(key: keyPrefix + key + "is_header", name: namePrefix + "_" + label + "_is_header", payload: .boolean(row.isHeader)))
        }

        var assignmentOccurrences: [String: Int] = [:]
        for row in tab.pcoCachedTeamAssignments {
            let identity = row.personID.map { "\($0)|\(row.positionName)" }
                ?? "\(row.teamName ?? "")|\(row.positionName)|\(row.personName)"
            let slug = normalizeSharedValueName(identity)
            let occurrence = assignmentOccurrences[slug, default: 0] + 1
            assignmentOccurrences[slug] = occurrence
            let key = "assignment:\(slug):\(occurrence):"
            let label = "assignment_\(row.positionName)_\(row.personName)_\(occurrence)"
            add(key + "person", label + "_person", row.personName)
            add(key + "position", label + "_position", row.positionName)
            add(key + "team", label + "_team", row.teamName)
            add(key + "status", label + "_status", row.status.rawValue)
            add(key + "service_times", label + "_service_times", row.serviceTimeLabels.joined(separator: ", "))
        }
        return result
    }

    private static func canonicalJSON(_ object: [String: String]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

enum SharedValueExpression {
    /// The values `expression` is made from.
    static func names(in expression: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"#\{([^}]+)\}"#) else { return [] }
        return regex.matches(in: expression, range: NSRange(expression.startIndex..., in: expression)).compactMap {
            Range($0.range(at: 1), in: expression).map {
                normalizeSharedValueName(expression[$0].replacingOccurrences(of: "shared:", with: ""))
            }
        }
    }

    static func evaluate(_ expression: String, type: SharedValueType, resolve: (String) -> SharedValuePayload?) -> SharedValuePayload? {
        let pattern = #"#\{([^}]+)\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(expression.startIndex..., in: expression)
        let matches = regex.matches(in: expression, range: range)
        var expanded = expression
        for match in matches.reversed() {
            guard let full = Range(match.range, in: expanded),
                  let keyRange = Range(match.range(at: 1), in: expression) else { return nil }
            let name = String(expression[keyRange]).replacingOccurrences(of: "shared:", with: "")
            guard let value = resolve(name) else { return nil }
            expanded.replaceSubrange(full, with: value.displayValue)
        }
        switch type {
        case .text: return .text(expanded)
        case .number:
            guard let number = ArithmeticParser.parse(expanded), number.isFinite else { return nil }
            return .number(number)
        case .boolean:
            return evaluateBoolean(expanded).map(SharedValuePayload.boolean)
        case .payload: return nil
        }
    }

    private static func evaluateBoolean(_ expression: String) -> Bool? {
            let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = trimmed.range(of: "||") {
                guard let lhs = evaluateBoolean(String(trimmed[..<range.lowerBound])),
                      let rhs = evaluateBoolean(String(trimmed[range.upperBound...])) else { return nil }
                return lhs || rhs
            }
            if let range = trimmed.range(of: "&&") {
                guard let lhs = evaluateBoolean(String(trimmed[..<range.lowerBound])),
                      let rhs = evaluateBoolean(String(trimmed[range.upperBound...])) else { return nil }
                return lhs && rhs
            }
            if trimmed.hasPrefix("!") { return evaluateBoolean(String(trimmed.dropFirst())).map { !$0 } }
            if trimmed == "true" { return true }
            if trimmed == "false" { return false }
            for op in [">=", "<=", "==", "!=", ">", "<"] {
                if let range = trimmed.range(of: op) {
                    let left = String(trimmed[..<range.lowerBound])
                    let right = String(trimmed[range.upperBound...])
                    guard let lhs = ArithmeticParser.parse(left), let rhs = ArithmeticParser.parse(right) else { return nil }
                    let result: Bool = switch op {
                    case ">=": lhs >= rhs
                    case "<=": lhs <= rhs
                    case "==": lhs == rhs
                    case "!=": lhs != rhs
                    case ">": lhs > rhs
                    default: lhs < rhs
                    }
                    return result
                }
            }
            return nil
    }
}

private struct ArithmeticParser {
    private let input: [Character]
    private var index = 0
    init(_ text: String) { input = Array(text.filter { !$0.isWhitespace }) }
    static func parse(_ text: String) -> Double? {
        var parser = ArithmeticParser(text)
        return parser.parse()
    }
    mutating func parse() -> Double? {
        guard let result = sum(), index == input.count else { return nil }
        return result
    }
    private mutating func sum() -> Double? {
        guard var result = product() else { return nil }
        while let op = peek(), op == "+" || op == "-" {
            index += 1
            guard let rhs = product() else { return nil }
            result = op == "+" ? result + rhs : result - rhs
        }
        return result
    }
    private mutating func product() -> Double? {
        guard var result = factor() else { return nil }
        while let op = peek(), op == "*" || op == "/" {
            index += 1
            guard let rhs = factor(), op != "/" || rhs != 0 else { return nil }
            result = op == "*" ? result * rhs : result / rhs
        }
        return result
    }
    private mutating func factor() -> Double? {
        if peek() == "-" { index += 1; return factor().map { -$0 } }
        if peek() == "(" {
            index += 1
            guard let value = sum(), peek() == ")" else { return nil }
            index += 1
            return value
        }
        let start = index
        while let c = peek(), c.isNumber || c == "." { index += 1 }
        guard index > start else { return nil }
        return Double(String(input[start..<index]))
    }
    private func peek() -> Character? { index < input.count ? input[index] : nil }
}

/// One tab's Planning Center LIVE state for the shared values.
struct PCOLiveSharedValueSource: Equatable {
    let tabID: UUID
    let tabName: String
    let state: PCOLiveState
    let outline: PCOLivePlanOutline?
    /// False once polls have stopped succeeding.
    let isFresh: Bool
    let serverClockOffset: TimeInterval
}
