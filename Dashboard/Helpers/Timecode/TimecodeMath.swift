//
//  TimecodeMath.swift
//  Relay
//
//  Frame rates, drop-frame numbering and the host clock shared by every timecode path.
//

import Foundation
import Darwin

/// A SMPTE frame rate. 23.976 and 29.97 NDF count frame numbers like 24 and 30 but run
/// 0.1 % slower; 29.97 DF skips frame numbers to stay in step with the wall clock.
nonisolated enum TimecodeRate: UInt8, Codable, CaseIterable, Sendable {
    case fps23976 = 1
    case fps24 = 2
    case fps25 = 3
    case fps2997NDF = 4
    case fps2997DF = 5
    case fps30 = 6

    /// Real frames per second.
    var framesPerSecond: Double {
        switch self {
        case .fps23976: return 24_000.0 / 1001.0
        case .fps24: return 24
        case .fps25: return 25
        case .fps2997NDF, .fps2997DF: return 30_000.0 / 1001.0
        case .fps30: return 30
        }
    }

    /// Frame numbers per second as written in the timecode (24, 25 or 30).
    var nominalFramesPerSecond: Int {
        switch self {
        case .fps23976, .fps24: return 24
        case .fps25: return 25
        case .fps2997NDF, .fps2997DF, .fps30: return 30
        }
    }

    var isDropFrame: Bool { self == .fps2997DF }

    /// The one way Relay names a rate, on tiles, in settings and in status lines: always
    /// "fps", and drop or non-drop only for 29.97, the one rate that has both.
    var displayName: String {
        switch self {
        case .fps23976: return "23.976 fps"
        case .fps24: return "24 fps"
        case .fps25: return "25 fps"
        case .fps2997NDF: return "29.97 fps NDF"
        case .fps2997DF: return "29.97 fps DF"
        case .fps30: return "30 fps"
        }
    }

    /// The rate an MTC quarter frame or full frame names. MTC can't tell 23.976 from 24 or
    /// 29.97 NDF from 30; `MTCAnchorTracker` measures the real speed to settle those.
    /// MTC's two rate bits. MTC has no 23.976 or 29.97 non-drop: those send as 24 and 30
    /// and the receiver measures the speed.
    var mtcRateBits: Int {
        switch self {
        case .fps24, .fps23976: return 0
        case .fps25: return 1
        case .fps2997DF: return 2
        case .fps30, .fps2997NDF: return 3
        }
    }

    static func fromMTCRateBits(_ bits: Int) -> TimecodeRate {
        switch bits & 0x3 {
        case 0: return .fps24
        case 1: return .fps25
        case 2: return .fps2997DF
        default: return .fps30
        }
    }

    /// The slower twin a measured speed can point to (24 → 23.976, 30 → 29.97 NDF).
    var pulledDownTwin: TimecodeRate? {
        switch self {
        case .fps24: return .fps23976
        case .fps30: return .fps2997NDF
        default: return nil
        }
    }
}

nonisolated struct TimecodeValue: Equatable, Sendable {
    var hours: Int
    var minutes: Int
    var seconds: Int
    var frames: Int
}

nonisolated enum TimecodeMath {
    /// Frame numbers in 24 hours.
    static func framesPerDay(_ rate: TimecodeRate) -> Int {
        if rate.isDropFrame { return 24 * 6 * framesPer10MinutesDF }
        return 24 * 3600 * rate.nominalFramesPerSecond
    }

    // 29.97 DF drops frame numbers 00 and 01 at the start of every minute except
    // minutes 00, 10, 20, 30, 40 and 50.
    private static let droppedPerMinute = 2
    private static let framesPerMinuteDF = 60 * 30 - 2          // 1798
    private static let framesPer10MinutesDF = 10 * 60 * 30 - 9 * 2 // 17982

    /// Frames since 00:00:00:00 for a timecode label.
    static func frameNumber(of tc: TimecodeValue, rate: TimecodeRate) -> Int {
        let nominal = rate.nominalFramesPerSecond
        let raw = ((tc.hours * 60 + tc.minutes) * 60 + tc.seconds) * nominal + tc.frames
        guard rate.isDropFrame else { return raw }
        let totalMinutes = tc.hours * 60 + tc.minutes
        return raw - droppedPerMinute * (totalMinutes - totalMinutes / 10)
    }

    /// The label for a frame count (wraps at 24 hours; negative counts wrap backwards).
    static func timecode(forFrame frame: Int, rate: TimecodeRate) -> TimecodeValue {
        let perDay = framesPerDay(rate)
        var f = ((frame % perDay) + perDay) % perDay
        let nominal = rate.nominalFramesPerSecond
        if rate.isDropFrame {
            let tens = f / framesPer10MinutesDF
            let rest = f % framesPer10MinutesDF
            f += 9 * droppedPerMinute * tens
            if rest > droppedPerMinute {
                f += droppedPerMinute * ((rest - droppedPerMinute) / framesPerMinuteDF)
            }
        }
        let totalSeconds = f / nominal
        return TimecodeValue(
            hours: (totalSeconds / 3600) % 24,
            minutes: (totalSeconds / 60) % 60,
            seconds: totalSeconds % 60,
            frames: f % nominal
        )
    }

    /// "01:02:03:04", or "01:02:03;04" for drop-frame.
    static func format(_ tc: TimecodeValue, rate: TimecodeRate?) -> String {
        let separator = (rate?.isDropFrame == true) ? ";" : ":"
        return String(format: "%02d:%02d:%02d%@%02d", tc.hours, tc.minutes, tc.seconds, separator, tc.frames)
    }

    static func format(frame: Int, rate: TimecodeRate) -> String {
        format(timecode(forFrame: frame, rate: rate), rate: rate)
    }
}

/// The monotonic clock every timecode timestamp uses: never the wall clock, which can step
/// when the system syncs with NTP.
nonisolated enum TimecodeHostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func nowNs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    /// Converts a CoreMIDI `MIDITimeStamp` (mach absolute ticks; 0 means "now").
    static func nanoseconds(fromMachTicks ticks: UInt64) -> UInt64 {
        guard ticks != 0 else { return nowNs() }
        let info = timebase
        guard info.denom != 0 else { return ticks }
        if info.numer == info.denom { return ticks }
        return UInt64((Double(ticks) * Double(info.numer) / Double(info.denom)).rounded())
    }

    /// The other way, for scheduling CoreMIDI sends.
    static func machTicks(fromNanoseconds ns: UInt64) -> UInt64 {
        let info = timebase
        guard info.numer != 0, info.numer != info.denom else { return ns }
        return UInt64((Double(ns) * Double(info.denom) / Double(info.numer)).rounded())
    }
}
