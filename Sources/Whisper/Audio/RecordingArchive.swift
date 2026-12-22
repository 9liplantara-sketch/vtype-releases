import Foundation

/// Writes the current dictation to disk while it is being recorded, so a crash,
/// a timeout, or a 10-minute take cannot lose the audio. Successful processing
/// deletes the file. Leftovers stay until the user recovers or deletes them.
final class RecordingArchive {
    struct Session: Equatable {
        var id: UUID
        var wavURL: URL
        var startedAt: Date
        var targetAppName: String?
        var targetBundleID: String?
    }

    private let directory: URL
    private let lock = NSLock()
    private var current: Session?

    init(directory: URL = AppPaths.recordingsDirectory) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var currentSession: Session? {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    @discardableResult
    func begin(targetAppName: String?, targetBundleID: String?) -> Session {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        let session = Session(
            id: id,
            wavURL: directory.appendingPathComponent("\(id.uuidString).wav"),
            startedAt: Date(),
            targetAppName: targetAppName,
            targetBundleID: targetBundleID
        )
        current = session
        writeManifest(session)
        return session
    }

    func flush(samples: [Float]) {
        lock.lock()
        let session = current
        lock.unlock()
        guard let session, !samples.isEmpty else { return }
        let data = WAVEncoder.encode(samples: samples)
        try? data.write(to: session.wavURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: session.wavURL.path)
    }

    func finish(samples: [Float]) -> Session? {
        flush(samples: samples)
        lock.lock(); defer { lock.unlock() }
        let session = current
        current = nil
        return session
    }

    func discardCurrent() {
        lock.lock()
        let session = current
        current = nil
        lock.unlock()
        if let session { delete(session) }
    }

    func delete(_ session: Session) {
        try? FileManager.default.removeItem(at: session.wavURL)
        try? FileManager.default.removeItem(at: manifestURL(for: session.id))
    }

    func delete(id: UUID) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id.uuidString).wav"))
        try? FileManager.default.removeItem(at: manifestURL(for: id))
    }

    /// Sessions left behind by a crash or a failed transcription.
    func pendingSessions() -> [Session] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> Session? in
            guard url.pathExtension == "json" else { return nil }
            return loadManifest(url)
        }
        .filter { FileManager.default.fileExists(atPath: $0.wavURL.path) }
        .sorted { $0.startedAt > $1.startedAt }
    }

    /// Unrecovered recordings are kept. Age and count only raise a warning.
    func stalePendingCount(now: Date = Date(), maxAge: TimeInterval = 7 * 24 * 60 * 60) -> Int {
        pendingSessions().filter { now.timeIntervalSince($0.startedAt) > maxAge }.count
    }

    func pendingNeedsAttention(now: Date = Date()) -> Bool {
        let pending = pendingSessions()
        return pending.count >= 20 || stalePendingCount(now: now) > 0
    }

    func pendingByteCount() -> Int64 {
        pendingSessions().reduce(into: Int64(0)) { total, session in
            let wav = (try? FileManager.default.attributesOfItem(atPath: session.wavURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let manifest = (try? FileManager.default.attributesOfItem(atPath: manifestURL(for: session.id).path)[.size] as? NSNumber)?.int64Value ?? 0
            total += wav + manifest
        }
    }

    func pruneExpired(now: Date = Date(), maxAge: TimeInterval = 7 * 24 * 60 * 60) {
        // Kept for launch and wake call sites. Unrecovered audio is not deleted
        // without the user asking.
        _ = (now, maxAge)
    }

    func session(id: UUID) -> Session? {
        pendingSessions().first { $0.id == id }
    }

    func loadWAV(session: Session) -> [Float]? {
        guard let data = try? Data(contentsOf: session.wavURL) else { return nil }
        return WAVDecoder.decodeFloat32(data)
    }

    // MARK: - manifests

    private func manifestURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private func writeManifest(_ session: Session) {
        let payload: [String: Any] = [
            "id": session.id.uuidString,
            "startedAt": ISO8601DateFormatter().string(from: session.startedAt),
            "targetAppName": session.targetAppName as Any,
            "targetBundleID": session.targetBundleID as Any
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) else { return }
        try? data.write(to: manifestURL(for: session.id), options: .atomic)
    }

    private func loadManifest(_ url: URL) -> Session? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idString = json["id"] as? String,
              let id = UUID(uuidString: idString) else { return nil }
        let started = (json["startedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        return Session(
            id: id,
            wavURL: directory.appendingPathComponent("\(id.uuidString).wav"),
            startedAt: started,
            targetAppName: json["targetAppName"] as? String,
            targetBundleID: json["targetBundleID"] as? String
        )
    }
}

/// Reads back the 16-bit WAV files `WAVEncoder` writes.
enum WAVDecoder {
    static func decodeFloat32(_ data: Data) -> [Float]? {
        guard data.count > 44 else { return nil }
        let pcm = data.subdata(in: 44..<data.count)
        let count = pcm.count / 2
        var samples = [Float](repeating: 0, count: count)
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                samples[i] = Float(Int16(littleEndian: src[i])) / Float(Int16.max)
            }
        }
        return samples
    }
}
