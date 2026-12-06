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
