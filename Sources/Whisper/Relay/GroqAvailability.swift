import Foundation

/// Remembers when Groq recognition is limited, so later dictations can use
/// on-device recognition without calling Groq again before the limit resets.
enum GroqAvailability {
    static let untilKey = "labGroqASRUnavailableUntil"

    static func isBlocked(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let until = defaults.object(forKey: untilKey) as? Date else { return false }
        if until > now { return true }
        defaults.removeObject(forKey: untilKey)
        return false
    }

    static func block(until: Date, defaults: UserDefaults = .standard) {
        let existing = defaults.object(forKey: untilKey) as? Date
        if let existing, existing > until { return }
        defaults.set(until, forKey: untilKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: untilKey)
    }

    /// Chooses how long to avoid Groq after a rate-limit response.
    /// Unknown reset times use a short pause so Groq is tried again soon.
    static func unavailableUntil(
        retryAfter: TimeInterval?,
        resetRequests: String?,
        limitKind: String?,
        remainingRequests: String?,
        now: Date = Date()
    ) -> Date {
        if let retryAfter, retryAfter > 0 {
            return now.addingTimeInterval(min(retryAfter, 24 * 60 * 60))
        }
        if let reset = parseReset(resetRequests), reset > 0 {
            let daily = (limitKind ?? "").contains("day") || remainingRequests == "0"
            if daily || reset <= 24 * 60 * 60 {
                return now.addingTimeInterval(min(reset, 24 * 60 * 60))
            }
        }
        if (limitKind ?? "").contains("day") {
            return now.addingTimeInterval(60 * 60)
        }
        return now.addingTimeInterval(60)
    }

    /// Parses Groq reset values such as `23h45m36s`, `2m59.56s`, `7.66s`, or seconds.
    static func parseReset(_ raw: String?) -> TimeInterval? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !text.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(text) { return max(0, seconds) }
        var total: TimeInterval = 0
        var matched = false
        let pattern = #"([0-9]+(?:\.[0-9]+)?)(ms|h|m|s)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let valueRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  let value = Double(text[valueRange]) else { continue }
            matched = true
            switch text[unitRange] {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "ms": total += value / 1000
            default: total += value
            }
        }
        text = ""
        return matched ? total : nil
    }

    /// Groq failures that may use on-device recognition.
    /// Monthly budget limits, per-account limits, authentication failures,
    /// and disabled accounts stay as failures.
    static func allowsOnDeviceFallback(_ error: Error) -> Bool {
        if let relay = error as? RelayClient.ClientError {
            switch relay {
            case .limited(let failure):
                return RelayRateLimit.kind(of: failure) == .temporaryRateLimit
            case .http(let code, let body):
                if code == 401 || code == 403 { return false }
                if code == 429 {
                    let failure = RelayRateLimit.failure(status: code, body: body, headers: [:])
                    return RelayRateLimit.kind(of: failure) == .temporaryRateLimit
                }
                if code == 404 { return false }
                return code >= 500 || code == 408
            case .missingBaseURL, .missingSession:
                return false
            case .decoding:
                return true
            case .empty:
                return false
            }
        }
        if error is URLError { return true }
        if error is TranscriptionService.TranscriptionError { return false }
        return false
    }
}
