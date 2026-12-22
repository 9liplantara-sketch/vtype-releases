import AVFoundation
import Foundation
import Speech

/// On-device recognition through Apple's Speech framework.
/// Used by the lab build only when Groq recognition cannot run.
/// Cloud recognition is never requested: if on-device recognition is
/// unavailable, the recording stays available for recovery.
enum AppleSpeechTranscriber {
    enum Failure: LocalizedError {
        case notAuthorized
        case onDeviceUnavailable
        case recognizerUnavailable
        case empty
        case recognitionFailed(String)

        var errorDescription: String? {
            switch self {
            case .notAuthorized:
                return "Macの音声認識が許可されていません。初回セットアップで音声認識を許可してください。"
            case .onDeviceUnavailable:
                return "このMacでは端末内の音声認識を利用できません。録音は保存してあります。"
            case .recognizerUnavailable:
                return "Macの音声認識を開始できませんでした。録音は保存してあります。"
            case .empty:
                return "認識できませんでした"
            case .recognitionFailed(let message):
                return "Macの音声認識に失敗しました。\(message)"
            }
        }
    }

    /// Apple file recognition is reliable for shorter requests. Longer
    /// recordings are split near quiet points and joined in order.
    static let chunkSeconds: Double = 50
    static let sampleRate: Double = 16_000

    static var authorizationStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static var isAuthorized: Bool {
        authorizationStatus == .authorized
    }

    static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    static func supportsOnDeviceRecognition(locale: Locale = Locale(identifier: "ja-JP")) -> Bool {
        SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
    }

    static func transcribe(
        samples: [Float],
        language: String?,
        vocabulary: [String]
    ) async throws -> String {
        guard !samples.isEmpty else { throw Failure.empty }

        // macOS 26 on-device transcription works even when Siri and Dictation
        // are turned off. The older recognizer reports that those services are
        // disabled and cannot transcribe in that state.
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
            let text = try await transcribeWithAnalyzer(
                samples: samples,
                locale: localeFor(language),
                vocabulary: vocabulary
            )
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw Failure.empty }
            return trimmed
        }

        guard isAuthorized else { throw Failure.notAuthorized }

        let locale = localeFor(language)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw Failure.recognizerUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw Failure.onDeviceUnavailable
        }

        let ranges = chunkRanges(samples: samples)
        var pieces: [String] = []
        for range in ranges {
            let chunk = Array(samples[range])
            if AudioLevel.isSilent(chunk) { continue }
            let text = try await recognize(chunk, recognizer: recognizer, vocabulary: vocabulary)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                pieces.append(trimmed)
            }
        }
        let joined = join(pieces)
        guard !joined.isEmpty else { throw Failure.empty }
        return joined
    }

    static func localeFor(_ language: String?) -> Locale {
        guard let language, !language.isEmpty else { return Locale(identifier: "ja-JP") }
        if language.lowercased().hasPrefix("ja") { return Locale(identifier: "ja-JP") }
        return Locale(identifier: language)
    }

    /// Splits long audio at the quietest point near each chunk boundary.
    /// Chunks do not overlap, so the joined text does not repeat a boundary.
    static func chunkRanges(samples: [Float], maxSeconds: Double = chunkSeconds) -> [Range<Int>] {
        let maxSamples = max(1, Int(maxSeconds * sampleRate))
        guard samples.count > maxSamples else { return [0..<samples.count] }

        var ranges: [Range<Int>] = []
        var start = 0
        let search = Int(4 * sampleRate)
        let window = Int(0.2 * sampleRate)
        while start < samples.count {
            let remaining = samples.count - start
            if remaining <= maxSamples {
                ranges.append(start..<samples.count)
                break
            }
            let target = start + maxSamples
            let lower = max(start + maxSamples / 2, target - search)
            let upper = min(samples.count - window, target)
            var best = target
            var bestEnergy = Double.greatestFiniteMagnitude
            var index = lower
            while index <= upper {
                var energy = 0.0
                let end = min(samples.count, index + window)
                for offset in index..<end {
                    let value = Double(samples[offset])
                    energy += value * value
                }
                if energy < bestEnergy {
                    bestEnergy = energy
                    best = index + (end - index) / 2
                }
                index += window / 2
            }
            if best <= start { best = target }
            ranges.append(start..<best)
            start = best
        }
        return ranges
    }

    static func join(_ pieces: [String]) -> String {
        pieces.joined()
    }

    @available(macOS 26.0, *)
    private static func transcribeWithAnalyzer(
        samples: [Float],
        locale: Locale,
        vocabulary: [String]
    ) async throws -> String {
        let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) ?? locale
        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        let status = await AssetInventory.status(forModules: [transcriber])
        if status == .unsupported {
            throw Failure.onDeviceUnavailable
        }
        if status != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtype-apple-speech-\(UUID().uuidString).wav")
        try WAVEncoder.encode(samples: samples).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let context = AnalysisContext()
        if !vocabulary.isEmpty {
            context.contextualStrings[.general] = Array(vocabulary.prefix(100))
        }

        do {
            let audio = try AVAudioFile(forReading: url)
            let collector = Task { () throws -> String in
                var pieces: [String] = []
                for try await result in transcriber.results where result.isFinal {
                    pieces.append(String(result.text.characters))
                }
                return join(pieces)
            }
            let analyzer = try await SpeechAnalyzer(
                inputAudioFile: audio,
                modules: [transcriber],
                analysisContext: context,
                finishAfterFile: true
            )
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await collector.value
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure.recognitionFailed(error.localizedDescription)
        }
    }

    private static func recognize(
        _ samples: [Float],
        recognizer: SFSpeechRecognizer,
        vocabulary: [String]
    ) async throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtype-apple-speech-\(UUID().uuidString).wav")
        try WAVEncoder.encode(samples: samples).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        if !vocabulary.isEmpty {
            request.contextualStrings = Array(vocabulary.prefix(100))
        }
        if #available(macOS 13.0, *) {
            request.addsPunctuation = true
        }

        let duration = Double(samples.count) / sampleRate
        return try await withCheckedThrowingContinuation { continuation in
            let box = CompletionBox()
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    box.finish {
                        continuation.resume(returning: result.bestTranscription.formattedString)
                    }
                    return
                }
                if let error {
                    let nsError = error as NSError
                    // 1110: no speech detected in this portion.
                    if nsError.code == 1110 || nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 203 {
                        box.finish { continuation.resume(returning: "") }
                        return
                    }
                    box.finish {
                        continuation.resume(throwing: Failure.recognitionFailed(error.localizedDescription))
                    }
                }
            }
            let timeout = max(30, duration * 3 + 15)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                box.finish {
                    task.cancel()
                    continuation.resume(throwing: Failure.recognitionFailed("時間内に完了しませんでした。"))
                }
            }
        }
    }

    private final class CompletionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func finish(_ body: () -> Void) {
            lock.lock()
            if done {
                lock.unlock()
                return
            }
            done = true
            lock.unlock()
            body()
        }
    }
}
