import Foundation

/// Headless Groq checks used from `--compare-groq-formatters`.
/// Reads the key from the app Keychain and never prints it.
enum GroqFormatterComparison {
    static let flag = "--compare-groq-formatters"
    static let transcribeFlag = "--transcribe-wav"
    static let diagnoseFlag = "--diagnose-asr"
    static let formatFlag = "--format-transcript"

    static func runIfRequested() {
        let args = CommandLine.arguments
        if args.contains(flag) {
            runAndExit(compare: true, wavPath: wavArgument(in: args))
        } else if let wav = wavArgument(in: args), args.contains(transcribeFlag) {
            runAndExit(compare: false, wavPath: wav)
        } else if args.contains(diagnoseFlag) {
            runDiagnoseAndExit()
        } else if args.contains(formatFlag) {
            runFormatAndExit()
        }
    }

    private static func wavArgument(in args: [String]) -> String? {
        guard let index = args.firstIndex(of: transcribeFlag), args.indices.contains(index + 1) else {
            return nil
        }
        return args[index + 1]
    }

    private static func runAndExit(compare: Bool, wavPath: String?) -> Never {
        let semaphore = DispatchSemaphore(value: 0)
        var status: Int32 = 0
        Task.detached {
            do {
                try await run(compare: compare, wavPath: wavPath)
            } catch {
                fputs("error: \(error.localizedDescription)\n", stderr)
                status = 1
            }
            semaphore.signal()
        }
        semaphore.wait()
        exit(status)
    }

