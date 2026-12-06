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
}

nonisolated struct ResolumeLayer: Equatable {
    /// 1-based, as Resolume numbers layers.
    var index: Int
    var name: String
    var clips: [ResolumeClipSlot]
    /// The clip Resolume is playing on this layer, if any. A clip that is only previewing
    /// doesn't count.
    var playingClip: ResolumeClipSlot?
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
    var thumbnailPath: String?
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
            ResolumeColumn(index: offset + 1, name: paramString(columnJSON["name"]) ?? "Column \(offset + 1)")
        }
        let bpm = paramNumber((json["tempocontroller"] as? [String: Any])?["tempo"])
        return ResolumeComposition(name: paramString(json["name"]), bpm: bpm, layers: layers, columns: columns)
    }

    private static func parseLayer(_ json: [String: Any], index: Int) -> ResolumeLayer {
        let clipsJSON = json["clips"] as? [[String: Any]] ?? []
        let clips = clipsJSON.enumerated().map { offset, clipJSON in
            parseClip(clipJSON, layerIndex: index, clipIndex: offset + 1)
        }
        let name = paramString(json["name"]).flatMap { $0.isEmpty ? nil : $0 } ?? "Layer \(index)"
        return ResolumeLayer(index: index, name: name, clips: clips, playingClip: clips.last(where: \.isPlaying))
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
            thumbnailPath: thumbnail?["path"] as? String
        )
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
