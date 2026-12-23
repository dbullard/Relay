import Foundation

// MARK: - Stream type aliases
typealias SPLStream = AsyncStream<SPLPayload>
typealias FFTStream = AsyncStream<FFTFrame>

// MARK: - SPL

nonisolated struct SPLPayload: Sendable, Equatable {
    var aFast: Double
    var aSlow: Double
    var cFast: Double
    var cSlow: Double
    var zFast: Double
    var zSlow: Double
    var caFast: Double
    var caSlow: Double
    /// Uncalibrated digital levels (dBFS): Z-weighted fast RMS and buffer peak.
    var rawDbFS: Double
    var rawPeakDbFS: Double
    // Instantaneous squared-amplitude power per weighting BEFORE IEC time-weighting.
    // Subscribers use these to compute correct LAeq over a window.
    var aInstantPower: Double
    var cInstantPower: Double
    var zInstantPower: Double
    var clippingWarning: Bool
    var headroomDb: Double
    var noiseFloorDbFS: Double
    var sampleRate: Double
    var timestamp: Date
    /// True when the input has stopped delivering audio (device unplugged, capture failed
    /// to start, audio session interrupted). Level fields are meaningless when set.
    var isStale: Bool
    // Running totals of calibrated squared-sample power since the processor was created,
    // per weighting, plus the matching sample count. They only ever grow, so a subscriber
    // can compute an exact Leq over any window from two payloads' differences — even when
    // the payloads in between were dropped by the stream's buffering policy.
    var cumulativeAPower: Double = 0
    var cumulativeCPower: Double = 0
    var cumulativeZPower: Double = 0
    var cumulativeSampleCount: Double = 0
    /// Calibration offset (dB) applied to this payload's levels.
    var calibrationOffsetDb: Double = 0

    static let empty = SPLPayload(
        aFast: .nan, aSlow: .nan, cFast: .nan, cSlow: .nan,
        zFast: .nan, zSlow: .nan, caFast: .nan, caSlow: .nan,
        rawDbFS: .nan, rawPeakDbFS: .nan,
        aInstantPower: 0, cInstantPower: 0, zInstantPower: 0,
        clippingWarning: false, headroomDb: 0, noiseFloorDbFS: 0,
        sampleRate: 44100, timestamp: Date(timeIntervalSince1970: 0), isStale: true
    )
}

// MARK: - FFT

nonisolated struct FFTFrame: Sendable, Equatable {
    var magnitudes: [Float]
    var sampleRate: Double
    var timestamp: TimeInterval
    var isRepeated: Bool
    /// The input's calibration offset (dB) when this frame was made, so displays can show
    /// calibrated dB SPL.
    var calibrationOffsetDb: Double = 0
    /// Amplitude spectrum from a window `lowFrequencyWindowFactor`× longer than `magnitudes`
    /// (same sample rate), for RTA bands too narrow to resolve with the normal window — the
    /// multi-time-window approach analysers like Smaart use. Nil until enough audio has been
    /// captured to fill the long window.
    var lowFrequencyMagnitudes: [Float]? = nil

    /// Sent once when the input stops delivering audio. Carries no magnitudes.
    var isStale: Bool { magnitudes.isEmpty }

    static func stale(timestamp: TimeInterval) -> FFTFrame {
        FFTFrame(magnitudes: [], sampleRate: 0, timestamp: timestamp, isRepeated: true)
    }
}

// MARK: - RTA

nonisolated struct RTABand: Sendable, Identifiable, Equatable {
    var id: Int
    var centerHz: Double
    var lowerHz: Double
    var upperHz: Double
    var energyDb: Double  // dBFS
    var peakDb: Double    // dBFS
}

// MARK: - Spectrogram color map

enum SpectrogramPreset: String, Codable, CaseIterable {
    case firePlasma
    case greenPhosphor
    case purpleGlow
    case amber
    case custom
}

struct CodableGradientStop: Codable, Equatable {
    var position: Double      // 0.0 – 1.0
    var color: CodableColor
}

struct SpectrogramColorMap: Codable, Equatable {
    var preset: SpectrogramPreset
    var customStops: [CodableGradientStop]

    static let defaultFirePlasma = SpectrogramColorMap(preset: .firePlasma, customStops: [])
}

// MARK: - Shared enums

