import Foundation
import AppKit

/// A log of what was dictated, kept on this Mac: to get back a transcript that
/// went to the wrong place, to look over what was said, and to correct what
/// the transcriber got wrong. Text only: no audio is ever stored here.
@MainActor
final class DictationHistory: ObservableObject {
    enum ProcessingState: String, Codable {
        case recognized
        case formatted
        case delivered
        case pasteUnconfirmed
        case failed
    }

    enum CloudSyncState: String, Codable {
        case localOnly
        case pending
        case synced
        case failed
        case statsOnly
    }

    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        var date: Date
        /// The text as it stands: the delivered text, or the user's correction.
        var text: String
        /// What the transcriber produced, once the user has corrected it.
        var original: String?
        /// Speech-to-text output before formatting.
        var rawText: String?
        /// Model-formatted text. Kept even when the delivered text fell back to the raw transcript.
        var formattedText: String?
        /// True when formatting ran but the delivered text is the raw transcript.
        var formattingRejected: Bool?
        var duration: TimeInterval?
        var processingSeconds: TimeInterval?
        var targetAppName: String?
        var targetBundleID: String?
        /// Audio kept only when processing did not finish.
        var audioFile: String?
        var processingState: ProcessingState?
        var cloudSyncState: CloudSyncState?

        var isCorrected: Bool { original != nil }
        var canReformat: Bool { !(rawText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var isRestoreWaiting: Bool { processingState == .failed }
        var hasRecognizedText: Bool {
            let value = (rawText ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
            return !value.isEmpty && value != DictationHistory.restoreWaitingText
        }
        var needsCloudSync: Bool {
            cloudSyncState == .pending || cloudSyncState == .failed
        }
        /// Failed or unfinished work stays recoverable. Completed local-only
        /// items simply roll off after the newest 10.
        var shouldKeepOutsideRollingHistory: Bool {
            if processingState == .failed || processingState == .recognized || processingState == .formatted {
                return true
            }
            return CloudHistoryMode.syncAvailable && needsCloudSync
        }
    }

    /// Keep the newest 10 completed dictations. Older completed items roll off.
    nonisolated static let limit = 10
    nonisolated static let restoreWaitingText = "復元待ち"

    @Published private(set) var entries: [Entry] = []   // newest first

    let fileURL: URL
    private let backupURL: URL
    private let pending: PendingDictationStore

    init(fileURL: URL = AppPaths.historyFile, pending: PendingDictationStore? = nil) {
        self.fileURL = fileURL
        self.backupURL = fileURL.appendingPathExtension("bak")
        self.pending = pending ?? PendingDictationStore(
            fileURL: fileURL.deletingLastPathComponent().appendingPathComponent("history-pending.json")
        )
        load()
    }

    var latest: String? { latestSuccessful?.text }
    var latestEntry: Entry? { entries.first }
    var latestSuccessful: Entry? {
        entries.first { $0.hasRecognizedText && !$0.isRestoreWaiting }
            ?? pending.entries.first { $0.hasRecognizedText && !$0.isRestoreWaiting }
    }
    var latestFailed: Entry? {
        if let first = entries.first, first.isRestoreWaiting { return first }
        return pending.entries.first { $0.isRestoreWaiting }
    }

    func add(_ text: String, at date: Date = Date()) {
        add(Entry(date: date, text: text))
    }

    func add(_ entry: Entry) {
        upsert(entry)
    }

    /// Inserts or replaces an entry, then keeps only the newest 10.
    /// Items that still need recovery or cloud sync move to the pending store
    /// instead of being dropped.
    func upsert(_ entry: Entry) {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let restoreWaiting = entry.processingState == .failed
        guard !trimmed.isEmpty || restoreWaiting else { return }
        var stored = entry
        stored.text = trimmed.isEmpty ? Self.restoreWaitingText : trimmed
        if stored.processingState == nil { stored.processingState = .delivered }
        if stored.cloudSyncState == nil { stored.cloudSyncState = .localOnly }
        var next = entries.filter { $0.id != stored.id }
        next.insert(stored, at: 0)
        let kept = Self.pruned(next)
        let rolledOff = next.filter { candidate in !kept.contains(where: { $0.id == candidate.id }) }
        for item in rolledOff where item.shouldKeepOutsideRollingHistory {
            pending.keep(item)
        }
        entries = kept
        save()
    }

    /// Rolling history no longer expires by clock time. Kept so launch and
    /// wake can still rewrite a trimmed file after an older build.
    func purgeExpired(now: Date = Date()) {
        let kept = Self.pruned(entries)
        guard kept != entries else { return }
        entries = kept
        save()
    }

    /// Replaces an entry's text with the user's correction, remembering what
    /// the transcriber had written. Returns that original, or nil if nothing
    /// changed.
    @discardableResult
    func correct(_ id: UUID, to text: String) -> String? {
        let corrected = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !corrected.isEmpty, let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].text != corrected else { return nil }
        let original = entries[index].original ?? entries[index].text
        entries[index].text = corrected
        // Correcting back to what was transcribed is no correction at all.
        entries[index].original = corrected == original ? nil : original
        save()
        return original
    }

    func update(_ entry: Entry) {
        upsert(entry)
    }

    func delete(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    func clear() {
        entries = []
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: backupURL)
    }

    /// Newest first, and no more than the rolling limit. Age is ignored so a
    /// restart still shows the latest 10.
    nonisolated static func pruned(_ entries: [Entry], now: Date = Date()) -> [Entry] {
        Array(entries.sorted { $0.date > $1.date }.prefix(limit))
    }

    private func load() {
        let primary = decode(fileURL)
        let stored = primary ?? decode(backupURL)
        guard let stored else { return }
        let kept = Self.pruned(stored)
        entries = kept
        if primary == nil || kept != stored { save() }
    }

    private func decode(_ url: URL) -> [Entry]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let stored = try? JSONDecoder().decode([Entry].self, from: data) {
            return stored
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([Entry].self, from: data)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
        }
        do {
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
        } catch {
            if let backup = try? Data(contentsOf: backupURL) {
                try? backup.write(to: fileURL, options: [.atomic])
            }
        }
    }
}

