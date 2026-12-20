//
//  ResolumeComposition.swift
//  Relay
//
//  Resolume's composition (`GET /api/v1/composition`) read into layers, clips and columns.
//  Pure parsing, no networking: the playback tile and the Resolume automation node share it.
//

import Foundation

nonisolated struct ResolumeComposition: Equatable {
    var name: String?
    var bpm: Double?
    var layers: [ResolumeLayer]
    var columns: [ResolumeColumn]
    /// Arena only: Avenue has no layer groups.
    var groups: [ResolumeLayerGroup] = []
    /// The open deck. Resolume only lists this deck's clips.
    var deckName: String?
    /// The composition's master fader, 0...1.
    var master: Double = 1
    var isBypassed: Bool = false
}

nonisolated struct ResolumeLayer: Equatable {
    /// 1-based, as Resolume numbers layers.
    var index: Int
    var name: String
    var clips: [ResolumeClipSlot]
    /// The clip Resolume is playing on this layer, if any. A clip that is only previewing
    /// doesn't count.
    var playingClip: ResolumeClipSlot?
    var id: Int64?
    /// The clip Resolume itself names as active on this layer. Unlike `playingClip` it can be
    /// one started from a deck that is no longer open, which isn't in `clips`.
    var activeClip: ResolumeClipSlot?
    /// The layer's opacity and master faders together, 0...1.
    var opacity: Double = 1
    var isBypassed: Bool = false
    var isSolo: Bool = false

    /// What is on this layer, whichever deck it came from.
    var currentClip: ResolumeClipSlot? { playingClip ?? activeClip }
}

nonisolated struct ResolumeLayerGroup: Equatable {
    var name: String
    var layerIDs: [Int64]
    /// The group's opacity and master faders together, 0...1.
    var opacity: Double = 1
    var isBypassed: Bool = false
    var isSolo: Bool = false
}

nonisolated struct ResolumeClipSlot: Equatable {
    var id: Int64?
    var layerIndex: Int
    /// 1-based, as Resolume numbers clips.
    var clipIndex: Int
    var name: String
    var isEmpty: Bool
    var isPlaying: Bool
    var positionParamID: Int64?
    var positionMs: Double?
    var durationMs: Double?
    var speed: Double = 1
    var isPaused: Bool = false
    /// True for "play once" modes. Loop, bounce, random and unknown modes are treated as looping.
    var playsOnce: Bool = false
    /// The thumbnail's `last_update` stamp. The tile reloads the image when it changes.
    var thumbnailLastUpdate: String?
    /// Resolume's shared placeholder, used for clips with no video or audio.
    var thumbnailIsDefault: Bool = false
}

nonisolated struct ResolumeColumn: Equatable {
    var index: Int
    var name: String
}

