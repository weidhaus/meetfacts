import Foundation

/// Why the last summary attempt for a session failed, kept in the session
/// folder so the window can say so instead of promising a summary that is
/// not coming. Written by the coordinator, removed when a summary lands.
enum SummaryFailure {
    static let fileName = "summary-failed.txt"

    static func load(in dir: URL) -> String? {
        guard let text = try? String(
            contentsOf: dir.appendingPathComponent(fileName), encoding: .utf8)
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func save(_ reason: String, in dir: URL) {
        try? reason.write(
            to: dir.appendingPathComponent(fileName), atomically: true, encoding: .utf8)
    }

    static func clear(in dir: URL) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName))
    }
}