/// Holds unfinished, failed, or unsynced dictations apart from the rolling 10.
/// These items are not deleted silently.
@MainActor
final class PendingDictationStore: ObservableObject {
    @Published private(set) var entries: [DictationHistory.Entry] = []

    let fileURL: URL
    private let backupURL: URL
    nonisolated static let warnAfter: TimeInterval = 7 * 24 * 60 * 60
    nonisolated static let warnCount = 50

    init(fileURL: URL = AppPaths.pendingHistoryFile) {
        self.fileURL = fileURL
        self.backupURL = fileURL.appendingPathExtension("bak")
        load()
    }

    func keep(_ entry: DictationHistory.Entry) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        save()
    }

    /// Drops completed local-only leftovers that were parked as unsynced
    /// before cloud history existed. Failed or unfinished items stay.
    func dropCompletedLocalOnlyLeftovers() {
        let kept = entries.filter(\.shouldKeepOutsideRollingHistory)
        guard kept != entries else { return }
        entries = kept
        save()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    var needsAttention: Bool {
        if entries.count >= Self.warnCount { return true }
        let now = Date()
        return entries.contains { now.timeIntervalSince($0.date) >= Self.warnAfter }
    }

    private func load() {
        let primary = decode(fileURL)
        let stored = primary ?? decode(backupURL)
        guard let stored else { return }
        entries = stored.sorted { $0.date > $1.date }
        if primary == nil { save() }
    }

    private func decode(_ url: URL) -> [DictationHistory.Entry]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let stored = try? JSONDecoder().decode([DictationHistory.Entry].self, from: data) {
            return stored
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([DictationHistory.Entry].self, from: data)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
        }
        do {
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
        } catch {
            if let backup = try? Data(contentsOf: backupURL) {
                try? backup.write(to: fileURL, options: [.atomic])
            }
        }
    }
}
