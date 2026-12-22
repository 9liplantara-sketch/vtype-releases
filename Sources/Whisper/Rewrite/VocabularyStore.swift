import Foundation
import AppKit
import Combine

/// One personal dictionary entry. Explicitly registered terms are kept
/// permanently, separate from the 24-hour dictation history.
struct VocabularyEntry: Codable, Equatable, Identifiable {
    var id: UUID
    /// The spelling that should appear in the transcript. Required.
    var spelling: String
    /// Optional reading, used as a hint. Never force-replaced.
    var reading: String
    /// Alternate spellings the recognizer often produces.
    var aliases: [String]
    /// When true, this term is preferred for the recognition prompt.
    var priority: Bool
    var lastUsedAt: Date?
    var useCount: Int

    init(
        id: UUID = UUID(),
        spelling: String,
        reading: String = "",
        aliases: [String] = [],
        priority: Bool = false,
        lastUsedAt: Date? = nil,
        useCount: Int = 0
    ) {
        self.id = id
        self.spelling = spelling
        self.reading = reading
        self.aliases = aliases
        self.priority = priority
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
    }
}

/// User-managed vocabulary, persisted at `vocabulary.json`.
///
/// Older installs stored a plain string array. Those files still load, and
/// are rewritten in the richer format the next time the user edits them.
@MainActor
final class VocabularyStore: ObservableObject {
    @Published private(set) var entries: [VocabularyEntry] = []

    let fileURL: URL

    init(fileURL: URL = AppPaths.vocabularyFile) {
        self.fileURL = fileURL
        migrateLegacyIfNeeded()
        load()
    }

    /// Spellings only, in list order. Kept so older call sites stay valid.
    var terms: [String] { entries.map(\.spelling) }

    @discardableResult
    func add(_ spelling: String, reading: String = "", aliases: [String] = [], priority: Bool = false) -> VocabularyEntry? {
        let spelling = spelling.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spelling.isEmpty else { return nil }
        if let existing = entries.first(where: { $0.spelling.caseInsensitiveCompare(spelling) == .orderedSame }) {
            return existing
        }
        let entry = VocabularyEntry(
            spelling: spelling,
            reading: reading.trimmingCharacters(in: .whitespacesAndNewlines),
            aliases: Self.cleanAliases(aliases),
            priority: priority
        )
        entries.append(entry)
        save()
        return entry
    }

    func update(_ entry: VocabularyEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var next = entry
        next.spelling = next.spelling.trimmingCharacters(in: .whitespacesAndNewlines)
        next.reading = next.reading.trimmingCharacters(in: .whitespacesAndNewlines)
        next.aliases = Self.cleanAliases(next.aliases)
        guard !next.spelling.isEmpty else { return }
        entries[index] = next
        save()
    }

    func remove(_ entry: VocabularyEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func remove(_ term: String) {
        entries.removeAll { $0.spelling == term }
        save()
    }

    func setPriority(_ entry: VocabularyEntry, _ priority: Bool) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].priority = priority
        save()
    }

    func noteUsed(_ spellings: [String], at date: Date = Date()) {
        var changed = false
        for spelling in spellings {
            guard let index = entries.firstIndex(where: { $0.spelling.caseInsensitiveCompare(spelling) == .orderedSame }) else { continue }
            entries[index].useCount += 1
            entries[index].lastUsedAt = date
            changed = true
        }
        if changed { save() }
    }

    func reload() { load() }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    func filtered(query: String) -> [VocabularyEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter { entry in
            entry.spelling.localizedCaseInsensitiveContains(query)
                || entry.reading.localizedCaseInsensitiveContains(query)
                || entry.aliases.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    // MARK: - persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let rich = try? decoder.decode([VocabularyEntry].self, from: data) {
            entries = rich
            return
        }
        if let strings = try? JSONDecoder().decode([String].self, from: data) {
            entries = strings.map { VocabularyEntry(spelling: $0) }
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func migrateLegacyIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: fileURL.path) else { return }
        let legacy = AppPaths.legacySupport.appendingPathComponent("vocabulary.json")
        guard fm.fileExists(atPath: legacy.path) else { return }
        try? fm.copyItem(at: legacy, to: fileURL)
    }

    private static func cleanAliases(_ aliases: [String]) -> [String] {
        var seen = Set<String>()
        return aliases.compactMap { raw in
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return nil }
            let key = term.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return term
        }
    }
}

