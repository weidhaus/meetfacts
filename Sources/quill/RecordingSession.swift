import Foundation

/// One meeting recording: a timestamped folder holding two independent tracks
/// (mic = you, system = them) plus a meta.json written on clean stop. Tracks
/// are separate on purpose — whisper does better on clean single-source audio,
/// and two tracks give free two-party diarization.
final class RecordingSession {
    let dir: URL
    let startedAt = Date()

    private let mic = MicRecorder()
    /// What quill knows about the meeting, resolved when recording starts.
    private(set) var meeting: MeetingContext?
    private let system = SystemAudioRecorder()

    private static let folderFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Create the session folder under `root` (yyyy.MM.dd-HHmm, suffixed on
    /// collision) without starting capture yet.
    init(root: URL) throws {
        let base = Self.folderFormat.string(from: startedAt)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
        dir = candidate
    }

    /// Start both tracks. If the mic fails after the system tap started, the
    /// tap is torn down so we never run half a session silently.
    func start() throws {
        // Captured at start: a calendar event can end mid-recording, and the
        // attendee list at the moment you joined is the one that matters.
        meeting = MeetingDetector.currentContext()
        mic.preferredDeviceUID = Config.inputDeviceUID()
        system.scope = Config.systemAudioScope()
        try system.start(writingTo: dir.appendingPathComponent("system.caf"))
        do {
            try mic.start(writingTo: dir.appendingPathComponent("mic.caf"))
        } catch {
            system.stop()
            throw error
        }
    }

    /// Stop both tracks and write meta.json.
    func stop() {
        mic.stop()
        system.stop()

        let ended = Date()
        let iso = ISO8601DateFormatter()

        // The tracks don't start on the same buffer; record how far each
        // lags the earliest so transcript timestamps share one clock.
        let micStart = mic.firstBufferAt ?? startedAt
        let systemStart = system.firstBufferAt ?? startedAt
        let earliest = min(micStart, systemStart)

        let meta: [String: Any] = [
            "started": iso.string(from: startedAt),
            "ended": iso.string(from: ended),
            "duration_seconds": Int(ended.timeIntervalSince(startedAt)),
            "files": ["mic": "mic.caf", "system": "system.caf"],
            "start_offset_ms": [
                "mic": Int(micStart.timeIntervalSince(earliest) * 1000),
                "system": Int(systemStart.timeIntervalSince(earliest) * 1000),
            ],
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: meta,
            options: [.prettyPrinted, .sortedKeys]
        ) {
            try? data.write(to: dir.appendingPathComponent("meta.json"))
        }

        // Written separately from meta.json so a transcript is never blocked
        // by anything the calendar did or did not say.
        if let meeting, !meeting.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(meeting) {
                try? data.write(to: dir.appendingPathComponent("meeting.json"), options: .atomic)
            }
        }

        // Compress only after meta.json is on disk. That ordering matters: if
        // this step dies halfway, the session is already complete and
        // resumable, and the worst case is tracks that are larger than they
        // needed to be — never a session that cannot be transcribed.
        compressTracks()
    }

    /// Shrink the finished LPCM tracks to AAC. Best-effort: a track that fails
    /// to compress stays as LPCM, which is bigger but perfectly readable.
    private func compressTracks() {
        for name in ["mic.caf", "system.caf"] {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let before = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard Transcode.toAAC(url) else { continue }
            let after = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if before > 0, after > 0 {
                FileHandle.standardError.write(Data(
                    String(
                        format: "  compressed %@ %.1f MB → %.1f MB\n", name,
                        Double(before) / 1_000_000, Double(after) / 1_000_000).utf8))
            }
        }
    }
}
