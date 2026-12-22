import Foundation

/// Talks to the shared VType relay. Audio and text pass through for one
/// request and are not stored by the client. The Groq key never leaves
/// the server. Personal use keeps talking to Groq directly.
enum RelayClient {
    static let sessionAccount = "vtype-relay-session"

    enum ClientError: LocalizedError {
        case missingBaseURL
        case missingSession
        case http(Int, String)
        case limited(RelayRateLimit.Failure)
        case decoding
        case empty

        var errorDescription: String? {
            switch self {
            case .missingBaseURL: return "共通API中継のURLが設定されていません。"
            case .missingSession: return "共通API中継を使うには研究室サイトの認証が必要です。"
            case .http(let code, let body):
                if code == 401 { return "ログインの期限が切れています。もう一度ログインしてください。" }
                if code == 403 { return "このアカウントでは VType を使えません。" }
                if code == 404 { return "音声入力のサーバー準備が完了していません。" }
                if code == 429 {
                    let failure = RelayRateLimit.failure(status: code, body: body, headers: [:])
                    return RelayRateLimit.message(for: RelayRateLimit.kind(of: failure))
                }
                return "共通API中継に失敗しました (\(code))"
            case .limited(let failure):
                return RelayRateLimit.message(for: RelayRateLimit.kind(of: failure))
            case .decoding: return "共通API中継の応答を読めませんでした。"
            case .empty: return "No speech detected."
            }
        }

        var rateLimitFailure: RelayRateLimit.Failure? {
            switch self {
            case .limited(let failure):
                return failure
            case .http(let code, let body) where code == 429:
                return RelayRateLimit.failure(status: code, body: body, headers: [:])
            default:
                return nil
            }
        }
    }

    /// Records only rate-limit numbers from a successful relay response.
    static func logRateLimitHeaders(_ response: URLResponse) {
        guard AppPaths.isLab, let http = response as? HTTPURLResponse else { return }
        let names = [
            "x-vtype-asr-x-ratelimit-limit-requests",
            "x-vtype-asr-x-ratelimit-remaining-requests",
            "x-vtype-asr-x-ratelimit-reset-requests",
            "x-vtype-format-x-ratelimit-limit-requests",
            "x-vtype-format-x-ratelimit-remaining-requests",
            "x-vtype-format-x-ratelimit-limit-tokens",
            "x-vtype-format-x-ratelimit-remaining-tokens",
            "x-vtype-format-x-ratelimit-reset-tokens",
        ]
        let parts = names.compactMap { name -> String? in
            guard let value = http.value(forHTTPHeaderField: name) else { return nil }
            return "\(name)=\(value)"
        }
        if !parts.isEmpty {
            DevLog.write("rate-limit: success " + parts.joined(separator: " "))
        }
    }

    static func responseError(status: Int, data: Data, response: URLResponse) -> ClientError {
        let body = String(data: data, encoding: .utf8) ?? ""
        if status == 429 {
            let headers = (response as? HTTPURLResponse)?.allHeaderFields ?? [:]
            return .limited(RelayRateLimit.failure(status: status, body: body, headers: headers))
        }
        return .http(status, body)
    }

