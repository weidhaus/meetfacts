import Foundation
import Synchronization

/// What happens to a finished session's audio.
///
/// Stored as `"audio_cleanup": { "mode": …, "days": … }` in the config; the
/// default is `.off` — audio stays until the session is deleted.
enum AudioCleanupMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case afterTranscription = "after_transcription"
    case afterDays = "after_days"

    var id: String { rawValue }

    /// The Settings picker's label.
    var label: String {
        switch self {
        case .off: return "Keep audio"
        case .afterTranscription: return "Delete right after transcription"
        case .afterDays: return "Delete after a number of days"
        }
    }
}

/// Deletes the audio of sessions whose transcript is written, when the
/// config says to.
///
/// Only the tracks — what meta.json names, otherwise the two `*.caf` files a
/// recording writes — and only beside a transcript that reads and holds
/// words (`hasWords`). Transcript,
/// summary, name and metadata stay: what goes is the part measured in
/// hundreds of megabytes per hour of meeting that has already become text.
/// A session with no transcript never loses its audio in any mode; the
/// recording is the only thing that can still be transcribed, and deleting
/// it would make the meeting unrecoverable rather than merely compressed.
/// Nor does one whose transcript has no words in it: an empty transcript is
/// a silent mic, a wrong model or a failed engine far more often than a
/// meeting where nobody spoke, and the audio is what a Retry needs.
///
/// Deletion is `removeItem`, not the Trash: the setting exists to save
/// space, and a Trash that still has to be emptied is not saving it. The
/// Settings copy says the deletion is permanent, and the session's own
/// transcribe.log records what went and how much it was.
enum AudioCleanup {
    static let defaultDays = 14
    static let daysRange = 1...365

