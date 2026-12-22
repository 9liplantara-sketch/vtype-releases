import XCTest
@testable import Whisper

final class PrototypePipelineTests: XCTestCase {
    func testWAVRoundTripPreservesLength() {
        let samples: [Float] = (0..<1600).map { i in sin(Float(i) / 20) * 0.2 }
        let data = WAVEncoder.encode(samples: samples)
        XCTAssertGreaterThan(data.count, 44)
        let decoded = WAVDecoder.decodeFloat32(data)
        XCTAssertEqual(decoded?.count, samples.count)
        XCTAssertEqual(decoded?[10] ?? 0, samples[10], accuracy: 0.01)
    }

    func testTenMinuteWAVStaysUnderGroqFreeLimit() {
        let samples = [Float](repeating: 0.01, count: Int(AudioRecorder.targetSampleRate) * 600)
        let data = WAVEncoder.encode(samples: samples)
        XCTAssertLessThan(data.count, 25 * 1024 * 1024)
    }

    @MainActor
    func testLegacyVocabularyArrayStillLoads() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vocab-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(["Looped", "Kagiso"]).write(to: url)

        let store = VocabularyStore(fileURL: url)
        XCTAssertEqual(store.terms, ["Looped", "Kagiso"])
        store.add("音声入力", reading: "おんせいにゅうりょく")
        XCTAssertEqual(store.entries.count, 3)
        XCTAssertEqual(VocabularyStore(fileURL: url).entries.last?.reading, "おんせいにゅうりょく")
    }

    func testRecognitionPromptPrefersPriorityAndStaysInBudget() {
        var entries = (1...80).map { VocabularyEntry(spelling: "用語\($0)") }
        entries.append(VocabularyEntry(spelling: "最優先語", priority: true))
        let prompt = VocabularySelector.recognitionPrompt(from: entries, includeReadings: false)
        XCTAssertTrue(prompt.hasPrefix("最優先語"))
        XCTAssertLessThanOrEqual(VocabularySelector.estimatedTokens(prompt), VocabularySelector.recognitionTokenBudget)
        XCTAssertFalse(prompt.contains("用語80"))
    }

    func testRelatedEntriesMatchReadingAndAliasWithoutInventingTerms() {
        let entries = [
            VocabularyEntry(spelling: "Looped Whisper", reading: "るーぷどすいすぱー", aliases: ["ループド"]),
            VocabularyEntry(spelling: "無関係")
        ]
        let related = VocabularySelector.relatedEntries(in: "今日はループドの話です", entries: entries)
        XCTAssertEqual(related.map(\.spelling), ["Looped Whisper"])
    }

    func testHistoryKeepsEntriesOlderThanADayWithinTheRollingLimit() {
        let now = Date()
        let entries = [
            DictationHistory.Entry(date: now, text: "fresh"),
            DictationHistory.Entry(date: now.addingTimeInterval(-25 * 60 * 60), text: "yesterday")
        ]
        let pruned = DictationHistory.pruned(entries, now: now)
        XCTAssertEqual(pruned.map(\.text), ["fresh", "yesterday"])
    }

    @MainActor
    func testHistoryLoadKeepsOlderFixtureWithinTheRollingLimit() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        let entries = [
            DictationHistory.Entry(date: now, text: "fresh", rawText: "fresh raw", formattedText: "fresh"),
            DictationHistory.Entry(date: now.addingTimeInterval(-25 * 60 * 60), text: "yesterday", rawText: "yesterday raw")
        ]
        try JSONEncoder().encode(entries).write(to: url)
        let history = DictationHistory(fileURL: url)
        XCTAssertEqual(history.entries.map(\.text), ["fresh", "yesterday"])
        XCTAssertEqual(history.entries.first?.rawText, "fresh raw")
        XCTAssertEqual(history.entries.first?.formattedText, "fresh")
        let persisted = try JSONDecoder().decode([DictationHistory.Entry].self, from: Data(contentsOf: url))
        XCTAssertEqual(persisted.map(\.text), ["fresh", "yesterday"])
    }

    @MainActor
    func testHistoryRollsOffTheOldestEleventhEntry() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-roll-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let history = DictationHistory(fileURL: url)
        for index in 1...11 {
            history.add("item \(index)")
        }
        XCTAssertEqual(history.entries.count, 10)
        XCTAssertEqual(history.entries.first?.text, "item 11")
        XCTAssertEqual(history.entries.last?.text, "item 2")
        XCTAssertFalse(history.entries.contains(where: { $0.text == "item 1" }))
        XCTAssertEqual(DictationHistory(fileURL: url).entries.map(\.text), history.entries.map(\.text))
    }

    @MainActor
    func testRolledOffFailedEntryMovesToPendingStore() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-pending-\(UUID().uuidString).json")
        let pendingURL = url.deletingLastPathComponent().appendingPathComponent("history-pending-\(url.lastPathComponent)")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: pendingURL)
        }
        let pending = PendingDictationStore(fileURL: pendingURL)
        let history = DictationHistory(fileURL: url, pending: pending)
        history.upsert(DictationHistory.Entry(
            date: Date().addingTimeInterval(-20),
            text: "failed first",
            processingState: .failed,
            cloudSyncState: .localOnly
        ))
        for index in 2...11 {
            history.add("item \(index)")
        }
        XCTAssertEqual(history.entries.count, 10)
        XCTAssertFalse(history.entries.contains(where: { $0.text == "failed first" }))
        XCTAssertEqual(pending.entries.map(\.text), ["failed first"])
        XCTAssertEqual(PendingDictationStore(fileURL: pendingURL).entries.map(\.text), ["failed first"])
    }

    @MainActor
    func testCompletedUnsyncedEntryDoesNotAccumulateWhileCloudSyncIsUnavailable() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-nosync-\(UUID().uuidString).json")
        let pendingURL = url.deletingLastPathComponent().appendingPathComponent("history-pending-\(url.lastPathComponent)")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: pendingURL)
        }
        let pending = PendingDictationStore(fileURL: pendingURL)
        let history = DictationHistory(fileURL: url, pending: pending)
        history.upsert(DictationHistory.Entry(
            date: Date().addingTimeInterval(-20),
            text: "unsynced first",
            processingState: .pasteUnconfirmed,
            cloudSyncState: .pending
        ))
        for index in 2...11 {
            history.add("item \(index)")
        }
        if CloudHistoryMode.syncAvailable {
            XCTAssertEqual(pending.entries.map(\.text), ["unsynced first"])
        } else {
            XCTAssertTrue(pending.entries.isEmpty)
        }
        XCTAssertEqual(history.entries.count, 10)
    }

    @MainActor
    func testLocalOnlyCompletedHistoryDoesNotAccumulateAsUnsynced() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-local-\(UUID().uuidString).json")
        let pendingURL = url.deletingLastPathComponent().appendingPathComponent("history-pending-\(url.lastPathComponent)")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: pendingURL)
        }
        let pending = PendingDictationStore(fileURL: pendingURL)
        let history = DictationHistory(fileURL: url, pending: pending)
        for index in 1...12 {
            history.upsert(DictationHistory.Entry(
                date: Date().addingTimeInterval(Double(index)),
                text: "local \(index)",
                processingState: .pasteUnconfirmed,
                cloudSyncState: .localOnly
            ))
        }
        XCTAssertEqual(history.entries.count, 10)
        XCTAssertTrue(pending.entries.isEmpty)
    }

    @MainActor
    func testHistoryRestoresFromBackupWhenPrimaryFileIsCorrupt() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-bak-\(UUID().uuidString).json")
        let backup = url.appendingPathExtension("bak")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: backup)
        }
        let history = DictationHistory(fileURL: url)
        history.add("kept dictation")
        history.add("latest dictation")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        try Data("not-json".utf8).write(to: url)
        let restored = DictationHistory(fileURL: url)
        XCTAssertEqual(restored.entries.map(\.text), ["latest dictation", "kept dictation"])
        let rewritten = try JSONDecoder().decode([DictationHistory.Entry].self, from: Data(contentsOf: url))
        XCTAssertEqual(rewritten.map(\.text), ["latest dictation", "kept dictation"])
    }

    func testFormatterPromptKeepsCriticalDictationFacts() {
        let prompt = DictationFormatter.systemPrompt
        for phrase in ["金額", "日付", "人数", "数量", "固有名詞", "否定表現", "条件や例外", "言い直し", "複数の話題", "ではありません", "訂正された内容だけ", "回数を減らさない"] {
            XCTAssertTrue(prompt.contains(phrase), phrase)
        }
        XCTAssertTrue(prompt.contains("72%") == false)
    }

    func testHistoryKeepsRawAndFormattedSeparately() {
        let entry = DictationHistory.Entry(
            date: Date(),
            text: "開始は九時四十五分です。",
            rawText: "開始は九時十五分ではなく九時四十五分です。",
            formattedText: "開始は九時四十五分です。",
            formattingRejected: nil
        )
        XCTAssertEqual(entry.rawText, "開始は九時十五分ではなく九時四十五分です。")
        XCTAssertEqual(entry.formattedText, "開始は九時四十五分です。")
        XCTAssertTrue(entry.canReformat)
    }

    func testGroqFormattingUsesSharedChatEndpoint() {
        XCTAssertEqual(RewriteProvider.groq.defaultModel, "openai/gpt-oss-120b")
        XCTAssertTrue(GroqTranscriptionClient.isGroqBaseURL(GroqTranscriptionClient.chatBaseURL))
        XCTAssertEqual(RewriteService.stripReasoning("<think>plan</think>\n整えた本文"), "整えた本文")
    }

    func testGroqFormattingDefaultReplacesGeminiOnce() {
        let suite = "groq-format-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(RewriteProvider.gemini.rawValue, forKey: PrefKey.aiProvider)
        defaults.set(GeminiClient.defaultModel, forKey: PrefKey.aiModel)

        DefaultPref.migrateGroqFormattingDefault(defaults)
        XCTAssertEqual(defaults.string(forKey: PrefKey.aiProvider), RewriteProvider.groq.rawValue)
        XCTAssertEqual(defaults.string(forKey: PrefKey.aiModel), GroqTranscriptionClient.defaultChatModel)

        defaults.set(RewriteProvider.gemini.rawValue, forKey: PrefKey.aiProvider)
        DefaultPref.migrateGroqFormattingDefault(defaults)
        XCTAssertEqual(defaults.string(forKey: PrefKey.aiProvider), RewriteProvider.gemini.rawValue)
    }

    func testFnToggleDefaultReplacesHoldOnce() {
        let suite = "fn-toggle-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(FnMode.holdPTT.rawValue, forKey: PrefKey.fnMode)

        DefaultPref.migrateFnToggleDefault(defaults)
        XCTAssertEqual(defaults.string(forKey: PrefKey.fnMode), FnMode.pressToggle.rawValue)

        defaults.set(FnMode.holdPTT.rawValue, forKey: PrefKey.fnMode)
        DefaultPref.migrateFnToggleDefault(defaults)
        XCTAssertEqual(defaults.string(forKey: PrefKey.fnMode), FnMode.holdPTT.rawValue)
    }

    func testArchiveKeepsAudioUntilDeleted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = RecordingArchive(directory: dir)
        let session = archive.begin(targetAppName: "Notes", targetBundleID: "com.apple.Notes")
        archive.flush(samples: [Float](repeating: 0.1, count: 1600))
        XCTAssertEqual(archive.pendingSessions().count, 1)
        archive.delete(session)
        XCTAssertTrue(archive.pendingSessions().isEmpty)
    }

    func testSheetsCellsStayLiteralText() {
        XCTAssertEqual(SheetsSafeText.cell("ふつうの文"), "ふつうの文")
        XCTAssertEqual(SheetsSafeText.cell("=1+1"), "'=1+1")
        XCTAssertEqual(SheetsSafeText.cell("+cmd"), "'+cmd")
        XCTAssertEqual(SheetsSafeText.cell("-メモ"), "'-メモ")
        XCTAssertEqual(SheetsSafeText.cell("@user"), "'@user")
    }
}
