import AVFoundation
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
    /// Each track's newest audio for the live transcript; empty when there
    /// is none (`LiveTranscript.wanted`), decided when the session is made.
    let liveTails: [LiveTrack: LiveAudioTail]

    /// What the menu's Sound Check reads while this session records.
    var micLevel: Float { mic.level.value }
    var systemLevel: Float { system.level.value }
    /// False while the microphone has delivered nothing but digital zeros.
    var micHeardSignal: Bool { mic.level.heardSignal }
    /// Seconds the microphone has carried sound, not just signal (`AudioLevel.soundSeconds`).
    var micSoundSeconds: TimeInterval { mic.level.soundSeconds }
    var systemHeardSignal: Bool { system.level.heardSignal }
    /// Which apps' audio this recording takes, fixed when it started.
    var systemScope: SystemAudioRecorder.Scope { system.scope }
    /// Uptime at record start, the reference for "silent since".
    let startedUptime = MicRecorder.uptime
    /// The continuous clock at record start, the reference for its length.
    let startedClock = MicRecorder.continuous
    /// Since when both tracks capture: the start, then each resume. A pause
    /// is never silence (`keepAlive`).
    private var capturingSince = MicRecorder.uptime

    /// Once a second while recording: restarts whichever track has stalled
    /// and says how long each has gone without buffers, and how long each has
    /// carried nothing but exact zeros (or nothing at all) since its last
    /// signal, or since capture last began.
    func keepAlive() -> (
        micStalled: TimeInterval, micZeros: TimeInterval, systemStalled: TimeInterval, systemZeros: TimeInterval
    ) {
        let micStalled = mic.keepAlive()
        let now = MicRecorder.uptime
        let micZeros = now - max(mic.level.lastSignalUptime ?? 0, capturingSince)
        // While the microphone reopens, the tap is closed on purpose
        // (`MicRecorder.willRestart`): reopened under it, that would be the
        // slow path, and its silence is not the other side's.
        guard !mic.restarting else { return (micStalled, micZeros, 0, 0) }
        return (micStalled, micZeros, system.keepAlive(), now - max(system.level.lastSignalUptime ?? 0, capturingSince))
    }

    // MARK: - Pause

    /// The pause running now: when it began, by uptime, by the continuous
    /// clock and by the wall clock, and where it falls in the recording, in
    /// seconds (`Transcript.Pause.at_ms`). Main actor only, like `stop()`.
    private(set) var pausedSince: (uptime: TimeInterval, clock: TimeInterval, date: Date, at: TimeInterval)?
    var isPaused: Bool { pausedSince != nil }
    /// The pauses that have ended, in order: meta.json's `pauses`.
    private(set) var pauses: [Transcript.Pause] = []
    /// Their length by the continuous clock, and by uptime, which the tracks run on.
    private(set) var pausedSeconds: TimeInterval = 0
    private var pausedUptime: TimeInterval = 0

    /// How long the pause running now has lasted, sleep included, or nil
    /// when there is none.
    func pausedFor(clock: TimeInterval = MicRecorder.continuous) -> TimeInterval? {
        pausedSince.map { max(0, clock - $0.clock) }
    }

    /// Stop capturing, both tracks, and keep the session: the microphone and
    /// the system-audio indicators go off. Nothing is captured until
    /// `resume`, and the gap is left out of the tracks.
    func pause(now: TimeInterval = MicRecorder.uptime, clock: TimeInterval = MicRecorder.continuous, date: Date = Date()) {
        guard pausedSince == nil else { return }
        mic.pause()
        system.pause()
        let at = Self.position(
            of: now, trackStarts: [mic.firstBufferUptime, system.firstBufferUptime],
            fallback: startedUptime + pausedUptime)
        pausedSince = (now, clock, date, at)
    }

    /// Where `uptime` falls in the tracks' shared time, the transcript's:
    /// from the earlier track's first buffer, which each recorder moves on
    /// by every pause (`MicRecorder.resume(afterPause:)`), or from
    /// `fallback` before either track has had one.
    static func position(of uptime: TimeInterval, trackStarts: [TimeInterval?], fallback: TimeInterval) -> TimeInterval {
        max(0, uptime - (trackStarts.compactMap { $0 }.min() ?? fallback))
    }

    // Resume Recording is three steps (`AppController.resume`): the pause
    // ends on the main actor (`endPause`), the devices open again off it
    // (`reopen`), and capture is watched again back on it (`resumed`).

    /// End the pause, and say by how much the tracks' timelines move on for
    /// it, for `reopen`: the pause, less `resumeSilence`. The microphone is
    /// chosen as at a start: `micUID`, nil for the system default.
    func endPause(
        now: TimeInterval = MicRecorder.uptime, clock: TimeInterval = MicRecorder.continuous, micUID: String?
    ) -> TimeInterval {
        guard let since = pausedSince else { return 0 }
        pausedSince = nil
        let gap = max(0, now - since.uptime) - Self.resumeSilence, wall = max(0, clock - since.clock)
        pausedUptime += gap
        pausedSeconds += wall
        pauses.append(Transcript.Pause(
            at_ms: Int(((since.at + Self.resumeSilence / 2) * 1000).rounded()), wall_seconds: Int(wall.rounded())))
        if let data = try? JSONEncoder().encode(pauses) {
            try? data.write(to: dir.appendingPathComponent(Self.pausesFile), options: .atomic)
        }
        mic.preferredDeviceUID = micUID
        return gap
    }

    /// The pauses so far, beside the tracks, rewritten whole at each resume:
    /// meta.json has them only from a stop, and a crash would lose them
    /// (`TranscriptionCoordinator.recoverMeta` reads this). A pause still
    /// running at a crash is where the recording ended, as at a stop.
    static let pausesFile = "pauses.json"

    /// Silence in both tracks at each resume, before the devices' start-up:
    /// speech recognition gets a break there, rather than the last words
    /// before the pause running into the first after it, and the pause's
    /// marker goes in its middle, clear of both.
    static let resumeSilence: TimeInterval = 0.5

    /// Capture again, into the same tracks: the microphone first, then the
    /// tap (`start`), each with the pause left out, so the two line up after
    /// it as they did at the start. Off the main actor, and slow: a Bluetooth
    /// headset renegotiates its microphone. The recorders stay paused to the
    /// main actor until `resumed`, which nothing before it may call.
    func reopen(afterPause gap: TimeInterval) {
        mic.resume(afterPause: gap)
        system.resume(afterPause: gap)
    }

    /// Back on the main actor once `reopen` has returned.
    func resumed(now: TimeInterval = MicRecorder.uptime) {
        capturingSince = now
        mic.resumed()
        system.resumed()
    }

    /// How long this recording has captured: the continuous clock since it
    /// started, less sleep and pauses; it stands still while paused.
    func captured(at clock: TimeInterval = MicRecorder.continuous) -> TimeInterval {
        max(0, (pausedSince?.clock ?? clock) - startedClock - sleptSeconds - pausedSeconds)
    }

    var writeError: String? { mic.writeError ?? system.writeError }

    /// Move the recording onto another microphone (nil: the system default).
    func useMic(_ uid: String?) { mic.switchDevice(to: uid) }

    /// Seconds this recording spent with the Mac asleep, when neither track
    /// records, by the continuous clock. Main actor only, like `stop()`.
    var sleptSeconds: TimeInterval = 0

    /// What the finished recording is missing, one sentence each; empty when
    /// nothing is. Read before `stop()` resets the levels.
    func shortfalls(endingAt end: TimeInterval = MicRecorder.uptime) -> [String] {
        Self.shortfalls(
            // Stopped while paused, it ended where the pause began.
            duration: min(end, pausedSince?.uptime ?? end) - startedUptime - pausedUptime,
            micHeard: mic.level.heardSignal,
            // A stall still running at stop was never padded, so add it here.
            micMissing: mic.paddedSeconds + mic.level.zeroSeconds
                + (mic.stalledSeconds >= MicRecorder.stallLimit ? mic.stalledSeconds : 0),
            systemHeard: system.level.heardSignal,
            writeError: writeError,
            slept: sleptSeconds)
    }

    /// Thresholds: a minute, or a tenth of the meeting, before a gap counts —
    /// a headset reconnect costs seconds and is not worth an alarm afterwards.
    /// `duration` is uptime, which stands still while the Mac sleeps, so
    /// `slept` is said on its own line.
    static func shortfalls(
        duration: TimeInterval, micHeard: Bool, micMissing: TimeInterval,
        systemHeard: Bool, writeError: String?, slept: TimeInterval = 0
    ) -> [String] {
        func minutes(_ s: TimeInterval) -> String { "\(max(1, Int((s / 60).rounded())))" }
        var lines: [String] = []
        if slept >= 60 {
            lines.append("Nothing was recorded for about \(minutes(slept)) min while your Mac was asleep.")
        }
        guard duration >= 30 else { return lines }
        if !micHeard {
            lines.append("Your microphone sent no signal — your side is missing entirely.")
        } else if micMissing >= 60 || micMissing >= duration / 10 {
            lines.append(
                "Your side is missing for about \(minutes(micMissing)) of \(minutes(duration)) min.")
        }
        if !systemHeard && duration >= 120 {
            lines.append(
                "No sound from other apps was recorded — check Screen & System Audio Recording.")
        }
        if writeError != nil { lines.append("Part of it couldn’t be written to disk.") }
        return lines
    }

    /// Why a recording did not start, for someone who can only act on what
    /// it says — no OSStatus, no NSError — and what fixes it (a `AppLink` or a
    /// System Settings URL; nil opens the window). The menu row says
    /// "Recording didn't start"; this is its second line.
    static func whyNotStarted(_ error: Error) -> (detail: String, link: String?) {
        let files = (
            "Meetfacts couldn’t create the recording’s files. Check the disk has space and the "
                + "recordings folder can be written to.", nil as String?)
        switch error {
        case MicRecorder.RecorderError.engineStartFailed:
            return ("The microphone wouldn’t open. Check it’s connected, or pick another one.", AppLink.microphone)
        case MicRecorder.RecorderError.formatUnsupported:
            return ("Meetfacts can’t record this microphone’s format. Pick another one.", AppLink.microphone)
        case MicRecorder.RecorderError.fileCreationFailed, SystemAudioRecorder.RecorderError.fileCreationFailed:
            return files
        case SystemAudioRecorder.RecorderError.tapCreationFailed:
            return ("Meetfacts isn’t allowed to record other apps’ audio. Turn it on under Screen & System "
                    + "Audio Recording.", "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case is SystemAudioRecorder.RecorderError:
            return ("Other apps’ audio wouldn’t open. Try Sound Check, then start again.", AppLink.soundCheck)
        case let error as CocoaError where error.isFileError:
            return files
        default:
            return ("The audio devices wouldn’t open. Try again; if it keeps happening, quit and reopen Meetfacts.", nil)
        }
    }

    /// The latest real sound on either track (`AudioLevel.soundFloor`), as
    /// uptime, or nil while neither has had any.
    var lastSoundUptime: TimeInterval? {
        [mic.level.lastSoundUptime, system.level.lastSoundUptime].compactMap { $0 }.max()
    }
    var micName: String {
        mic.activeDevice?.name ?? AudioDevices.defaultInput()?.name ?? "system default"
    }
    /// The built-in mic, with the lid shut: it can only ever send zeros.
    var micIsLidMuted: Bool {
        (mic.activeDevice ?? AudioDevices.defaultInput())?.uid == "BuiltInMicrophoneDevice"
            && AudioDevices.isLidClosed()
    }

    /// Locked (`flock`) for the whole recording, from the folder's creation
    /// until meta.json is written, so crash recovery — this copy's or another
    /// one's, a terminal `meetfacts run` beside the LaunchAgent's — never
    /// takes a folder being recorded for one a crash cut short and compresses
    /// its tracks from under the writer (`TranscriptionCoordinator.isLive`).
    static let liveMarker = ".recording"
    /// The open, locked `liveMarker`, or -1 (a volume without `flock`, or
    /// once stopped). Main actor only, like `stop()`.
    private var liveLock: Int32 = -1

    /// Open and lock `liveMarker` (or another marker `name`) in `dir`, or -1
    /// when it can't be: the age of the tracks is then the only guard.
    static func lockLive(_ dir: URL, _ name: String = liveMarker) -> Int32 {
        let fd = open(dir.appendingPathComponent(name).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return -1 }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    /// Where `flock` can't be had, the marker's age is what says a folder
    /// is still recording (`TranscriptionCoordinator.isLive`): kept young
    /// every `touchEvery` by the ticker, paused or not. Paused, nothing else
    /// is written, and a scan after `liveWindow` took the recording for a
    /// crashed one and compressed its tracks from under the writer.
    func touchLive(now: TimeInterval = MicRecorder.uptime) {
        guard now - touchedAt >= Self.touchEvery else { return }
        touchedAt = now
        utimes(dir.appendingPathComponent(Self.liveMarker).path, nil)
    }

    /// A third of `TranscriptionCoordinator.liveWindow`, so a tick or two
    /// late never lets the marker age past it.
    static let touchEvery: TimeInterval = 20
    private var touchedAt = MicRecorder.uptime

    private func unlockLive() {
        guard liveLock >= 0 else { return }
        close(liveLock)
        liveLock = -1
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.liveMarker))
    }

    /// A start that failed drops the session without a stop.
    deinit {
        if liveLock >= 0 { close(liveLock) }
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
        liveTails = LiveTranscript.wanted() ? [.me: LiveAudioTail(), .them: LiveAudioTail()] : [:]
        mic.tail = liveTails[.me]
        system.tail = liveTails[.them]
        // Before any track exists, so no scan ever sees a track without it.
        liveLock = Self.lockLive(dir)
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
        mic.otherSide = system.level
        mic.willRestart = { [system] in system.suspend() }
        mic.didRestart = { [system] in system.resume() }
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
        // Now as well as at stop: the menu, the window and a notification
        // name the meeting while it records, and a crash keeps the context.
        writeMeeting()

        var last: TimeInterval = 0
        let breakdown = marks.map { name, at -> String in
            defer { last = at }
            return String(format: "%@ %.0fms", name, (at - last) * 1000)
        }.joined(separator: " · ")
        logError(Data(
            String(format: "start took %.0fms — %@\n", (marks.last?.1 ?? 0) * 1000, breakdown)
                .utf8))
    }

    /// Stop both tracks and write meta.json: quick, so it runs on the main
    /// actor and a quit can wait for it. Compressing the tracks is slow
    /// (about 22 s per recorded hour) and is the transcription queue's
    /// (`TranscriptionCoordinator.compressIfPending`), which meta.json's
    /// `"compressed": false` hands it — so stopping never freezes the app,
    /// and a compression a quit cut short is done at the next launch.
    ///
    /// `endedAt`, and `endedClock` on the continuous clock: when the
    /// recording really ended, if not now — the moment the Mac went to
    /// sleep, for a session stopped at wake. Stopped while paused, it ended
    /// where the pause began.
    func stop(endedAt: Date? = nil, endedClock: TimeInterval? = nil) {
        mic.stop()
        system.stop()
        writeMeta(endedAt: endedAt, endedClock: endedClock)
        // After meta.json: a scan sees the lock, or a stopped session.
        unlockLive()

        writeMeeting()
    }

    /// meta.json, as `stop` leaves it. On its own for a quit while a resume
    /// opens the devices (`AppController.stopSession`), which cannot wait
    /// for them: the recording is then whole whatever happens next.
    func writeMeta(endedAt: Date? = nil, endedClock: TimeInterval? = nil) {
        let ended = endedAt ?? pausedSince?.date ?? Date()
        let iso = ISO8601DateFormatter()

        // The tracks don't start on the same buffer; record how far each
        // lags the earliest so transcript timestamps share one clock.
        let micStart = mic.firstBufferAt ?? startedAt
        let systemStart = system.firstBufferAt ?? startedAt
        let earliest = min(micStart, systemStart)

        var meta: [String: Any] = [
            "started": iso.string(from: startedAt),
            "ended": iso.string(from: ended),
            // Sleep and pauses recorded nothing, so they are not part of its
            // length; and the clock being set meanwhile changes none of it.
            "duration_seconds": Int(captured(at: endedClock ?? MicRecorder.continuous)),
            "files": ["mic": "mic.caf", "system": "system.caf"],
            "start_offset_ms": [
                "mic": Int(micStart.timeIntervalSince(earliest) * 1000),
                "system": Int(systemStart.timeIntervalSince(earliest) * 1000),
            ],
            "compressed": false,
        ]
        if sleptSeconds > 0 { meta["slept_seconds"] = Int(sleptSeconds) }
        if !pauses.isEmpty { meta["pauses"] = pauses.map { ["at_ms": $0.at_ms, "wall_seconds": $0.wall_seconds] } }
        meta["consent"] = Consent.stored(in: dir)
        if let data = try? JSONSerialization.data(
            withJSONObject: meta,
            options: [.prettyPrinted, .sortedKeys]
        ) {
            // Whole or not at all: a meta.json cut short by a full disk or a
            // power cut read as a session that failed at every launch.
            try? data.write(to: dir.appendingPathComponent("meta.json"), options: .atomic)
        }
    }

    /// Written separately from meta.json so a transcript is never blocked by
    /// anything the calendar did or did not say.
    private func writeMeeting() {
        guard let meeting, !meeting.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(meeting) {
            try? data.write(to: dir.appendingPathComponent("meeting.json"), options: .atomic)
        }
    }

    /// Shrink a finished session's LPCM tracks to AAC. Only after meta.json
    /// is on disk: if this dies halfway, the session is already complete and
    /// resumable, and the worst case is tracks larger than they needed to be
    /// — never one that cannot be transcribed. Best-effort: a track that
    /// fails to compress stays as LPCM, which is bigger but perfectly readable.
    /// Returns the tracks that are still LPCM: each is tried again next
    /// time, and a track already AAC is never encoded twice.
    @discardableResult
    static func compressTracks(in dir: URL) -> [String] {
        var failed: [String] = []
        for name in ["mic.caf", "system.caf"] {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            // Already AAC — a quit landed between the swap and meta.json
            // saying so — is left alone: a second encode only loses quality.
            let format = (try? AVAudioFile(forReading: url))?.fileFormat.settings[AVFormatIDKey] as? NSNumber
            guard format?.uint32Value != kAudioFormatMPEG4AAC else { continue }
            let before = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard Transcode.toAAC(url) else {
                failed.append(name)
                continue
            }
            let after = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if before > 0, after > 0 {
                logError(Data(
                    String(
                        format: "  compressed %@ %.1f MB → %.1f MB\n", name,
                        Double(before) / 1_000_000, Double(after) / 1_000_000).utf8))
            }
        }
        return failed
    }
}