    /// The session's audio files as they exist: what meta.json names, falling
    /// back to the two track names every recording writes.
    static func audioFiles(in dir: URL) -> [URL] {
        var names = ["mic.caf", "system.caf"]
        if let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
            let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let files = meta["files"] as? [String: String], !files.isEmpty
        {
            names = files.values.sorted()
        }
        // The rule `SessionMeta` reads tracks by: a name that leaves the
        // folder is refused, and with it the whole session — this deletes.
        guard names.allSatisfy({ !$0.isEmpty && !$0.contains("/") && $0 != "." && $0 != ".." }) else {
            return []
        }
        return names.map { dir.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Whether this session's audio may go now.
    ///
    /// Cheapest gate first: the mode, audio that is still there, — for
    /// `afterDays` — an age past the configured days — and only then the
    /// two expensive or unsafe ones: a transcript that reads and has words
    /// (`hasWords` — stricter than the queue's own `transcribed`), and
    /// neither the recording nor a transcription holding the folder. An age
    /// that cannot be worked out is not a reason to delete anything.
    static func eligible(
        dir: URL, mode: AudioCleanupMode, days: Int = AudioCleanup.defaultDays, now: Date = Date()
    ) -> Bool {
        guard mode != .off else { return false }
        guard !audioFiles(in: dir).isEmpty else { return false }
        if mode == .afterDays {
            guard let age = sessionAge(dir, now: now), age >= Double(days) * 86_400 else { return false }
        }
        guard hasWords(dir) else { return false }
        // A track that failed is still only audio.
        guard !FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(TranscriptionCoordinator.trackFailedMarker).path)
        else { return false }
        return !TranscriptionCoordinator.held(dir.appendingPathComponent(RecordingSession.liveMarker))
            && !TranscriptionCoordinator.held(
                dir.appendingPathComponent(TranscriptionCoordinator.transcribingMarker))
    }

    /// Whether the session's transcript reads and at least one segment says
    /// something. A transcript with no segments, or only blank ones, is not
    /// the audio "become text" — it is a reason to transcribe again.
    static func hasWords(_ dir: URL) -> Bool {
        guard let transcript = try? Transcript.read(from: dir, rewriting: false) else { return false }
        return transcript.segments.contains {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// How old the session is, in seconds: for an imported file, since it was
    /// imported (`MediaImport`), else meta.json's start, else the timestamp
    /// in the folder name, else nil. An interview recorded in 2019 and
    /// dropped in today is today's, or its audio went at the next sweep.
    static func sessionAge(_ dir: URL, now: Date = Date()) -> TimeInterval? {
        if let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
            let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let started = (meta[MediaImport.metaKey] as? [String: Any])?["at"] as? String ?? meta["started"] as? String,
            let date = ISO8601DateFormatter().date(from: started)
        {
            return now.timeIntervalSince(date)
        }
        guard let named = SessionStore.date(fromFolderName: dir.lastPathComponent) else { return nil }
        return now.timeIntervalSince(named)
    }

    /// Delete one session's audio, and say in its transcribe.log what went
    /// and how much it was. Never throws: a track that will not delete is
    /// logged and the session moves on. Returns the names that went.
    @discardableResult
    static func deleteAudio(in dir: URL) -> [String] {
        let files = audioFiles(in: dir)
        guard !files.isEmpty else { return [] }
        let bytes = files.reduce(0) { total, file in
            total + ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var gone: [String] = []
        for file in files {
            do {
                try FileManager.default.removeItem(at: file)
                gone.append(file.lastPathComponent)
            } catch {
                TranscriptionCoordinator.appendLog(
                    dir, "audio cleanup: could not delete \(file.lastPathComponent): \(error)")
            }
        }
        guard !gone.isEmpty else { return [] }
        let megabytes = String(format: "%.1f", Double(bytes) / 1_000_000)
        TranscriptionCoordinator.appendLog(
            dir, "audio deleted after transcript: \(gone.joined(separator: ", ")) — \(megabytes) MB freed")
        return gone
    }

    /// After one session's transcript is written: honour `afterTranscription`
    /// at once, and give `afterDays` its throttled sweep.
    ///
    /// The sweep runs off the queue — parsing old transcripts is not what
    /// the queue is for — and at most once `sweepEvery`: the app can run for
    /// weeks between launches, and aging audio should not wait for a
    /// relaunch, but neither should every transcription rescan the library.
    static func run(afterTranscriptionOf dir: URL, roots: [URL] = []) {
        let mode = Config.audioCleanupMode()
        // `eligible`, not a bare delete: the transcript gate is what makes
        // this safe to call from anywhere a session might have just finished,
        // and an untranscribable folder keeps its audio whatever the mode.
        if mode == .afterTranscription, eligible(dir: dir, mode: .afterTranscription) {
            deleteAudio(in: dir)
        }
        guard mode == .afterDays, !roots.isEmpty else { return }
        Task.detached(priority: .utility) { maybeSweep(roots: roots) }
    }

    /// The shortest gap between two sweeps.
    static let sweepEvery: TimeInterval = 6 * 3_600
    private static let lastSweep = Mutex<Date?>(nil)

    /// Sweep when `afterDays` is on and a sweep is due.
    static func maybeSweep(roots: [URL], now: Date = Date()) {
        guard Config.audioCleanupMode() == .afterDays, !roots.isEmpty else { return }
        let due = lastSweep.withLock { last in
            if let last, now.timeIntervalSince(last) < sweepEvery { return false }
            last = now
            return true
        }
        guard due else { return }
        let removed = sweep(roots: roots, now: now)
        guard !removed.isEmpty else { return }
        logError(Data((
            "audio cleanup: deleted the audio of \(removed.count) transcribed session(s) older "
                + "than \(Config.audioCleanupDays()) day(s)\n").utf8))
    }

    /// Every session under `roots` whose audio `afterDays` says to delete.
    /// Returns the folders it deleted audio from.
    @discardableResult
    static func sweep(roots: [URL], now: Date = Date(), days: Int? = nil) -> [URL] {
        let limit = days ?? Config.audioCleanupDays()
        var removed: [URL] = []
        for root in roots {
            for dir in SessionStore.folders(in: root)
            where eligible(dir: dir, mode: .afterDays, days: limit, now: now) {
                guard !deleteAudio(in: dir).isEmpty else { continue }
                removed.append(dir)
            }
        }
        return removed
    }
}