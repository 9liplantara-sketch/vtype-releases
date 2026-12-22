import Foundation

/// Gemini Flash-Lite text cleanup. Uses the Google AI Studio generateContent
/// endpoint and an API key stored in the Keychain.
enum GeminiClient {
    static let keychainAccount = "gemini-api-key"
    static let defaultModel = "gemini-3.5-flash-lite"

    static func complete(
        system: String,
        user: String,
        model: String,
        apiKey: String,
        maxTokens: Int,
        timeout: TimeInterval
    ) async throws -> String {
        let modelID = model.isEmpty ? defaultModel : model
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(modelID):generateContent") else {
            throw RewriteError.invalidBaseURL(modelID)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = timeout

        func payload(includeThinking: Bool) -> [String: Any] {
            var generation: [String: Any] = [
                "maxOutputTokens": maxTokens,
                "temperature": 0.2
            ]
            if includeThinking {
                generation["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }
            return [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": user]]]],
                "generationConfig": generation
            ]
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        request.httpBody = try JSONSerialization.data(withJSONObject: payload(includeThinking: true))
        var (data, response) = try await URLSession(configuration: config).data(for: request)
        var code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 400 {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload(includeThinking: false))
            (data, response) = try await URLSession(configuration: config).data(for: request)
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        guard (200..<300).contains(code) else {
            let message = String(data: data, encoding: .utf8) ?? "unknown"
            throw NSError(domain: "Gemini", code: code, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let candidates = json?["candidates"] as? [[String: Any]]
        if let reason = candidates?.first?["finishReason"] as? String, reason == "MAX_TOKENS" {
            throw RewriteError.truncated
        }
        let content = candidates?.first?["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]]
        let text = parts?.compactMap { $0["text"] as? String }.joined() ?? ""
        return text
    }

    static func testConnection(apiKey: String, model: String = defaultModel) async throws {
        _ = try await complete(
            system: "Reply with the single word OK.",
            user: "ping",
            model: model,
            apiKey: apiKey,
            maxTokens: 16,
            timeout: 20
        )
    }
}