/// Builds the short recognition prompt and the related-term list for cleanup.
/// The full dictionary stays on disk; only a bounded slice is sent.
enum VocabularySelector {
    /// Whisper's previous-text slot is 224 tokens. Stay under it.
    static let recognitionTokenBudget = 200

    static func recognitionPrompt(from entries: [VocabularyEntry], includeReadings: Bool) -> String {
        let ranked = entries.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority && !rhs.priority }
            let leftUse = lhs.lastUsedAt ?? .distantPast
            let rightUse = rhs.lastUsedAt ?? .distantPast
            if leftUse != rightUse { return leftUse > rightUse }
            if lhs.useCount != rhs.useCount { return lhs.useCount > rhs.useCount }
            return false
        }
        var pieces: [String] = []
        var tokens = 0
        for entry in ranked {
            var fragment = entry.spelling
            if includeReadings {
                var extras: [String] = []
                if !entry.reading.isEmpty { extras.append(entry.reading) }
                extras.append(contentsOf: entry.aliases)
                if !extras.isEmpty { fragment += "（" + extras.joined(separator: "、") + "）" }
            }
            let cost = estimatedTokens(fragment) + (pieces.isEmpty ? 0 : 1)
            guard tokens + cost <= recognitionTokenBudget else { continue }
            pieces.append(fragment)
            tokens += cost
        }
        return pieces.joined(separator: "、")
    }

    /// Dictionary rows that look related to an already-recognized transcript.
    /// Matching is local and cheap: exact text, readings, aliases, then a
    /// short edit-distance check. No extra model call.
    static func relatedEntries(in transcript: String, entries: [VocabularyEntry], limit: Int = 40) -> [VocabularyEntry] {
        let haystack = transcript.lowercased()
        var matched: [VocabularyEntry] = []
        for entry in entries {
            let needles = [entry.spelling, entry.reading] + entry.aliases
            let hit = needles.contains { needle in
                let trimmed = needle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count >= 2 else { return false }
                if haystack.contains(trimmed.lowercased()) { return true }
                return fuzzyHit(trimmed.lowercased(), in: haystack)
            }
            if hit { matched.append(entry) }
            if matched.count >= limit { break }
        }
        return matched
    }

    /// Conservative token estimate for the multilingual Whisper tokenizer.
    /// CJK characters are counted as one token each; Latin runs as about four
    /// characters per token.
    static func estimatedTokens(_ text: String) -> Int {
        var tokens = 0
        var latinRun = 0
        func flushLatin() {
            if latinRun > 0 {
                tokens += max(1, (latinRun + 3) / 4)
                latinRun = 0
            }
        }
        for scalar in text.unicodeScalars {
            if scalar.value < 128, CharacterSet.alphanumerics.contains(scalar) {
                latinRun += 1
            } else {
                flushLatin()
                if !CharacterSet.whitespacesAndNewlines.contains(scalar) { tokens += 1 }
            }
        }
        flushLatin()
        return max(1, tokens)
    }

    private static func fuzzyHit(_ needle: String, in haystack: String) -> Bool {
        guard needle.count >= 4, needle.count <= 24 else { return false }
        let window = needle.count
        let chars = Array(haystack)
        guard chars.count >= window else { return false }
        var index = 0
        while index + window <= chars.count {
            let slice = String(chars[index..<(index + window)])
            if editDistance(needle, slice) <= 1 { return true }
            index += max(1, window / 2)
        }
        return false
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}

/// The recognition prompt built from the vocabulary list.
enum VocabularyPrompt {
    /// Character fallback used by the local Whisper path when a tokenizer is
    /// not yet available. Token-aware selection lives in `VocabularySelector`.
    static let characterLimit = 500

    static func build(_ terms: [String], limit: Int = characterLimit) -> String {
        var prompt = ""
        for term in terms.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !term.isEmpty {
            let next = prompt.isEmpty ? term : prompt + ", " + term
            guard next.count <= limit else { break }
            prompt = next
        }
        return prompt
    }
}
