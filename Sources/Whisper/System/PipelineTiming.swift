import Foundation

/// Durations for one dictation, from stop to paste. Numbers only: no transcript text.
struct PipelineTiming: Codable {
    var recordedSeconds: Double = 0
    var sampleCount: Int = 0
    var wavBytes: Int = 0
    var finalizeSeconds: Double = 0
    var uploadSeconds: Double = 0
    var recognizeSeconds: Double = 0
    var uploadAndRecognizeSeconds: Double = 0
    var formatSeconds: Double = 0
    var historySeconds: Double = 0
    var pasteSeconds: Double = 0
    var totalSeconds: Double = 0

    static var fileURL: URL {
        AppPaths.support.appendingPathComponent("last-pipeline-timing.json")
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
    }
}
