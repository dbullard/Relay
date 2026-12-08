//
//  LTCInputService.swift
//  Relay
//
//  Reads SMPTE LTC from one channel of an audio input (macOS). One capture per input and
//  channel, shared by Timecode tiles and Relay-link sharing; it runs only while something
//  uses it.
//

import Foundation
import Combine
@preconcurrency import AVFoundation

#if os(macOS)
import CoreAudio

/// One channel of one audio input, reading LTC. Thread-safe.
nonisolated final class LTCCapture: @unchecked Sendable {
    /// How often a missing or lost input is retried while in use.
    static let retryInterval: DispatchTimeInterval = .seconds(2)

    let ref: LTCInputRef

    private let lock = NSLock()
    private var reader: LTCReader?
    private var latencyNs: UInt64 = 0
    private var users: Set<String> = []
    private var onShareEvent: (@Sendable () -> Void)?
    private var failure: String?
    private var isStarting = false

    // Control-queue state.
    private let controlQueue = DispatchQueue(label: "Relay.LTCCapture")
    private var hal: DeviceInputCaptureHAL?
    private var retryTimer: DispatchSourceTimer?

    init(ref: LTCInputRef) {
        self.ref = ref
    }

    deinit {
        hal?.stop()
        retryTimer?.cancel()
    }

    // MARK: - Users

    /// Starts the capture for its first user.
    func addUser(_ user: String) {
        lock.lock()
        let first = users.isEmpty
        users.insert(user)
        if first { isStarting = true }
        lock.unlock()
        if first { controlQueue.async { self.startLocked() } }
    }

    /// Stops the capture when its last user goes.
    func removeUser(_ user: String) {
        lock.lock()
        users.remove(user)
        let last = users.isEmpty
        lock.unlock()
        if last { controlQueue.async { self.stopLocked() } }
    }

    var isInUse: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !users.isEmpty
    }

    /// Runs (on the audio queue) when the input starts, jumps, changes rate or stops.
    func setShareEvent(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        onShareEvent = handler
        lock.unlock()
    }

    // MARK: - Reading

    /// The anchor after checking for a stop at `nowNs`. A stop found here is also reported
    /// through the share event, so sharing hears it whoever asked first.
    func anchor(nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool) {
        lock.lock()
        let result: (anchor: TimecodeAnchor?, changed: Bool) = reader?.anchor(nowNs: nowNs) ?? (nil, false)
        let event = result.changed ? onShareEvent : nil
        lock.unlock()
        event?()
        return result
    }

    /// What a tile shows: nil when the input can't be opened.
    func reading(nowNs: UInt64) -> LinkTimecodeFollowerClock.Reading? {
        let anchor = anchor(nowNs: nowNs).anchor
        lock.lock()
        let failure = self.failure
        let starting = isStarting
        lock.unlock()
        guard failure == nil else { return nil }
        guard let anchor else {
            return LinkTimecodeFollowerClock.Reading(frame: nil, rate: nil, status: starting ? .waiting : .noSignal)
        }
        switch anchor.state {
        case .running:
            let position = anchor.frames(atHostTimeNs: nowNs)
            return LinkTimecodeFollowerClock.Reading(frame: Int(position.rounded(.down)), rate: anchor.rate,
                                                     status: .locked, position: position)
        case .stopped:
            return LinkTimecodeFollowerClock.Reading(frame: Int(anchor.frameCount.rounded(.down)), rate: anchor.rate,
                                                     status: .stopped, position: anchor.frameCount)
        case .noSignal:
            return LinkTimecodeFollowerClock.Reading(frame: nil, rate: nil, status: .noSignal)
        }
    }

    var failureReason: String? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    // MARK: - Audio

    private func ingest(_ buffer: AVAudioPCMBuffer, hostTimeNs: UInt64) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        let sampleRate = buffer.format.sampleRate
        lock.lock()
        if reader == nil || reader?.sampleRate != sampleRate {
            reader = LTCReader(sampleRate: sampleRate)
        }
        isStarting = false
        let firstSampleNs = hostTimeNs > latencyNs ? hostTimeNs - latencyNs : hostTimeNs
        let urgent = reader?.ingest(samples, firstSampleHostTimeNs: firstSampleNs) ?? false
        let event = urgent ? onShareEvent : nil
        lock.unlock()
        event?()
    }

    // MARK: - Control queue

    private func startLocked() {
        guard isInUse else { return }
        if retryTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: controlQueue)
            timer.schedule(deadline: .now() + Self.retryInterval, repeating: Self.retryInterval, leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in self?.checkLocked() }
            retryTimer = timer
            timer.resume()
        }
        openLocked()
    }

    private func checkLocked() {
        guard isInUse else { return }
        if let hal, hal.isDeviceLost {
            hal.stop()
            self.hal = nil
            setFailure("\(ref.deviceName ?? "Input") disconnected")
        }
        if hal == nil { openLocked() }
    }

    private func openLocked() {
        guard hal == nil else { return }
        guard let deviceId = AudioDeviceEnumerator.deviceId(for: ref.deviceUID) else {
            setFailure("\(ref.deviceName ?? "Input") not connected")
            return
        }
        let channels = AudioDeviceEnumerator.inputChannelCount(deviceId: deviceId)
        guard ref.channel < max(1, channels) else {
            setFailure("Channel \(ref.channel + 1) not on \(ref.deviceName ?? "input")")
            return
        }
        let capture = DeviceInputCaptureHAL(deviceId: deviceId)
        capture.channelIndex = ref.channel
        capture.onTimedBuffer = { [weak self] buffer, hostTimeNs in
            self?.ingest(buffer, hostTimeNs: hostTimeNs)
        }
        do {
            try capture.start()
        } catch {
            setFailure("Can't open \(ref.deviceName ?? "input")")
            return
        }
        hal = capture
        let latency = Self.inputLatencyNs(deviceId: deviceId)
        lock.lock()
        latencyNs = latency
        failure = nil
        reader = nil
        isStarting = true
        lock.unlock()
    }

    private func stopLocked() {
        guard !isInUse else { return }
        hal?.stop()
        hal = nil
        retryTimer?.cancel()
        retryTimer = nil
        lock.lock()
        reader = nil
        failure = nil
        isStarting = false
        lock.unlock()
    }

    private func setFailure(_ reason: String) {
        lock.lock()
        failure = reason
        reader = nil
        isStarting = false
        lock.unlock()
    }

    /// Device latency, safety offset and stream latency on the input side: how much earlier
    /// the sound reached the connector than the HAL's timestamp says.
    private static func inputLatencyNs(deviceId: AudioDeviceID) -> UInt64 {
        func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> UInt32 {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : 0
        }
        var frames = uint32(deviceId, kAudioDevicePropertyLatency, scope: kAudioDevicePropertyScopeInput)
        frames += uint32(deviceId, kAudioDevicePropertySafetyOffset, scope: kAudioDevicePropertyScopeInput)

        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(deviceId, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(deviceId, &address, 0, nil, &size, &streams) == noErr, let first = streams.first {
                frames += uint32(first, kAudioStreamPropertyLatency, scope: kAudioObjectPropertyScopeGlobal)
            }
        }
        guard let sampleRate = AudioDeviceEnumerator.inputSampleRate(deviceId: deviceId), sampleRate > 0 else { return 0 }
        return UInt64(Double(frames) / sampleRate * 1e9)
    }
}

