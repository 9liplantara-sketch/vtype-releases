import Foundation

/// Spreadsheet cells must stay literal text. A leading formula marker is
/// escaped so Sheets stores the dictated sentence instead of executing it.
enum SheetsSafeText {
    static func cell(_ value: String) -> String {
        let trimmed = value.replacingOccurrences(of: "\u{0000}", with: "")
        guard let first = trimmed.first else { return trimmed }
        if first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" {
            return "'" + trimmed
        }
        return trimmed
    }

    static func row(for entry: DictationHistory.Entry) -> [String] {
        let stamp = ISO8601DateFormatter().string(from: entry.date)
        let duration = entry.duration.map { String(format: "%.1f", $0) } ?? ""
        return [
            entry.id.uuidString,
            stamp,
            cell(entry.rawText ?? ""),
            cell(entry.formattedText ?? ""),
            cell(entry.text),
            duration,
            entry.processingState?.rawValue ?? "",
        ]
    }
}