nonisolated extension ResolumeComposition {
    /// `connected` values that mean the clip is playing in the output.
    static let playingStates: Set<String> = ["Connected", "Connected & previewing"]

    static func parse(_ json: [String: Any]) -> ResolumeComposition {
        let layersJSON = json["layers"] as? [[String: Any]] ?? []
        let layers = layersJSON.enumerated().map { offset, layerJSON in
            parseLayer(layerJSON, index: offset + 1)
        }
        let columnsJSON = json["columns"] as? [[String: Any]] ?? []
        let columns = columnsJSON.enumerated().map { offset, columnJSON in
            ResolumeColumn(index: offset + 1, name: displayName(paramString(columnJSON["name"]), index: offset + 1, fallback: "Column"))
        }
        let bpm = paramNumber((json["tempocontroller"] as? [String: Any])?["tempo"])
        let groupsJSON = json["layergroups"] as? [[String: Any]] ?? []
        let decksJSON = json["decks"] as? [[String: Any]] ?? []
        let openDeck = decksJSON.enumerated().first { paramBool($0.element["selected"]) }
        return ResolumeComposition(
            name: paramString(json["name"]),
            bpm: bpm,
            layers: layers,
            columns: columns,
            groups: groupsJSON.enumerated().map { offset, group in parseGroup(group, index: offset + 1) },
            deckName: openDeck.map { displayName(paramString($0.element["name"]), index: $0.offset + 1, fallback: "Deck") },
            master: faderLevel(json["master"]),
            isBypassed: paramBool(json["bypassed"])
        )
    }

    private static func parseGroup(_ json: [String: Any], index: Int) -> ResolumeLayerGroup {
        ResolumeLayerGroup(
            name: displayName(paramString(json["name"]), index: index, fallback: "Group"),
            layerIDs: (json["layers"] as? [[String: Any]] ?? []).compactMap { int64($0["id"]) },
            opacity: opacity(of: json),
            isBypassed: paramBool(json["bypassed"]),
            isSolo: paramBool(json["solo"])
        )
    }

    /// A layer's or group's opacity fader times its master fader.
    private static func opacity(of json: [String: Any]) -> Double {
        faderLevel((json["video"] as? [String: Any])?["opacity"]) * faderLevel(json["master"])
    }

    /// Where a fader sits between its ends, 0...1. A missing fader counts as fully up, so the
    /// tile never claims a layer is faded when Resolume didn't say so.
    private static func faderLevel(_ value: Any?) -> Double {
        guard let value = value as? [String: Any], let level = number(value["value"]) else { return 1 }
        let low = number(value["min"]) ?? 0, high = number(value["max"]) ?? 1
        guard level.isFinite, high > low else { return 1 }
        return min(max((level - low) / (high - low), 0), 1)
    }

    private static func paramBool(_ value: Any?) -> Bool {
        (value as? [String: Any])?["value"] as? Bool ?? false
    }

    private static func parseLayer(_ json: [String: Any], index: Int) -> ResolumeLayer {
        let clipsJSON = json["clips"] as? [[String: Any]] ?? []
        let clips = clipsJSON.enumerated().map { offset, clipJSON in
            parseClip(clipJSON, layerIndex: index, clipIndex: offset + 1)
        }
        let name = displayName(paramString(json["name"]), index: index, fallback: "Layer")
        return ResolumeLayer(
            index: index,
            name: name,
            clips: clips,
            playingClip: clips.last(where: \.isPlaying),
            id: int64(json["id"]),
            activeClip: activeClip(in: json, layerIndex: index),
            opacity: opacity(of: json),
            isBypassed: paramBool(json["bypassed"]),
            isSolo: paramBool(json["solo"])
        )
    }

    /// `active_clip`, unless Resolume says that clip isn't connected. Its slot number isn't
    /// known, so `clipIndex` is 0.
    private static func activeClip(in json: [String: Any], layerIndex: Int) -> ResolumeClipSlot? {
        guard let clipJSON = json["active_clip"] as? [String: Any] else { return nil }
        let clip = parseClip(clipJSON, layerIndex: layerIndex, clipIndex: 0)
        guard clip.isPlaying || paramString(clipJSON["connected"]) == nil else { return nil }
        return clip
    }

    private static func parseClip(_ json: [String: Any], layerIndex: Int, clipIndex: Int) -> ResolumeClipSlot {
        let connected = paramString(json["connected"]) ?? ""
        let transport = json["transport"] as? [String: Any]
        let position = transport?["position"] as? [String: Any]
        let controls = transport?["controls"] as? [String: Any]
        let playMode = paramString(controls?["playmode"])?.lowercased() ?? ""
        let thumbnail = json["thumbnail"] as? [String: Any]
        return ResolumeClipSlot(
            id: int64(json["id"]),
            layerIndex: layerIndex,
            clipIndex: clipIndex,
            name: paramString(json["name"]) ?? "",
            isEmpty: connected == "Empty",
            isPlaying: playingStates.contains(connected),
            positionParamID: int64(position?["id"]),
            positionMs: number(position?["value"]),
            durationMs: number(position?["max"]),
            speed: paramNumber(controls?["speed"]) ?? 1,
            isPaused: paramString(controls?["playdirection"]) == "||",
            playsOnce: playMode.contains("once"),
            thumbnailLastUpdate: thumbnail?["last_update"] as? String,
            thumbnailIsDefault: thumbnail?["is_default"] as? Bool ?? false
        )
    }

    /// Resolume sends unnamed layers and columns as "Layer #" / "Column #" and shows the number
    /// in place of "#"; do the same. Missing or blank names become "Layer 3" etc.
    private static func displayName(_ raw: String?, index: Int, fallback: String) -> String {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return "\(fallback) \(index)" }
        return raw.replacingOccurrences(of: "#", with: "\(index)")
    }

    /// Resolume wraps values as `{"value": …}`.
    private static func paramString(_ value: Any?) -> String? {
        (value as? [String: Any])?["value"] as? String
    }

    private static func paramNumber(_ value: Any?) -> Double? {
        number((value as? [String: Any])?["value"])
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func int64(_ value: Any?) -> Int64? {
        (value as? NSNumber)?.int64Value
    }
}