/// How RTA / Spectrograph levels are shown: digital level, or calibrated sound pressure
/// using the input's calibration offset (the same scale as the SPL meters).
nonisolated enum AudioLevelScale: String, Codable, CaseIterable {
    case dbfs
    case calibrated

    var unitLabel: String { self == .dbfs ? "dBFS" : "dB SPL" }
    var displayName: String { self == .dbfs ? "dBFS" : "dB SPL" }

    /// The line under the Scale setting saying how the scale and the calibration relate.
    static func note(for scale: AudioLevelScale, calibration: Double) -> String? {
        switch scale {
        case .dbfs:
            return "dBFS ignores the input's SPL calibration. Choose dB SPL to match the SPL Meter."
        case .calibrated where calibration == 0:
            return "This input isn't calibrated yet, so dB SPL equals dBFS. Calibrate it in Settings › Audio."
        case .calibrated:
            return nil
        }
    }
}

/// A level range in dB that stays put against the picture when the input's calibration changes.
///
/// On the dB SPL scale the levels move with the calibration offset, so the range has to move
/// by the same amount: calibrating an input by +110 dB used to leave a -90...0 range behind,
/// with every bar pinned at the top.
protocol CalibratedLevelRange {
    var inputID: UUID? { get }
    var levelScale: AudioLevelScale { get set }
    var dBRangeLow: Double { get set }
    var dBRangeHigh: Double { get set }
    /// The calibration offset the range was set against, on the dB SPL scale. Nil on the
    /// dBFS scale, and on tiles saved before this was kept.
    var rangeCalibrationDb: Double? { get set }
    /// Moves the range, and any thresholds on the same scale.
    mutating func shiftLevels(by delta: Double)
}

extension CalibratedLevelRange {
    /// The range lined up with the input's calibration. Nil (no input, or one this computer
    /// doesn't have) leaves it as saved.
    func following(calibration: Double?) -> Self {
        guard levelScale == .calibrated, let calibration else { return self }
        var copy = self
        copy.shiftLevels(by: calibration - (rangeCalibrationDb ?? assumedRangeCalibration(for: calibration)))
        copy.rangeCalibrationDb = calibration
        return copy
    }

    /// Tiles saved before the offset was kept are taken as set against today's calibration,
    /// unless their ceiling is below anything the slider offers at that calibration while
    /// still a plausible uncalibrated one. That range was left behind by a later calibration.
    private func assumedRangeCalibration(for calibration: Double) -> Double {
        let wasLeftBehind = dBRangeHigh < calibration - 40 && (-40...30).contains(dBRangeHigh)
        return wasLeftBehind ? 0 : calibration
    }

    /// The same picture on the other scale.
    func switching(to scale: AudioLevelScale, calibration: Double?) -> Self {
        guard scale != levelScale else { return self }
        var copy = self
        if scale == .calibrated {
            copy.shiftLevels(by: calibration ?? 0)
            copy.rangeCalibrationDb = calibration ?? 0
        } else {
            copy.shiftLevels(by: -(rangeCalibrationDb ?? calibration ?? 0))
            copy.rangeCalibrationDb = nil
        }
        copy.levelScale = scale
        return copy
    }

    /// `following(calibration:)` with the offset set for this tile's input on this computer.
    @MainActor func followingInputCalibration() -> Self {
        following(calibration: inputID.flatMap { AudioInputsConfigStore.shared.input(for: $0)?.calibrationOffsetDb })
    }
}

enum FrequencyScale: String, Codable, CaseIterable {
    case linear
    case logarithmic
}


// MARK: - Decibel math

nonisolated enum DecibelMath {
    /// Energy average of decibel readings: 10·log10(mean(10^(dB/10))). Averaging the dB
    /// numbers directly under-reads whenever the level fluctuates (e.g. 60 and 70 dB
    /// average to 65 dB arithmetically but 67.4 dB in energy). Returns nil for no values.
    static func powerMean(_ values: [Double]) -> Double? {
        let finite = values.filter(\.isFinite)
        guard !finite.isEmpty else { return nil }
        // Factor out the loudest value so 10^(dB/10) can't overflow for large levels.
        let reference = finite.max()!
        let meanRelative = finite.reduce(0.0) { $0 + pow(10, ($1 - reference) / 10) } / Double(finite.count)
        return reference + 10 * log10(meanRelative)
    }
}
