import Foundation
import SwiftUI

nonisolated enum RTABandResolution: String, Codable, CaseIterable, Comparable {
    case oct          // 1-octave,  10 bands
    case thirdOct     // 1/3-octave, 31 bands
    case sixthOct     // 1/6-octave, 61 bands
    case twelfthOct   // 1/12-octave, 120 bands
    case twentyFourthOct // 1/24-octave, 240 bands
    case fortyEighthOct  // 1/48-octave, 478 bands

    var divisor: Int {
        switch self {
        case .oct: return 1
        case .thirdOct: return 3
        case .sixthOct: return 6
        case .twelfthOct: return 12
        case .twentyFourthOct: return 24
        case .fortyEighthOct: return 48
        }
    }

    var displayTitle: String {
        switch self {
        case .oct: return "1-octave"
        case .thirdOct: return "1/3-octave"
        case .sixthOct: return "1/6-octave"
        case .twelfthOct: return "1/12-octave"
        case .twentyFourthOct: return "1/24-octave"
        case .fortyEighthOct: return "1/48-octave"
        }
    }

    static func minimumFFTSize(for resolution: RTABandResolution) -> Int {
        switch resolution {
        case .oct:            return 2048
        case .thirdOct:       return 4096
        case .sixthOct:       return 8192
        case .twelfthOct:     return 8192
        case .twentyFourthOct: return 16384
        case .fortyEighthOct:  return 16384
        }
    }

    private var order: Int {
        switch self {
        case .oct: return 0
        case .thirdOct: return 1
        case .sixthOct: return 2
        case .twelfthOct: return 3
        case .twentyFourthOct: return 4
        case .fortyEighthOct: return 5
        }
    }
    static func < (lhs: RTABandResolution, rhs: RTABandResolution) -> Bool { lhs.order < rhs.order }
}

enum RTADisplayMode: String, Codable, CaseIterable {
    case bars
    case filledCurve

    var displayTitle: String {
        switch self {
        case .bars: return "Bars"
        case .filledCurve: return "Filled curve"
        }
    }
}

nonisolated enum RTATimeSmoothing: String, Codable, CaseIterable {
    case fast
    case slow

    var tau: Double { self == .fast ? 0.125 : 1.0 }
}

struct RTAModuleModel: Codable, Equatable, CalibratedLevelRange {
    var inputID: UUID?
    /// Extra sources overlaid on the RTA as colored line traces, in addition to `inputID`.
    var additionalInputIDs: [UUID]
    /// Sources (primary `inputID` or entries in `additionalInputIDs`) currently hidden
    /// from the display via the on-tile legend, without removing them from the module.
    var hiddenSourceIDs: Set<UUID>
    var bandResolution: RTABandResolution
    var displayMode: RTADisplayMode
    var showPeakHold: Bool
    var peakHoldDecayDbPerSec: Double
    var timeSmoothing: RTATimeSmoothing
    var frequencyRangeLow: Double
    var frequencyRangeHigh: Double
    var dBRangeLow: Double
    var dBRangeHigh: Double
    var limitColorEnabled: Bool
    var limitColorNormal: CodableColor
    var limitColorWarning: CodableColor
    var limitColorAlert: CodableColor
    var limitWarningDb: Double
    var limitAlertDb: Double
    var showFrequencyAxis: Bool
    var showDBAxis: Bool
    var opacity: Double
    var isEnabled: Bool
    /// dBFS, or calibrated dB SPL using each input's calibration offset.
    var levelScale: AudioLevelScale
    /// The calibration offset the dB SPL range was set against (see `CalibratedLevelRange`).
    var rangeCalibrationDb: Double? = nil
    /// Band weighting: Z (none), A or C, applied at each band's centre frequency.
    var weighting: DbWeighting

    init(
        inputID: UUID? = nil,
        additionalInputIDs: [UUID] = [],
        hiddenSourceIDs: Set<UUID> = [],
        bandResolution: RTABandResolution = .thirdOct,
        displayMode: RTADisplayMode = .bars,
        showPeakHold: Bool = true,
        peakHoldDecayDbPerSec: Double = 20,
        timeSmoothing: RTATimeSmoothing = .fast,
        frequencyRangeLow: Double = 20,
        frequencyRangeHigh: Double = 20000,
        dBRangeLow: Double = -90,
        dBRangeHigh: Double = 0,
        limitColorEnabled: Bool = false,
        limitColorNormal: CodableColor = CodableColor(.white),
        limitColorWarning: CodableColor = CodableColor(.yellow),
        limitColorAlert: CodableColor = CodableColor(.red),
        limitWarningDb: Double = -12,
        limitAlertDb: Double = -6,
        showFrequencyAxis: Bool = true,
        showDBAxis: Bool = true,
        opacity: Double = 1.0,
        isEnabled: Bool = true,
        levelScale: AudioLevelScale = .dbfs,
        weighting: DbWeighting = .z
    ) {
        self.levelScale = levelScale
        self.weighting = weighting == .ca ? .z : weighting
        self.inputID = inputID
        self.additionalInputIDs = additionalInputIDs
        self.hiddenSourceIDs = hiddenSourceIDs
        self.bandResolution = bandResolution
        self.displayMode = displayMode
        self.showPeakHold = showPeakHold
        self.peakHoldDecayDbPerSec = peakHoldDecayDbPerSec
        self.timeSmoothing = timeSmoothing
        self.frequencyRangeLow = frequencyRangeLow
        self.frequencyRangeHigh = frequencyRangeHigh
        self.dBRangeLow = dBRangeLow
        self.dBRangeHigh = dBRangeHigh
        self.limitColorEnabled = limitColorEnabled
        self.limitColorNormal = limitColorNormal
        self.limitColorWarning = limitColorWarning
        self.limitColorAlert = limitColorAlert
        self.limitWarningDb = limitWarningDb
        self.limitAlertDb = limitAlertDb
        self.showFrequencyAxis = showFrequencyAxis
        self.showDBAxis = showDBAxis
        self.opacity = max(0.1, min(1.0, opacity))
        self.isEnabled = isEnabled
    }