// MARK: - Counter

nonisolated extension ResolumeClipSlot {
    /// Where the clip should be `elapsed` seconds after `positionMs` was read: advanced by its
    /// speed unless paused, and kept within the clip. Nil when the position isn't known.
    func estimatedPositionMs(sinceSample elapsed: TimeInterval) -> Double? {
        guard let positionMs else { return nil }
        let advanced = isPaused ? positionMs : positionMs + elapsed * 1000 * speed
        guard let durationMs, durationMs > 0 else { return max(0, advanced) }
        return min(max(0, advanced), durationMs)
    }
}

nonisolated extension ResolumeClipSlot {
    /// Where to load the clip's thumbnail on the Resolume at `base`: by clip id (checked against
    /// Arena 7.29). Nil for empty slots, clips with only the shared placeholder image, and clips
    /// without an id. The view reloads it when `thumbnailLastUpdate` changes.
    func thumbnailURL(base: URL?) -> URL? {
        guard !isEmpty, !thumbnailIsDefault, let base, let id else { return nil }
        let path = "/api/v1/composition/clips/by-id/\(id)/thumbnail"
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.path = path
        return components?.url
    }
}

/// What the tile shows for a playing clip. Only clips that play once get a countdown, so a
/// countdown always means "this will end".
nonisolated struct ResolumeCounter: Equatable {
    var played: String
    var length: String?
    var timeLeft: String?
    var isLooping: Bool
    var progress: Double?

    /// Nil when the clip has no length (a generator or still image): show no counter at all.
    static func make(positionMs: Double?, durationMs: Double?, playsOnce: Bool) -> ResolumeCounter? {
        guard let positionMs, let durationMs, durationMs > 0 else { return nil }
        let position = min(max(0, positionMs), durationMs)
        let remainingSeconds = ((durationMs - position) / 1000).rounded(.up)
        return ResolumeCounter(
            played: ResolumeTimeFormat.string(ms: position),
            length: ResolumeTimeFormat.string(ms: durationMs),
            timeLeft: playsOnce ? "-" + ResolumeTimeFormat.string(ms: remainingSeconds * 1000) : nil,
            isLooping: !playsOnce,
            progress: position / durationMs
        )
    }
}