/// Sharing reads the capture through this; releasing it drops the share user.
nonisolated private final class LTCShareHandle: TimecodeShareInput, @unchecked Sendable {
    private let capture: LTCCapture
    init(capture: LTCCapture) { self.capture = capture }

    func shareAnchor(nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool) {
        capture.anchor(nowNs: nowNs)
    }

    func stopSharing() {
        capture.setShareEvent(nil)
        capture.removeUser("share")
    }
}

/// The LTC inputs on this Mac: the device list for pickers, and one capture and tile
/// driver per input and channel.
final class LTCInputService: ObservableObject {
    static let shared = LTCInputService()

    @Published private(set) var devices: [AudioInputDevice] = []

    private var captures: [LTCInputRef: LTCCapture] = [:]
    private var drivers: [LTCInputRef: TimecodeChannelDriver] = [:]

    func refreshDevices() {
        let list = AudioDeviceEnumerator.inputDevices()
        if list != devices { devices = list }
    }

    func capture(for ref: LTCInputRef) -> LTCCapture {
        if let existing = captures[ref] { return existing }
        let capture = LTCCapture(ref: ref)
        captures[ref] = capture
        return capture
    }

    /// The stream a Timecode tile shows for an LTC input. Captures only while a tile using it
    /// is on screen (or sharing uses the same input).
    func channel(for ref: LTCInputRef) -> TimecodeChannel {
        if let driver = drivers[ref] { return driver.channel }
        let capture = capture(for: ref)
        let driver = TimecodeChannelDriver(kind: .ltc, sourceName: ref.displayName) {
            capture.isInUse ? capture.reading(nowNs: TimecodeHostClock.nowNs()) : nil
        }
        driver.unavailableReason = { capture.failureReason }
        driver.onVisibilityChange = { visible in
            if visible { capture.addUser("display") } else { capture.removeUser("display") }
        }
        drivers[ref] = driver
        driver.refresh()
        return driver.channel
    }

    /// Opens an input for sharing over the Relay link.
    func openShare(_ ref: LTCInputRef, onEvent: @escaping @Sendable () -> Void) -> TimecodeShareInput {
        let capture = capture(for: ref)
        capture.setShareEvent(onEvent)
        capture.addUser("share")
        return LTCShareHandle(capture: capture)
    }
}
#endif