    static var baseURL: URL? {
        let raw = (UserDefaults.standard.string(forKey: PrefKey.relayBaseURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), url.scheme == "https" || url.host == "127.0.0.1" || url.host == "localhost" else {
            return nil
        }
        return url
    }

    static var sessionToken: String? {
        let token = Keychain.get(account: sessionAccount) ?? ""
        return token.isEmpty ? nil : token
    }

    /// One session for the relay so later dictations reuse the TLS connection.
    private static let http: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    struct DictateResult {
        var text: String
        var formatted: String?
        var formatError: String?
        var reserveSeconds: Double
        var recognizeSeconds: Double
        var formatSeconds: Double
        var requestSeconds: Double
        var asrRequestsRemaining: String?
        var asrResetRequests: String?
    }

    static func transcribe(
        wav: Data,
        language: String?,
        prompt: String,
        timeout: TimeInterval
    ) async throws -> String {
        guard let base = baseURL else { throw ClientError.missingBaseURL }
        guard let token = sessionToken else { throw ClientError.missingSession }

        var request = URLRequest(url: base.appendingPathComponent("v1/transcribe"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        if let language, !language.isEmpty {
            request.setValue(language, forHTTPHeaderField: "X-VType-Language")
        }
        if !prompt.isEmpty {
            request.setValue(prompt, forHTTPHeaderField: "X-VType-Prompt")
        }
        request.timeoutInterval = timeout
        request.httpBody = wav

        let (data, response) = try await http.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw responseError(status: code, data: data, response: response)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ClientError.decoding
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ClientError.empty }
        return trimmed
    }

    /// One round trip for recognition and formatting. Older relays answer 404,
    /// and the caller then uses the separate endpoints.
    static func dictate(
        audio: Data,
        contentType: String,
        duration: TimeInterval,
        language: String?,
        prompt: String,
        dictionary: [VocabularyEntry],
        timeout: TimeInterval
    ) async throws -> DictateResult {
        guard let base = baseURL else { throw ClientError.missingBaseURL }
        guard let token = sessionToken else { throw ClientError.missingSession }
        var request = URLRequest(url: base.appendingPathComponent("v1/dictate"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(duration), forHTTPHeaderField: "X-VType-Duration-Seconds")
        if let language, !language.isEmpty {
            request.setValue(language, forHTTPHeaderField: "X-VType-Language")
        }
        if !prompt.isEmpty {
            request.setValue(prompt, forHTTPHeaderField: "X-VType-Prompt")
        }
        if !dictionary.isEmpty {
            let hints = dictionary.prefix(40).map { entry -> [String: String] in
                [
                    "spelling": entry.spelling,
                    "reading": entry.reading,
                    "aliases": entry.aliases.joined(separator: "、")
                ]
            }
            if let data = try? JSONSerialization.data(withJSONObject: hints) {
                let header = "b64:" + data.base64EncodedString()
                if header.count < 3500 {
                    request.setValue(header, forHTTPHeaderField: "X-VType-Dictionary")
                }
            }
        }
        request.timeoutInterval = timeout
        request.httpBody = audio
        let started = Date()
        let (data, response) = try await http.data(for: request)
        let elapsed = Date().timeIntervalSince(started)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw ClientError.http(404, "dictate_unavailable") }
        guard (200..<300).contains(code) else {
            throw responseError(status: code, data: data, response: response)
        }
        logRateLimitHeaders(response)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ClientError.decoding
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ClientError.empty }
        let timing = json["timing"] as? [String: Any]
        let formatted = (json["formatted"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return DictateResult(
            text: trimmed,
            formatted: (formatted?.isEmpty == false) ? formatted : nil,
            formatError: json["formatError"] as? String,
            reserveSeconds: timing?["reserveSeconds"] as? Double ?? 0,
            recognizeSeconds: timing?["recognizeSeconds"] as? Double ?? 0,
            formatSeconds: timing?["formatSeconds"] as? Double ?? 0,
            requestSeconds: elapsed,
            asrRequestsRemaining: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-vtype-asr-x-ratelimit-remaining-requests"),
            asrResetRequests: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-vtype-asr-x-ratelimit-reset-requests")
        )
    }

    static func format(
        transcript: String,
        related: [VocabularyEntry],
        timeout: TimeInterval
    ) async throws -> String {
        guard let base = baseURL else { throw ClientError.missingBaseURL }
        guard let token = sessionToken else { throw ClientError.missingSession }

        let hints = related.map { entry -> [String: String] in
            [
                "spelling": entry.spelling,
                "reading": entry.reading,
                "aliases": entry.aliases.joined(separator: "、")
            ]
        }
        let payload: [String: Any] = [
            "transcript": transcript,
            "dictionary": hints
        ]
        var request = URLRequest(url: base.appendingPathComponent("v1/format"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await http.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw responseError(status: code, data: data, response: response)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ClientError.decoding
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