    mutating func shiftLevels(by delta: Double) {
        dBRangeLow += delta
        dBRangeHigh += delta
        limitWarningDb += delta
        limitAlertDb += delta
    }

    private enum CodingKeys: String, CodingKey {
        case inputID, additionalInputIDs, hiddenSourceIDs, bandResolution, displayMode, showPeakHold, peakHoldDecayDbPerSec,
             timeSmoothing, frequencyRangeLow, frequencyRangeHigh, dBRangeLow, dBRangeHigh,
             limitColorEnabled, limitColorNormal, limitColorWarning, limitColorAlert,
             limitWarningDb, limitAlertDb, showFrequencyAxis, showDBAxis, opacity,
             isEnabled, levelScale, rangeCalibrationDb, weighting
    }

    /// Decodes leniently with defaults for any field, so documents saved before a field
    /// was added (e.g. `opacity`) keep loading as RTA modules instead of falling back
    /// to the generic clock module.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputID = try c.decodeIfPresent(UUID.self, forKey: .inputID)
        additionalInputIDs = try c.decodeIfPresent([UUID].self, forKey: .additionalInputIDs) ?? []
        hiddenSourceIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .hiddenSourceIDs) ?? []
        bandResolution = try c.decodeIfPresent(RTABandResolution.self, forKey: .bandResolution) ?? .thirdOct
        displayMode = try c.decodeIfPresent(RTADisplayMode.self, forKey: .displayMode) ?? .bars
        showPeakHold = try c.decodeIfPresent(Bool.self, forKey: .showPeakHold) ?? true
        peakHoldDecayDbPerSec = try c.decodeIfPresent(Double.self, forKey: .peakHoldDecayDbPerSec) ?? 20
        timeSmoothing = try c.decodeIfPresent(RTATimeSmoothing.self, forKey: .timeSmoothing) ?? .fast
        frequencyRangeLow = try c.decodeIfPresent(Double.self, forKey: .frequencyRangeLow) ?? 20
        frequencyRangeHigh = try c.decodeIfPresent(Double.self, forKey: .frequencyRangeHigh) ?? 20000
        // New RTAs start at -90, like the Spectrograph; one saved without a floor keeps the
        // -60 it was drawn with.
        dBRangeLow = try c.decodeIfPresent(Double.self, forKey: .dBRangeLow) ?? -60
        dBRangeHigh = try c.decodeIfPresent(Double.self, forKey: .dBRangeHigh) ?? 0
        limitColorEnabled = try c.decodeIfPresent(Bool.self, forKey: .limitColorEnabled) ?? false
        limitColorNormal = try c.decodeIfPresent(CodableColor.self, forKey: .limitColorNormal) ?? CodableColor(red: 1, green: 1, blue: 1)
        limitColorWarning = try c.decodeIfPresent(CodableColor.self, forKey: .limitColorWarning) ?? CodableColor(red: 1, green: 1, blue: 0)
        limitColorAlert = try c.decodeIfPresent(CodableColor.self, forKey: .limitColorAlert) ?? CodableColor(red: 1, green: 0, blue: 0)
        limitWarningDb = try c.decodeIfPresent(Double.self, forKey: .limitWarningDb) ?? -12
        limitAlertDb = try c.decodeIfPresent(Double.self, forKey: .limitAlertDb) ?? -6
        showFrequencyAxis = try c.decodeIfPresent(Bool.self, forKey: .showFrequencyAxis) ?? true
        showDBAxis = try c.decodeIfPresent(Bool.self, forKey: .showDBAxis) ?? true
        let decodedOpacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        opacity = max(0.1, min(1.0, decodedOpacity))
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        levelScale = try c.decodeIfPresent(AudioLevelScale.self, forKey: .levelScale) ?? .dbfs
        rangeCalibrationDb = try c.decodeIfPresent(Double.self, forKey: .rangeCalibrationDb)
        let decodedWeighting = try c.decodeIfPresent(DbWeighting.self, forKey: .weighting) ?? .z
        weighting = decodedWeighting == .ca ? .z : decodedWeighting
    }
}