    private static func run(compare: Bool, wavPath: String?) async throws {
        guard let key = Keychain.get(account: GroqTranscriptionClient.keychainAccount), !key.isEmpty else {
            throw ComparisonError("Groq API key is not available in the app Keychain.")
        }

        let models = try await listModels(apiKey: key)
        let needed = [
            GroqTranscriptionClient.defaultModel,
            GroqTranscriptionClient.defaultChatModel,
            GroqTranscriptionClient.fastChatModel
        ]
        print("connection=ok")
        print("model_count=\(models.count)")
        for id in needed {
            print("\(id)=\(models.contains(id) ? "available" : "MISSING")")
        }
        if needed.contains(where: { !models.contains($0) }) {
            throw ComparisonError("A required Groq model is missing.")
        }

        if let wavPath {
            let wav = try Data(contentsOf: URL(fileURLWithPath: wavPath))
            let started = Date()
            let text = try await GroqTranscriptionClient.transcribe(
                wav: wav,
                apiKey: key,
                model: GroqTranscriptionClient.defaultModel,
                language: "ja",
                prompt: "",
                timeout: 90
            )
            let elapsed = Date().timeIntervalSince(started)
            let out = URL(fileURLWithPath: "build/groq-asr-check.json")
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            let payload: [String: Any] = [
                "elapsed_sec": elapsed,
                "chars": text.count,
                "text": text
            ]
            try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
                .write(to: out)
            print("asr_ok chars=\(text.count) elapsed_sec=\(String(format: "%.3f", elapsed))")
        }

        guard compare else { return }

        var results: [[String: Any]] = []
        var totalCost = 0.0
        for item in cases {
            var row: [String: Any] = [
                "id": item.id,
                "title": item.title,
                "input": item.text
            ]
            var modelRows: [String: Any] = [:]
            let maxTokens = max(2048, item.text.count * 3)
            for model in [GroqTranscriptionClient.defaultChatModel, GroqTranscriptionClient.fastChatModel] {
                let result = try await complete(
                    apiKey: key,
                    model: model,
                    user: userMessage(item),
                    maxTokens: maxTokens
                )
                modelRows[model] = result.dictionary
                totalCost += result.costUSD
                try await Task.sleep(nanoseconds: 400_000_000)
            }
            row["models"] = modelRows
            results.append(row)
            print(String(format: "done %@ cost_so_far_usd=%.4f", item.id, totalCost))
            if totalCost > 0.30 {
                throw ComparisonError("Stopping: estimated cost exceeded the 50 yen budget.")
            }
        }

        let out = URL(fileURLWithPath: "build/groq-formatter-compare.json")
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "total_cost_usd": totalCost,
            "cases": results
        ]
        try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: out)
        print(String(format: "wrote %@ total_cost_usd=%.4f", out.path, totalCost))
    }

    private static func listModels(apiKey: String) async throws -> Set<String> {
        var request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/models")!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw ComparisonError("Groq models request failed (\(code)).")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let rows = json?["data"] as? [[String: Any]] ?? []
        return Set(rows.compactMap { $0["id"] as? String })
    }

    private static func complete(apiKey: String, model: String, user: String, maxTokens: Int) async throws -> ModelResult {
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": DictationFormatter.systemPrompt],
                ["role": "user", "content": user]
            ],
            "max_tokens": maxTokens,
            "max_completion_tokens": maxTokens,
            "include_reasoning": false,
            "reasoning_effort": "low",
            "temperature": 0.2
        ]
        var request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 90
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let elapsed = Date().timeIntervalSince(started)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let detail = String(data: data, encoding: .utf8) ?? ""
            throw ComparisonError("HTTP \(code): \(detail.prefix(180))")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let choice = (json["choices"] as? [[String: Any]])?.first ?? [:]
        let message = choice["message"] as? [String: Any]
        var content = messageText(message)
        content = RewriteService.stripReasoning(content)
        let usage = json["usage"] as? [String: Any] ?? [:]
        let promptTokens = intValue(usage["prompt_tokens"])
        let completionTokens = intValue(usage["completion_tokens"])
        let details = usage["completion_tokens_details"] as? [String: Any]
        let reasoningTokens = intValue(usage["reasoning_tokens"] ?? details?["reasoning_tokens"])
        let price = prices[model] ?? (0, 0)
        let cost = Double(promptTokens) / 1_000_000 * price.0 + Double(completionTokens) / 1_000_000 * price.1
        let finish = choice["finish_reason"] as? String ?? ""
        let leaked = content.contains("<think>") || content.contains("思考過程")
        return ModelResult(
            status: code,
            elapsedSec: elapsed,
            finishReason: finish,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            reasoningTokens: reasoningTokens,
            costUSD: cost,
            output: content.trimmingCharacters(in: .whitespacesAndNewlines),
            reasoningLeaked: leaked,
            truncated: finish == "length"
        )
    }

    private static func messageText(_ message: [String: Any]?) -> String {
        if let text = message?["content"] as? String { return text }
        if let parts = message?["content"] as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        return ""
    }

    private static func intValue(_ value: Any?) -> Int {
        if let n = value as? Int { return n }
        if let n = value as? Double { return Int(n) }
        if let n = value as? NSNumber { return n.intValue }
        return 0
    }

    private static func userMessage(_ item: Case) -> String {
        var user = "音声認識結果:\n" + item.text
        if !item.dictionary.isEmpty {
            let lines = item.dictionary.map { entry -> String in
                var line = entry.spelling
                if !entry.reading.isEmpty { line += "（読み: \(entry.reading)）" }
                if !entry.aliases.isEmpty { line += "（別表記: \(entry.aliases.joined(separator: "、"))）" }
                return line
            }
            user += "\n\n関連する辞書（ヒント。発話にない語は使わない）:\n" + lines.joined(separator: "\n")
        }
        return user
    }

    private static let prices: [String: (Double, Double)] = [
        "openai/gpt-oss-120b": (0.33, 0.71),
        "openai/gpt-oss-20b": (0.17, 0.36)
    ]

    private struct ModelResult {
        var status: Int
        var elapsedSec: Double
        var finishReason: String
        var promptTokens: Int
        var completionTokens: Int
        var reasoningTokens: Int
        var costUSD: Double
        var output: String
        var reasoningLeaked: Bool
        var truncated: Bool

        var dictionary: [String: Any] {
            [
                "status": status,
                "elapsed_sec": (elapsedSec * 1000).rounded() / 1000,
                "finish_reason": finishReason,
                "prompt_tokens": promptTokens,
                "completion_tokens": completionTokens,
                "reasoning_tokens": reasoningTokens,
                "cost_usd": (costUSD * 1_000_000).rounded() / 1_000_000,
                "output": output,
                "reasoning_leaked": reasoningLeaked,
                "truncated": truncated
            ]
        }
    }

    private struct DictEntry {
        var spelling: String
        var reading: String
        var aliases: [String]
    }

    private struct Case {
        var id: String
        var title: String
        var dictionary: [DictEntry]
        var text: String
    }

    private static let cases: [Case] = [
        Case(id: "short_10s", title: "10秒程度の短文", dictionary: [],
             text: "えー今日の午後に会議室Bで短い打ち合わせをします"),
        Case(id: "email_30s", title: "30秒程度のメール文章", dictionary: [],
             text: "あの山田さんお疲れ様ですえーと来週の火曜日じゃなくて水曜日の午前10時から資料の確認をお願いできますか添付はまだなので今日の夕方までに送りますよろしくお願いします"),
        Case(id: "instruction_1m", title: "1分程度の業務指示", dictionary: [],
             text: "えーとまず受付で来客名簿を確認してくださいそのあと会議室Aのホワイトボードを消して椅子を六脚並べてください資料は十二部印刷して入口の机に置いてください開始は十四時ちょうどなので十三時五十分には準備を終えてください質問があればチャットではなく内線の二零四にかけてください"),
        Case(id: "thinking_4m", title: "3〜5分程度の思考整理", dictionary: [],
             text: "えー今回の試作ではまず入力の流れを安定させたいと思っていますあの最初に短く話して結果がすぐ出るかを見てそのあと少し長めの説明でも途中で止まらないかを確認したいですでですね優先したいのは正確さなんですけど速さも同じくらい大事で待たされると使う気が落ちるのでそこは外したくないですあと辞書に入れた言葉がちゃんと出るかも見たいですえーと画面の操作は単純にしておきたくて録音しているあいだは今録っていることが分かれば十分です履歴はあとから見返せればよくてずっと残す必要はないと思っています一方で辞書は消えない方がいいですそれから失敗したときに音声が消えるのは困るのでそこは先に守りたいですまとめるというか整理すると短い入力で安心できること長い入力で欠けないこと辞書が効くことこの三つを先に見たいです"),
        Case(id: "long_9m", title: "8〜10分程度の長文", dictionary: [],
             text: String(repeating: "えー本日は試作の音声入力について長めに整理しますあの最初に目的を言うと毎日のメモやメール下書きをキーボードより楽に残せるようにしたいということですでですね対象はまず自分のMacでそのあと少人数でも同じ使い方ができるかを見ますえーと認識はクラウドを標準にして端末の性能に左右されないようにします文章の整形も同じ契約の範囲で済ませたいですあの操作は録音開始と終了が分かればよくて長押しを続ける必要はない方がいいです録音中は画面の下に小さく状態が出ていれば十分です十秒くらいの短い返事から始めて三十秒くらいの連絡文一分くらいの作業指示三四分の考えの整理そして八分から十分くらいの長い説明まで同じ流れで扱えるかを見たいです言い直しがあったときは最後に言い直した内容を残して途中の言い間違いは消したいですえーと例えば木曜日じゃなくて金曜日という場合は金曜日だけを残します話題が途中で変わっても前の話を消したり勝手にまとめたりしないでほしいです固有名詞と数字と日時は特に大事で十四時三十分とか二零二六年十二月十九日とかはそのまま残してください日英が混ざる場合もAPIとかJSONとかはそのままです辞書に入れた言葉はヒントとして使いますが話していない言葉を足してはいけませんあの途中で沈黙があってもそこで文章を終わらせないでください長い入力では途中で切れたり後半が落ちたりしないことが一番大事です失敗したときは音声を残してあとからやり直せるようにします履歴は一日だけ残して辞書は別に保存しますえーと費用は認識の時間でほぼ決まるので整形の差は小さくても品質と速さを優先します最後にもう一度言うと短い入力で待たされないこと長い入力で欠けないこと言い直しと固有名詞が残ることこの三点を確認したいです", count: 3)),
        Case(id: "self_correct", title: "言い直しや訂正を含む文章", dictionary: [],
             text: "えー納期は木曜日あ違う金曜日の十七時です担当は佐藤さんじゃなくて鈴木さんにお願いします数量は三十じゃなくて十三です"),
        Case(id: "mixed_topics", title: "複数の話題が混在する文章", dictionary: [],
             text: "あの午前中は請求書の確認をしますでそのあと昼休みに傘を買いに行きますえーと午後は採用面接が二件あって一件目は十四時からです帰りに牛乳も買っておきます"),
        Case(id: "proper_nouns", title: "固有名詞・専門用語・日英混在", dictionary: [],
             text: "えーとLooped Whisperの設定でGroqのwhisper-large-v3-turboを使いますAPIのendpointはopenai互換でJSONを返します会議は渋谷のサクラ会議室で十二月十九日十五時からです"),
        Case(id: "dictionary_terms", title: "辞書登録語を含む文章", dictionary: [
            DictEntry(spelling: "青葉台ラボ", reading: "あおばだいらぼ", aliases: ["あおばだいラボ"]),
            DictEntry(spelling: "Nimbus Note", reading: "にんばすのーと", aliases: ["ニンバスノート"])
        ], text: "あのあおばだいらぼの件ですえーとニンバスノートに手順を書いておいてください担当は変わらず青葉台ラボのままです"),
        Case(id: "question_not_answered", title: "質問を含む発話は回答しない", dictionary: [],
             text: "えーと明日の天気はどうなりますかそれとこの設定を今すぐ変えてもらえますか")
    ]

    private static func runDiagnoseAndExit() -> Never {
        let semaphore = DispatchSemaphore(value: 0)
        var status: Int32 = 0
        Task.detached {
            do {
                try await diagnose()
            } catch {
                fputs("error: \(error.localizedDescription)\n", stderr)
                status = 1
            }
            semaphore.signal()
        }
        semaphore.wait()
        exit(status)
    }

    private static func runFormatAndExit() -> Never {
        let semaphore = DispatchSemaphore(value: 0)
        var status: Int32 = 0
        Task.detached {
            do {
                try await formatTranscript()
            } catch {
                fputs("error: \(error.localizedDescription)\n", stderr)
                status = 1
            }
            semaphore.signal()
        }
        semaphore.wait()
        exit(status)
    }

    private static func diagnose() async throws {
        let args = CommandLine.arguments
        guard let wavPath = argument(after: diagnoseFlag, in: args) else {
            throw ComparisonError("Missing WAV path after --diagnose-asr.")
        }
        guard let key = Keychain.get(account: GroqTranscriptionClient.keychainAccount), !key.isEmpty else {
            throw ComparisonError("Groq API key is not available in the app Keychain.")
        }

        let wavURL = URL(fileURLWithPath: wavPath)
        let wav = try Data(contentsOf: wavURL)
        let wavInfo = wavStats(wav)
        let usePrompt = args.contains("--prompt-vocab")
        let prompt = usePrompt ? vocabularyPrompt() : ""
        let outPath = argument(after: "--out", in: args)
            ?? "build/device-audio/investigation/diagnose-asr.json"

        let started = Date()
        let result = try await GroqTranscriptionClient.transcribeVerbose(
            wav: wav,
            apiKey: key,
            model: GroqTranscriptionClient.defaultModel,
            language: "ja",
            prompt: prompt,
            timeout: max(90, (wavInfo.duration ?? 30) + 30),
            verbose: true
        )
        let elapsed = Date().timeIntervalSince(started)
        let lastEnd = result.segments.last?.end ?? 0
        let covered = wavInfo.duration.map { lastEnd / max($0, 0.001) } ?? 0

        let payload: [String: Any] = [
            "wav_path": wavURL.path,
            "wav_bytes": wav.count,
            "wav_duration_sec": wavInfo.duration as Any,
            "wav_frames": wavInfo.frames as Any,
            "wav_sample_rate": wavInfo.sampleRate as Any,
            "request_bytes": result.requestBytes,
            "prompt_used": usePrompt,
            "prompt_chars": prompt.count,
            "elapsed_sec": elapsed,
            "api_duration_sec": result.duration as Any,
            "text_chars": result.text.count,
            "segment_count": result.segments.count,
            "first_segment_start": result.segments.first?.start as Any,
            "last_segment_end": lastEnd,
            "timeline_coverage": covered,
            "text": result.text,
            "segments": result.segments.map { segment -> [String: Any] in
                [
                    "start": segment.start,
                    "end": segment.end,
                    "chars": segment.text.count,
                    "text": segment.text,
                    "avg_logprob": segment.avgLogprob as Any,
                    "compression_ratio": segment.compressionRatio as Any,
                    "no_speech_prob": segment.noSpeechProb as Any
                ]
            }
        ]
        let out = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]).write(to: out)
        print("diagnose_ok wav_bytes=\(wav.count) wav_sec=\(String(format: "%.3f", wavInfo.duration ?? -1)) request_bytes=\(result.requestBytes) chars=\(result.text.count) segments=\(result.segments.count) last_end=\(String(format: "%.2f", lastEnd)) coverage=\(String(format: "%.3f", covered)) elapsed_sec=\(String(format: "%.3f", elapsed)) prompt=\(usePrompt)")
    }

    private static func formatTranscript() async throws {
        let args = CommandLine.arguments
        guard let textPath = argument(after: formatFlag, in: args) else {
            throw ComparisonError("Missing text path after --format-transcript.")
        }
        guard let key = Keychain.get(account: GroqTranscriptionClient.keychainAccount), !key.isEmpty else {
            throw ComparisonError("Groq API key is not available in the app Keychain.")
        }
        let raw = try String(contentsOf: URL(fileURLWithPath: textPath), encoding: .utf8)
        let related = vocabularyEntries()
        let started = Date()
        let outcome = await DictationFormatter.format(
            raw,
            related: related,
            config: RewriteService.Config(
                provider: .openaiCompatible(baseURL: GroqTranscriptionClient.chatBaseURL),
                model: GroqTranscriptionClient.defaultChatModel,
                apiKey: key,
                timeout: 60
            )
        )
        let elapsed = Date().timeIntervalSince(started)
        let outPath = argument(after: "--out", in: args)
            ?? "build/device-audio/investigation/format-check.json"
        let payload: [String: Any] = [
            "elapsed_sec": elapsed,
            "raw_chars": raw.count,
            "formatted_chars": outcome.text.count,
            "failure": outcome.failure as Any,
            "raw": raw,
            "formatted": outcome.text,
            "formatted_attempt": outcome.formattedAttempt as Any,
            "fallback_to_raw": outcome.failure != nil
        ]
        let out = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]).write(to: out)
        print("format_ok raw_chars=\(raw.count) formatted_chars=\(outcome.text.count) elapsed_sec=\(String(format: "%.3f", elapsed)) failure=\(outcome.failure ?? "none")")
    }

    private static func argument(after flag: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: flag), args.indices.contains(index + 1) else { return nil }
        let value = args[index + 1]
        return value.hasPrefix("--") ? nil : value
    }

    private static func vocabularyEntries() -> [VocabularyEntry] {
        let url = AppPaths.vocabularyFile
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([VocabularyEntry].self, from: data)) ?? []
    }

    private static func vocabularyPrompt() -> String {
        VocabularySelector.recognitionPrompt(from: vocabularyEntries(), includeReadings: false)
    }

    private static func wavStats(_ data: Data) -> (duration: Double?, frames: Int?, sampleRate: Int?) {
        guard data.count >= 44 else { return (nil, nil, nil) }
        let sampleRate = data.subdata(in: 24..<28).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        let bits = data.subdata(in: 34..<36).withUnsafeBytes { $0.load(as: UInt16.self).littleEndian }
        let channels = data.subdata(in: 22..<24).withUnsafeBytes { $0.load(as: UInt16.self).littleEndian }
        let dataBytes = Int(data.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian })
        let bytesPerFrame = Int(channels) * Int(bits) / 8
        guard sampleRate > 0, bytesPerFrame > 0 else { return (nil, nil, Int(sampleRate)) }
        let frames = dataBytes / bytesPerFrame
        return (Double(frames) / Double(sampleRate), frames, Int(sampleRate))
    }

    private struct ComparisonError: LocalizedError {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
