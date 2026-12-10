import Foundation
import AVFoundation
import Speech

protocol SpeechTranscribing: AnyObject {
    var onPartial: ((String, Double?) -> Void)? { get set }
    var onFinal: ((String, Double?) -> Void)? { get set }
    var onError: ((TranscriptionFailure) -> Void)? { get set }
    func start() throws
    func append(pcmData: Data, sampleRate: Double)
    func stop()
}

/// Speech recognizers are never freed once made: each keeps a dictation connection, and both
/// leak (20 in five minutes on a board with a Live Transcription tile). Relay made a new one for
/// every locale check and every session, so it reuses them instead.
///
/// Locale checks share one recognizer per locale and still ask it live, so a speech model
/// downloaded later is noticed. Sessions check a recognizer out and return it when they stop, so
/// two running sessions never share one; a new one is made only when none is free.
enum SpeechRecognizerPool {
    private static let lock = NSLock()
    private static var probes: [String: SFSpeechRecognizer] = [:]
    private static var idle: [String: [SFSpeechRecognizer]] = [:]

    /// Without an identifier a recognizer follows the system locale, so that's part of the key.
    static func key(for localeIdentifier: String?) -> String {
        localeIdentifier ?? "system:" + Locale.current.identifier
    }

    private static func make(_ localeIdentifier: String?) -> SFSpeechRecognizer? {
        if let localeIdentifier {
            return SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
        }
        return SFSpeechRecognizer()
    }

    /// A recognizer for asking about a locale (on-device support). Not for running sessions.
    static func probe(localeIdentifier: String?) -> SFSpeechRecognizer? {
        let key = key(for: localeIdentifier)
        lock.lock()
        defer { lock.unlock() }
        if let recognizer = probes[key] { return recognizer }
        guard let recognizer = make(localeIdentifier) else { return nil }
        probes[key] = recognizer
        return recognizer
    }

    /// A recognizer no running session is using. Return it with `checkIn` when the session ends.
    static func checkOut(localeIdentifier: String?) -> SFSpeechRecognizer? {
        let key = key(for: localeIdentifier)
        lock.lock()
        if let recognizer = idle[key]?.popLast() {
            lock.unlock()
            return recognizer
        }
        lock.unlock()
        return make(localeIdentifier)
    }

    static func checkIn(_ recognizer: SFSpeechRecognizer, key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !(idle[key]?.contains { $0 === recognizer } ?? false) else { return }
        idle[key, default: []].append(recognizer)
    }
}

final class SpeechTranscriber {
    struct Config {
        var publishHz: Double
        var requiresOnDevice: Bool
        var localeIdentifier: String?
    }

    private let config: Config
    private let throttler = TranscriptionThrottler()
    private let queue = DispatchQueue(label: "Relay.SpeechTranscriber")
    private var recognizer: SFSpeechRecognizer?
    /// The pool key `recognizer` was checked out under.
    private var recognizerKey: String?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// The request whose results are still wanted. Guarded by `currentRequestLock` (not
    /// `queue`) so recognizer callbacks can check it without blocking on `queue`.
    private let currentRequestLock = NSLock()
    private var currentRequest: SFSpeechAudioBufferRecognitionRequest?

    var onPartial: ((String, Double?) -> Void)?
    var onFinal: ((String, Double?) -> Void)?
    var onError: ((TranscriptionFailure) -> Void)?

    init(config: Config) {
        self.config = config
    }

    static func supportsOnDevice(localeIdentifier: String?) -> Bool {
        SpeechRecognizerPool.probe(localeIdentifier: localeIdentifier)?.supportsOnDeviceRecognition ?? false
    }