nonisolated enum ResolumeTimeFormat {
    /// `m:ss` under an hour, `h:mm:ss` from an hour. Rounds down to the whole second.
    static func string(ms: Double) -> String {
        let total = Int(max(0, ms) / 1000)
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - Firing a clip or column (automation node)

enum ResolumeTriggerError: Error, Equatable {
    case notChosen
    /// The payload is what was looked for, e.g. "Clip ‘Walk-in’".
    case notFound(String)
    case ambiguous(String)

    var message: String {
        switch self {
        case .notChosen: return "Choose a clip or column first."
        case .notFound(let what): return "\(what) not found. Check the deck that's open in Resolume."
        case .ambiguous(let what): return "\(what) is in more than one place."
        }
    }
}

nonisolated enum ResolumeTriggerResolver {
    /// The `connect` path for the node's clip or column. The saved position is used when the
    /// slot there still has the saved name (or no name was saved); otherwise the name is looked
    /// up, and must be in exactly one place.
    static func path(
        for config: DashboardGraph.ResolumeTriggerActionConfig,
        in composition: ResolumeComposition
    ) -> Result<String, ResolumeTriggerError> {
        switch config.target {
        case .clip: return clipPath(for: config, in: composition)
        case .column: return columnPath(for: config, in: composition)
        }
    }

    /// "Clip ‘Name’" / "Column ‘Name’", or the position when no name was saved.
    static func label(for config: DashboardGraph.ResolumeTriggerActionConfig) -> String {
        switch config.target {
        case .clip:
            if !config.targetName.isEmpty { return "Clip ‘\(config.targetName)’" }
            return "Layer \(config.layerIndex.map(String.init) ?? "?"), clip \(config.clipIndex.map(String.init) ?? "?")"
        case .column:
            if !config.targetName.isEmpty { return "Column ‘\(config.targetName)’" }
            return "Column \(config.columnIndex.map(String.init) ?? "?")"
        }
    }

    private static func clipPath(
        for config: DashboardGraph.ResolumeTriggerActionConfig,
        in composition: ResolumeComposition
    ) -> Result<String, ResolumeTriggerError> {
        let name = config.targetName
        func path(_ layer: Int, _ clip: Int) -> String { "/api/v1/composition/layers/\(layer)/clips/\(clip)/connect" }

        if let layerIndex = config.layerIndex, let clipIndex = config.clipIndex {
            let slot = composition.layers.first(where: { $0.index == layerIndex })?
                .clips.first(where: { $0.clipIndex == clipIndex })
            if let slot, name.isEmpty || slot.name == name {
                return .success(path(layerIndex, clipIndex))
            }
            if name.isEmpty { return .failure(.notFound(label(for: config))) }
        } else if name.isEmpty {
            return .failure(.notChosen)
        }

        let matches = composition.layers.flatMap(\.clips).filter { !$0.isEmpty && $0.name == name }
        switch matches.count {
        case 1: return .success(path(matches[0].layerIndex, matches[0].clipIndex))
        case 0: return .failure(.notFound(label(for: config)))
        default: return .failure(.ambiguous(label(for: config)))
        }
    }

    private static func columnPath(
        for config: DashboardGraph.ResolumeTriggerActionConfig,
        in composition: ResolumeComposition
    ) -> Result<String, ResolumeTriggerError> {
        let name = config.targetName
        func path(_ column: Int) -> String { "/api/v1/composition/columns/\(column)/connect" }

        if let columnIndex = config.columnIndex {
            if let column = composition.columns.first(where: { $0.index == columnIndex }),
               name.isEmpty || column.name == name {
                return .success(path(columnIndex))
            }
            if name.isEmpty { return .failure(.notFound(label(for: config))) }
        } else if name.isEmpty {
            return .failure(.notChosen)
        }

        let matches = composition.columns.filter { $0.name == name }
        switch matches.count {
        case 1: return .success(path(matches[0].index))
        case 0: return .failure(.notFound(label(for: config)))
        default: return .failure(.ambiguous(label(for: config)))
        }
    }
}

/// Fires the node's clip or column: reads the composition (reused for 1 s, so a burst of
/// triggers reads it once), finds the target, and posts `connect`. 2 s timeouts, no retry.
@MainActor
enum ResolumeTriggerService {
    static let compositionCacheSeconds: TimeInterval = 1
    nonisolated static let timeout: TimeInterval = 2

    private static var cache: [ResolumeEndpoint: (composition: ResolumeComposition, at: Date)] = [:]

    static func fire(
        config: DashboardGraph.ResolumeTriggerActionConfig,
        endpoint: ResolumeEndpoint,
        fetchComposition: (ResolumeEndpoint) async throws -> [String: Any] = defaultFetch,
        send: (ResolumeEndpoint, String) async throws -> Void = defaultSend
    ) async -> GraphActionRunStatus {
        let composition: ResolumeComposition
        if let cached = cache[endpoint], Date().timeIntervalSince(cached.at) < compositionCacheSeconds {
            composition = cached.composition
        } else {
            do {
                composition = ResolumeComposition.parse(try await fetchComposition(endpoint))
                cache[endpoint] = (composition, Date())
            } catch {
                return .failed("Can't reach Resolume at \(endpoint.display).")
            }
        }

        switch ResolumeTriggerResolver.path(for: config, in: composition) {
        case .failure(let error):
            return .failed(error.message)
        case .success(let path):
            do {
                try await send(endpoint, path)
                return .succeeded("Fired \(ResolumeTriggerResolver.label(for: config))")
            } catch {
                cache[endpoint] = nil
                return .failed("Resolume didn't fire \(ResolumeTriggerResolver.label(for: config)): \(error.localizedDescription)")
            }
        }
    }

    nonisolated static func defaultFetch(_ endpoint: ResolumeEndpoint) async throws -> [String: Any] {
        let data = try await ResolumeConnectionCore().requestData(endpoint: endpoint, path: "/api/v1/composition", timeout: timeout)
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    nonisolated static func defaultSend(_ endpoint: ResolumeEndpoint, _ path: String) async throws {
        _ = try await ResolumeConnectionCore().requestData(endpoint: endpoint, path: path, method: .POST, timeout: timeout)
    }
}
