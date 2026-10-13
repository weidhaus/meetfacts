import Foundation

/// One meeting recording: a timestamped folder holding two independent tracks
/// (mic = you, system = them) plus a meta.json written on clean stop. Tracks
/// are separate on purpose — whisper does better on clean single-source audio,
/// and two tracks give free two-party diarization.
/// Handed to a background task to start, then back to the main actor once it
/// has. Only one of the two ever holds it: the starting task owns it until it
/// returns, and `AppController.starting` stops a second start being attempted
/// in the meantime.
final class RecordingSession: @unchecked Sendable {
    let dir: URL
    let startedAt = Date()

    private let mic = MicRecorder()
    /// What meetfacts knows about the meeting, resolved when recording starts.
    private(set) var meeting: MeetingContext?
    private let system = SystemAudioRecorder()

    /// What the menu's Sound Check reads while this session records.
    var micLevel: Float { mic.level.value }
    var systemLevel: Float { system.level.value }
    /// False while the microphone has delivered nothing but digital zeros.
    var micHeardSignal: Bool { mic.level.heardSignal }
    var micName: String {
        mic.activeDevice?.name ?? AudioDevices.defaultInput()?.name ?? "system default"
    }

    private static let folderFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Create the session folder under `root` (yyyy.MM.dd-HHmm, suffixed on
    /// collision) holding the consent record, if any, without starting capture yet.
    init(root: URL, consent: Consent.Record?) throws {
        let base = Self.folderFormat.string(from: startedAt)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        // Owner-only: the audio, transcript and summary inside are a meeting,
        // and the default umask would let every other account on this Mac
        // read them. Also applies to a recordings root created here.
        try FileManager.default.createDirectory(
            at: candidate, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        dir = candidate
        // When there is a record: written before any audio, and fatal if the write fails.
        if let consent {
            try JSONSerialization.data(withJSONObject: consent.json, options: [.prettyPrinted, .sortedKeys])
                .write(to: dir.appendingPathComponent(Consent.fileName), options: .atomic)
        }
    }

    /// Start both tracks. If the mic fails after the system tap started, the
    /// tap is torn down so we never run half a session silently.
    func start() throws {
        // Timed because "press record" has to feel instant and did not: every
        // line here is synchronous on the main thread, and without numbers the
        // blame lands on whichever one is easiest to suspect.
        let began = Date()
        var marks: [(String, TimeInterval)] = []
        func mark(_ what: String) {
            marks.append((what, Date().timeIntervalSince(began)))
        }

        // Captured at start: a calendar event can end mid-recording, and the
        // attendee list at the moment you joined is the one that matters.
        meeting = MeetingDetector.currentContext()
        mark("meeting")
        mic.preferredDeviceUID = Config.inputDeviceUID()
        system.scope = Config.systemAudioScope()
        mark("config")
        // Microphone first, then the system tap — the order is the whole
        // difference between instant and unusable.
        //
        // Opening an input device while a process tap is already running makes
        // CoreAudio take tens of seconds: measured 35.5s with the tap first
        // against 144ms with the mic first, on the same machine, same devices,
        // seconds apart. It stalls the audio stack system-wide while it
        // happens, so the whole Mac appears to freeze. Reversed, the same two
        // operations cost 171ms together.
        try mic.start(writingTo: dir.appendingPathComponent("mic.caf"))
        mark("mic")
        do {
            try system.start(writingTo: dir.appendingPathComponent("system.caf"))
        } catch {
            mic.stop()
            throw error
        }
        mark("system tap")

        var last: TimeInterval = 0
        let breakdown = marks.map { name, at -> String in
            defer { last = at }
            return String(format: "%@ %.0fms", name, (at - last) * 1000)
        }.joined(separator: " · ")
        FileHandle.standardError.write(Data(
            String(format: "start took %.0fms — %@\n", (marks.last?.1 ?? 0) * 1000, breakdown)
                .utf8))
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

        var meta: [String: Any] = [
            "started": iso.string(from: startedAt),
            "ended": iso.string(from: ended),
            "duration_seconds": Int(ended.timeIntervalSince(startedAt)),
            "files": ["mic": "mic.caf", "system": "system.caf"],
            "start_offset_ms": [
                "mic": Int(micStart.timeIntervalSince(earliest) * 1000),
                "system": Int(systemStart.timeIntervalSince(earliest) * 1000),
            ],
        ]
        meta["consent"] = Consent.stored(in: dir)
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
