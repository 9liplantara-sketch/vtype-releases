import Foundation

/// Cloud speech-to-text through Groq's OpenAI-compatible Whisper endpoint.
/// The API key stays in the Keychain; audio leaves the Mac only for this call.
enum GroqTranscriptionClient {
    static let keychainAccount = "groq-api-key"
    static let defaultModel = "whisper-large-v3-turbo"
    static let chatBaseURL = "https://api.groq.com/openai/v1"
    /// Production Groq LLM used for Japanese dictation cleanup. Same API key as Whisper.
    static let defaultChatModel = "openai/gpt-oss-120b"
    static let fastChatModel = "openai/gpt-oss-20b"
    static let endpoint = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!

    static func isGroqBaseURL(_ baseURL: String) -> Bool {
        baseURL.lowercased().contains("api.groq.com")
    }

    enum ClientError: LocalizedError {
        case missingKey
        case http(Int, String)
        case empty
        case decoding

        var errorDescription: String? {
            switch self {
            case .missingKey: return "Groq APIキーが設定されていません。"
            case .http(let code, let body):
                if code == 401 { return "Groq APIキーが正しくありません。" }
                if code == 429 { return "Groq の利用上限に達しました。" }
                return "Groq の認識に失敗しました (\(code)): \(body.prefix(120))"
            case .empty: return "No speech detected."
            case .decoding: return "Groq の応答を読めませんでした。"
            }
        }
    }

    struct Segment {
        var start: Double
        var end: Double
        var text: String
        var avgLogprob: Double?
        var compressionRatio: Double?
        var noSpeechProb: Double?
    }

    struct VerboseTranscript {
        var text: String
        var duration: Double?
        var segments: [Segment]
        var requestBytes: Int
        var wavBytes: Int
        var uploadSeconds: Double = 0
        var recognizeSeconds: Double = 0
    }

    /// Splits one Groq call into upload time and server/response time.
    private final class TimingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var uploadSeconds: Double = 0
        private var recognizeSeconds: Double = 0

        var timing: (upload: Double, recognize: Double) {
            lock.lock(); defer { lock.unlock() }
            return (uploadSeconds, recognizeSeconds)
        }

        /// Metrics can arrive just after `data(for:)` returns.
        func waitForTiming() async -> (upload: Double, recognize: Double) {
            for _ in 0..<25 {
                let current = timing
                if current.upload > 0 || current.recognize > 0 { return current }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return timing
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didFinishCollecting metrics: URLSessionTaskMetrics
        ) {
            guard let item = metrics.transactionMetrics.last else { return }
            var upload: Double = 0
            var recognize: Double = 0
            if let start = item.requestStartDate, let end = item.requestEndDate {
                upload = max(0, end.timeIntervalSince(start))
            }
            if let requestEnd = item.requestEndDate ?? item.requestStartDate,
               let responseEnd = item.responseEndDate {
                recognize = max(0, responseEnd.timeIntervalSince(requestEnd))
            }
            lock.lock()
            uploadSeconds = upload
            recognizeSeconds = recognize
            lock.unlock()
        }
    }

    static func transcribe(
        wav: Data,
        apiKey: String,
        model: String = defaultModel,
        language: String?,
        prompt: String,
        timeout: TimeInterval
    ) async throws -> String {
        let verbose = try await transcribeVerbose(
            wav: wav,
            apiKey: apiKey,
            model: model,
            language: language,
            prompt: prompt,
            timeout: timeout,
            verbose: false
        )
        return verbose.text
    }

    static func transcribeVerbose(
        wav: Data,
        apiKey: String,
        model: String = defaultModel,
        language: String?,
        prompt: String,
        timeout: TimeInterval,
        verbose: Bool = true
    ) async throws -> VerboseTranscript {
        guard !apiKey.isEmpty else { throw ClientError.missingKey }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        field("model", model)
        field("response_format", verbose ? "verbose_json" : "json")
        field("temperature", "0")
        if verbose { field("timestamp_granularities[]", "segment") }
        if let language, !language.isEmpty { field("language", language) }
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        request.httpBody = body

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let metrics = TimingDelegate()
        let session = URLSession(configuration: config, delegate: metrics, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let requestStarted = Date()
        let (data, response) = try await session.data(for: request)
        let requestSeconds = Date().timeIntervalSince(requestStarted)
        let split = await metrics.waitForTiming()
        let uploadSeconds = split.upload
        let recognizeSeconds = split.recognize > 0 ? split.recognize : max(0, requestSeconds - uploadSeconds)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw ClientError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ClientError.decoding
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ClientError.empty }

        var segments: [Segment] = []
        if let rawSegments = json["segments"] as? [[String: Any]] {
            for item in rawSegments {
                segments.append(Segment(
                    start: item["start"] as? Double ?? 0,
                    end: item["end"] as? Double ?? 0,
                    text: (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    avgLogprob: item["avg_logprob"] as? Double,
                    compressionRatio: item["compression_ratio"] as? Double,
                    noSpeechProb: item["no_speech_prob"] as? Double
                ))
            }
        }
        return VerboseTranscript(
            text: trimmed,
            duration: json["duration"] as? Double,
            segments: segments,
            requestBytes: body.count,
            wavBytes: wav.count,
            uploadSeconds: uploadSeconds,
            recognizeSeconds: recognizeSeconds
        )
    }

    /// Checks that the key is accepted. Does not send audio.
    static func testConnection(apiKey: String) async throws {
        guard !apiKey.isEmpty else { throw ClientError.missingKey }
        var request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/models")!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw ClientError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
    }
}