    static func resolvedLocaleIdentifier(preferred: String?) -> String? {
        guard let preferred else { return nil }
        let trimmed = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let supported = Array(SFSpeechRecognizer.supportedLocales())
        let normalizedPreferred = normalizeLocaleIdentifier(trimmed)

        if let exact = supported.first(where: { normalizeLocaleIdentifier($0.identifier) == normalizedPreferred }) {
            if supportsOnDevice(localeIdentifier: exact.identifier) {
                return exact.identifier
            }
            if let lang = languageCodeIdentifier(for: exact),
               let onDeviceMatch = supported.first(where: { languageCodeIdentifier(for: $0) == lang && supportsOnDevice(localeIdentifier: $0.identifier) }) {
                return onDeviceMatch.identifier
            }
            return exact.identifier
        }

        let locale = Locale(identifier: trimmed)
        if let lang = languageCodeIdentifier(for: locale) {
            if let onDeviceMatch = supported.first(where: { languageCodeIdentifier(for: $0) == lang && supportsOnDevice(localeIdentifier: $0.identifier) }) {
                return onDeviceMatch.identifier
            }
            if let match = supported.first(where: { languageCodeIdentifier(for: $0) == lang }) {
                return match.identifier
            }
        }

        return nil
    }

    private static func normalizeLocaleIdentifier(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private static func languageCodeIdentifier(for locale: Locale) -> String? {
        if #available(macOS 13.0, iOS 16.0, *) {
            return locale.language.languageCode?.identifier
        }
        let normalized = locale.identifier.replacingOccurrences(of: "-", with: "_")
        let parts = normalized.split(separator: "_")
        return parts.first.map(String.init)
    }

    func start() throws {
        try TranscriptionAuthorization.ensureAuthorized()
        let key = SpeechRecognizerPool.key(for: config.localeIdentifier)
        guard let recognizer = SpeechRecognizerPool.checkOut(localeIdentifier: config.localeIdentifier) else {
            throw TranscriptionFailure(code: .recognizerUnavailable, message: "Speech recognizer unavailable")
        }
        if !recognizer.isAvailable {
            SpeechRecognizerPool.checkIn(recognizer, key: key)
            throw TranscriptionFailure(code: .recognizerUnavailable, message: "Speech recognizer unavailable")
        }
        if let previous = self.recognizer, let previousKey = recognizerKey {
            SpeechRecognizerPool.checkIn(previous, key: previousKey)
        }
        self.recognizer = recognizer
        recognizerKey = key
        startRecognition()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        queue.async { [weak self] in
            guard let self, self.request != nil, self.task != nil else { return }
            self.request?.append(buffer)
        }
    }

    func stop() {
        // Cancel any pending throttled publish synchronously, before the async
        // teardown below, so a scheduled result can't be delivered for a session
        // the caller was just told had stopped. (Same ordering as
        // HelperSpeechTranscriber.stop(), which needed this explicitly after a
        // proven stale-transcript-after-stop bug in its sibling throttler.)
        throttler.cancel()
        setCurrentRequest(nil)
        queue.async { [weak self] in
            self?.request?.endAudio()
            self?.task?.cancel()
            self?.task = nil
            self?.request = nil
            if let recognizer = self?.recognizer, let key = self?.recognizerKey {
                SpeechRecognizerPool.checkIn(recognizer, key: key)
            }
            self?.recognizer = nil
            self?.recognizerKey = nil
        }
    }

