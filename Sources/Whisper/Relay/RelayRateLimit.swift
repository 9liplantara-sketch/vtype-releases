import Foundation

/// Classifies relay HTTP failures and decides whether a temporary Groq
/// rate limit can be retried once, without retrying a monthly budget refusal.
enum RelayRateLimit {
    enum Kind: Equatable {
        case monthlyBudget
        case userLimit
        case temporaryRateLimit
        case other
    }

    struct Failure: Equatable {
        var status: Int
        var code: String
        var retryAfter: TimeInterval?
        var limitKind: String?
        var dailyRequestLimit: String?
        var dailyRequestsRemaining: String?
        var resetRequests: String?
    }

    /// Automatic retry waits no longer than this. A longer wait stays as 復元待ち.
    static let maxAutomaticWait: TimeInterval = 10
    static let fallbackWait: TimeInterval = 3
    static let maxAutomaticRetries = 1

    static func failure(status: Int, body: String, headers: [AnyHashable: Any]) -> Failure {
        var code = ""
        var limitKind: String?
        if let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            code = json["error"] as? String ?? ""
            limitKind = json["limitKind"] as? String
        }
        let normalized = Dictionary(uniqueKeysWithValues: headers.map {
            (String(describing: $0.key).lowercased(), String(describing: $0.value))
        })
        return Failure(
            status: status,
            code: code,
            retryAfter: parseRetryAfter(normalized["retry-after"]),
            limitKind: limitKind ?? normalized["x-vtype-limit-kind"],
            dailyRequestLimit: normalized["x-ratelimit-limit-requests"],
            dailyRequestsRemaining: normalized["x-ratelimit-remaining-requests"],
            resetRequests: normalized["x-ratelimit-reset-requests"]
        )
    }

    static func kind(of failure: Failure) -> Kind {
        guard failure.status == 429 else { return .other }
        switch failure.code {
        case "org_limit":
            return .monthlyBudget
        case "user_limit":
            return .userLimit
        case "upstream_asr_failed", "upstream_format_failed":
            return .temporaryRateLimit
        default:
            return .other
        }
    }

    static func message(for kind: Kind) -> String {
        switch kind {
        case .monthlyBudget:
            return "月額予算の上限に達しました"
        case .userLimit:
            return "このアカウントの利用上限に達しました"
        case .temporaryRateLimit:
            return "APIが一時的に混み合っています"
        case .other:
            return "利用上限に達しました。"
        }
    }

    /// Seconds to wait before the single automatic retry, or nil to leave the
    /// recording as 復元待ち.
    static func automaticRetryDelay(for failure: Failure, retriesAlready: Int) -> TimeInterval? {
        guard kind(of: failure) == .temporaryRateLimit else { return nil }
        guard retriesAlready < maxAutomaticRetries else { return nil }
        if let limitKind = failure.limitKind?.lowercased(),
           limitKind.contains("day") {
            return nil
        }
        let wait = failure.retryAfter ?? fallbackWait
        guard wait >= 0, wait <= maxAutomaticWait else { return nil }
        return wait
    }

    static func parseRetryAfter(_ raw: String?) -> TimeInterval? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw) {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSinceNow)
    }
}
