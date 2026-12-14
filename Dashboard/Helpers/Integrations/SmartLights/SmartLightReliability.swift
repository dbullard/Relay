import Foundation
import Security

// MARK: - Hue bridge TLS trust

/// Decides whether to trust the TLS certificate a Hue bridge presents.
///
/// A Hue bridge's certificate is signed by Signify's private "Hue Bridge" root CA, which is not in the
/// system trust store, and its common name is the bridge ID (16 lowercase hex digits, e.g.
/// `001788fffe123456`), not its IP address. Validating it against the system roots with the IP as the host
/// name therefore fails for every real bridge. Signify only publishes its root CAs behind the developer
/// login, and the Bridge Pro uses a newer one, so Relay does not embed them. Instead it:
///  1. accepts a certificate the system already trusts for the bridge ID (a future publicly signed cert);
///  2. otherwise accepts a certificate whose common name is the saved bridge ID;
///  3. when no bridge ID is saved yet, accepts a certificate whose common name looks like a bridge ID and
///     reports it so the profile can remember it (trust on first use: pairing needs the link button).
/// A certificate for a different bridge (for example after a DHCP lease moved) is rejected with a clear
/// reason instead of Relay silently talking to the wrong bridge.
nonisolated enum HueBridgeTrust {
    enum Outcome: Equatable {
        case trusted(bridgeID: String?)
        case rejected(String)
    }

    /// Lower-cased bridge ID if `raw` is a valid one (16 hex digits), else nil.
    static func normalizedBridgeID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              trimmed.count == 16,
              trimmed.allSatisfy(\.isHexDigit) else {
            return nil
        }
        return trimmed
    }

    static func evaluate(trust: SecTrust, expectedBridgeID: String?) -> Outcome {
        let expected = normalizedBridgeID(expectedBridgeID)
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return .rejected("The Hue bridge did not present a certificate.")
        }
        var commonNameRef: CFString?
        SecCertificateCopyCommonName(leaf, &commonNameRef)
        let presentedID = normalizedBridgeID(commonNameRef as String?)

        if let expected {
            SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, expected as CFString))
            if SecTrustEvaluateWithError(trust, nil) {
                return .trusted(bridgeID: expected)
            }
            if presentedID == expected {
                return .trusted(bridgeID: expected)
            }
            if let presentedID {
                return .rejected("This address now answers as Hue bridge \(presentedID.uppercased()), not the saved bridge \(expected.uppercased()). If the bridge was replaced or its IP address changed, update the address or pair again.")
            }
            return .rejected("The device at this address is not the saved Hue bridge \(expected.uppercased()).")
        }

        if let presentedID {
            return .trusted(bridgeID: presentedID)
        }
        return .rejected("The device at this address did not identify itself as a Hue bridge.")
    }
}

// MARK: - Coalescing

/// Latest-wins coalescing for commands that set a level (brightness, colour, colour temperature).
///
/// When a fader or another fast source drives a light, each change used to start its own request, so a
/// one-second drag could queue dozens of requests and blow the Hue (about 10 commands/s) and Govee
/// (10 requests/min per device) limits, and they could land out of order. Now only one command per key
/// is in flight; while it runs, newer commands replace the waiting one, and every caller whose command
/// was replaced gets the result of the command that finally ran. The light ends at the last value sent.
actor SmartLightCommandCoalescer {
    static let shared = SmartLightCommandCoalescer()

    typealias Operation = @Sendable () async throws -> SmartLightDeviceState

    private struct Pending {
        var operation: Operation
        var waiters: [CheckedContinuation<SmartLightDeviceState, Error>]
    }

    private var busyKeys: Set<String> = []
    private var pending: [String: Pending] = [:]

    func submit(key: String, operation: @escaping Operation) async throws -> SmartLightDeviceState {
        if busyKeys.contains(key) {
            return try await withCheckedThrowingContinuation { continuation in
                if var waiting = pending[key] {
                    waiting.operation = operation
                    waiting.waiters.append(continuation)
                    pending[key] = waiting
                } else {
                    pending[key] = Pending(operation: operation, waiters: [continuation])
                }
            }
        }
        busyKeys.insert(key)
        let result: Result<SmartLightDeviceState, Error>
        do {
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }
        runNextIfWaiting(key: key)
        return try result.get()
    }

    private func runNextIfWaiting(key: String) {
        guard let next = pending.removeValue(forKey: key) else {
            busyKeys.remove(key)
            return
        }
        Task {
            let result: Result<SmartLightDeviceState, Error>
            do {
                result = .success(try await next.operation())
            } catch {
                result = .failure(error)
            }
            for waiter in next.waiters {
                waiter.resume(with: result)
            }
            self.runNextIfWaiting(key: key)
        }
    }
}

// MARK: - Pacing

/// Spaces requests that share a key (one Hue bridge, one Govee device) at least `interval` apart.
actor SmartLightRateGate {
    static let shared = SmartLightRateGate()

    private var nextSlot: [String: ContinuousClock.Instant] = [:]

    func waitForSlot(key: String, interval: Duration) async {
        let clock = ContinuousClock()
        let now = clock.now
        let slot = max(now, nextSlot[key] ?? now)
        nextSlot[key] = slot + interval
        if slot > now {
            try? await clock.sleep(until: slot)
        }
    }
}

/// Hue: about 10 commands a second to lights (Hue CLIP API "core concepts"). Govee cloud: 10 control
/// requests a minute per device, so bursts to one device are at least spread out.
nonisolated enum SmartLightPacing {
    static let hueCommandInterval: Duration = .milliseconds(100)
    static let goveeCommandInterval: Duration = .seconds(1)
}

// MARK: - Retry

nonisolated enum SmartLightRetryPolicy {
    /// One quick retry for connection-level failures that a second try usually fixes: a pooled
    /// keep-alive connection the bridge dropped (after a reboot or a Wi-Fi blip) shows up as
    /// `networkConnectionLost` on the first request that reuses it. Timeouts are not retried, so a dead
    /// bridge still fails within one timeout. All Relay commands set absolute values, so they are safe to repeat.
    static func isTransient(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return [.networkConnectionLost, .cannotConnectToHost].contains(urlError.code)
    }

    static let retryDelay: Duration = .milliseconds(400)
}

// MARK: - Last known power (for toggle)

/// Remembers the last power state Relay set or read per light, so Toggle still does the right thing
/// when the light's state can't be read (Govee groups, a slow cloud response).
actor SmartLightPowerMemory {
    static let shared = SmartLightPowerMemory()

    private var states: [String: Bool] = [:]

    func record(_ isOn: Bool?, profileID: UUID, deviceID: String) {
        guard let isOn else { return }
        states["\(profileID.uuidString)|\(deviceID)"] = isOn
    }

    func lastKnown(profileID: UUID, deviceID: String) -> Bool? {
        states["\(profileID.uuidString)|\(deviceID)"]
    }
}

// MARK: - Log redaction

nonisolated enum SmartLightLogRedaction {
    private static let secretPattern = try! NSRegularExpression(
        pattern: #""(username|clientkey|apiKey|api_key|Govee-API-Key)"\s*:\s*"[^"]*""#,
        options: [.caseInsensitive]
    )

    /// Replaces Hue application keys / client keys and API keys in a response body before it is logged.
    static func redact(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return secretPattern.stringByReplacingMatches(in: text, range: range, withTemplate: #""$1":"<redacted>""#)
    }
}