    private func startRecognition() {
        guard let recognizer else { return }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if config.requiresOnDevice {
            guard recognizer.supportsOnDeviceRecognition else {
                let failure = TranscriptionFailure(code: .onDeviceUnsupported, message: "On-device recognition is not supported for this locale.")
                onError?(failure)
                return
            }
            request.requiresOnDeviceRecognition = true
        }
        self.request = request
        setCurrentRequest(request)

        task = recognizer.recognitionTask(with: request) { [weak self] (result: SFSpeechRecognitionResult?, error: Error?) in
            guard let self else { return }
            if let error {
                let nsError = error as NSError
                let wrapped = TranscriptionFailure(
                    code: .recognitionFailed,
                    message: "Speech error (\(nsError.domain) \(nsError.code)): \(nsError.localizedDescription)"
                )
                // Cancelling a task in stop() or during a restart reports an error for it;
                // only the current task's errors are real.
                guard self.isCurrent(request) else { return }
                print("[Speech In-Process] task error domain=\(nsError.domain) code=\(nsError.code) restarting=\(self.shouldRestart(for: error)) message=\(nsError.localizedDescription)")
                if self.shouldRestart(for: error) {
                    self.restartRecognition(after: request)
                    return
                }
                self.onError?(wrapped)
                return
            }
            guard let result, self.isCurrent(request) else { return }
            let text = result.bestTranscription.formattedString
            let confidence = result.bestTranscription.segments.last.map { Double($0.confidence) }
            if result.isFinal {
                self.throttler.publish(isFinal: true, targetHz: self.config.publishHz) { [weak self] in
                    self?.onFinal?(text, confidence)
                }
                // A final result ends the task: audio appended afterwards is ignored. Start a
                // fresh task right away instead of waiting for the controller's stall watchdog,
                // which dropped several seconds of speech after every final.
                self.restartRecognition(after: request)
            } else {
                self.throttler.publish(isFinal: false, targetHz: self.config.publishHz) { [weak self] in
                    self?.onPartial?(text, confidence)
                }
            }
        }
    }

    /// Whether `request` still belongs to the running session (not stopped or replaced).
    private func isCurrent(_ request: SFSpeechAudioBufferRecognitionRequest) -> Bool {
        currentRequestLock.lock()
        defer { currentRequestLock.unlock() }
        return currentRequest === request
    }

    private func setCurrentRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        currentRequestLock.lock()
        currentRequest = request
        currentRequestLock.unlock()
    }

    /// Replaces the task that owned `request` with a fresh one, unless the session was stopped
    /// or the task was already replaced.
    private func restartRecognition(after request: SFSpeechAudioBufferRecognitionRequest) {
        queue.async { [weak self] in
            guard let self, self.isCurrent(request), self.recognizer != nil else { return }
            // Retire the old request first so its cancellation error is ignored.
            self.setCurrentRequest(nil)
            self.request?.endAudio()
            self.task?.cancel()
            self.task = nil
            self.request = nil
            self.startRecognition()
        }
    }

    private func shouldRestart(for error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == "SFSpeechRecognizerErrorDomain" {
            if nsError.code == 203 {
                return true
            }
        }
        let lower = nsError.localizedDescription.lowercased()
        if lower.contains("no speech") {
            return true
        }
        return false
    }
}
final class InProcessSpeechTranscriberAdapter: SpeechTranscribing {
    private let transcriber: SpeechTranscriber

    var onPartial: ((String, Double?) -> Void)?
    var onFinal: ((String, Double?) -> Void)?
    var onError: ((TranscriptionFailure) -> Void)?

    init(config: SpeechTranscriber.Config) {
        transcriber = SpeechTranscriber(config: config)
        transcriber.onPartial = { [weak self] text, confidence in
            self?.onPartial?(text, confidence)
        }
        transcriber.onFinal = { [weak self] text, confidence in
            self?.onFinal?(text, confidence)
        }
        transcriber.onError = { [weak self] failure in
            self?.onError?(failure)
        }
    }

    func start() throws {
        try transcriber.start()
    }

    func append(pcmData: Data, sampleRate: Double) {
        guard let buffer = bufferFromInt16(data: pcmData, sampleRate: sampleRate) else { return }
        transcriber.append(buffer)
    }

    func stop() {
        transcriber.stop()
    }

    private func bufferFromInt16(data: Data, sampleRate: Double) -> AVAudioPCMBuffer? {
        guard let audioFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true) else {
            return nil
        }
        let frameCount = AVAudioFrameCount(data.count / MemoryLayout<Int16>.size)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount
        let dst = buffer.int16ChannelData?.pointee
        data.withUnsafeBytes { raw in
            if let src = raw.baseAddress, let dst {
                memcpy(dst, src, data.count)
            }
        }
        return buffer
    }
}

