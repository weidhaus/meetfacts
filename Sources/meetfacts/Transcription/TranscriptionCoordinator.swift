import AVFoundation
import FluidAudio
import Foundation
import Synchronization

/// Post-recording pipeline: a serial queue of session folders to transcribe.
/// mic.caf → "me", system.caf → "them"; each track's segments are shifted by
/// its start offset, merged by timestamp, and written as transcript.json
/// (canonical) plus transcript.md (readable). The filesystem is the queue —
/// `resumePending()` rescans at launch, so a crash or quit mid-transcription
/// just retries on next run. Failures append to the session's transcribe.log
/// and never block later jobs.
actor TranscriptionCoordinator {
    enum Status: Sendable {
        case idle
        /// The speech model is being loaded from the installed copy. Nothing
        /// is fetched: a load never downloads (WEI-410).
        case preparingModel
        /// `title` is what the window calls the session (`SessionStore`), or
        /// a voice note's file name.
        case transcribing(title: String, queued: Int)
        /// The session to retry (nil for a voice note, which has none), and its title.
        case failed(session: URL?, title: String)
        /// Transcription stopped because the models are not installed, or
        /// are damaged. Its own case because the remedy is the person's —
        /// install the models — and "failed, see the log" would hide that.
        case modelsNeeded(session: String)
    }

    /// One unit of work. Recordings and dropped voice notes share one queue,
    /// so they share the loaded model and never transcribe at the same time.
    private enum Job: Equatable {
        case session(URL)
        case voiceNote(URL)
        /// A transcript whose automatic summary a crash or a quit cut short.
        case summary(URL)

        /// By path, so a folder rebuilt from its name (a notification's
        /// Retry) matches the same folder listed with a trailing slash.
        static func == (a: Job, b: Job) -> Bool {
            switch (a, b) {
            case let (.session(x), .session(y)), let (.voiceNote(x), .voiceNote(y)), let (.summary(x), .summary(y)):
                samePath(x, y)
            default: false
            }
        }

        /// The session folder, for the window; a voice note has none.
        var session: URL? {
            switch self {
            case .session(let dir), .summary(let dir): dir
            case .voiceNote: nil
            }
        }
    }

    static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    private var queue: [Job] = []
    /// The job being transcribed right now, which is no longer in `queue`.
    private var current: Job?
    private var draining = false
    private var engine: TranscriptionEngine?
    private var diarizer: SpeakerDiarizer?
    private var lastFailure: (session: URL?, title: String)?
    private var lastFailureWasModels = false
    private var statusHandler: (@Sendable (Status) -> Void)?
    /// The job in `current` has its transcript and is being summarized.
    private var summarizing = false
    private var activityHandler: (@Sendable ([String: SessionActivity]) -> Void)?
    /// The recordings roots the last `resumePending` saw, for the audio
    /// cleanup sweep that follows a transcription (`AudioCleanup`).
    private var lastRoots: [URL] = []

    func setStatusHandler(_ handler: @escaping @Sendable (Status) -> Void) {
        statusHandler = handler
    }

    /// Told every session's `SessionActivity` in this queue, keyed by
    /// `key(_:)`, each time any of them changes, for the window to show.
    func setActivityHandler(_ handler: @escaping @Sendable ([String: SessionActivity]) -> Void) {
        activityHandler = handler
        publishActivity()
    }

    /// What the queue is doing with each session, from what it holds: the
    /// waiting ones queued, the current one transcribing or summarizing.
    /// A summary waiting to be written again (`summaries`) is summarizing:
    /// its transcript is done, so "queued" would read as one still to come.
    /// Sessions only; a voice note has no row in the window.
    static func activity(queued: [URL], summaries: [URL] = [], current: URL?, summarizing: Bool)
        -> [String: SessionActivity]
    {
        var out: [String: SessionActivity] = [:]
        for dir in queued { out[key(dir)] = .queued }
        for dir in summaries { out[key(dir)] = .summarizing }
        if let current { out[key(current)] = summarizing ? .summarizing : .transcribing }
        return out
    }

    /// One spelling per session folder, however its URL was built (`samePath`).
    static func key(_ dir: URL) -> String { dir.standardizedFileURL.path }

    private func publishActivity() {
        var summaryOnly = false
        if case .summary? = current { summaryOnly = true }
        var sessions: [URL] = [], summaries: [URL] = []
        for job in queue {
            switch job {
            case .session(let dir): sessions.append(dir)
            case .summary(let dir): summaries.append(dir)
            case .voiceNote: break
            }
        }
        activityHandler?(Self.activity(
            queued: sessions, summaries: summaries, current: current?.session,
            summarizing: summarizing || summaryOnly))
    }

    /// Queue a finished session. With transcription disabled in config, the
    /// on_stop hook still fires — it just gets an untranscribed folder, its
    /// tracks compressed first.
    func enqueue(_ sessionDir: URL) {
        guard Config.transcriptionEnabled() else {
            Self.compressIfPending(in: sessionDir)
            runHook(for: sessionDir)
            return
        }
        // A Retry pressed twice, or for a session already waiting, queues it once.
        guard !queue.contains(.session(sessionDir)), current != .session(sessionDir) else { return }
        queue.append(.session(sessionDir))
        publishActivity()
        drainIfIdle()
    }

    /// Queue a voice note that settled in the Transcribe inbox (VoiceNotes.swift).
    /// Not gated on `transcription.enabled`: that switch is about recordings,
    /// and the inbox has its own.
    func enqueueVoiceNote(_ file: URL) {
        guard !queue.contains(.voiceNote(file)), current != .voiceNote(file) else { return }
        queue.append(.voiceNote(file))
        drainIfIdle()
    }

    /// Scan recordings roots — the current one, and those sessions were made
    /// in before it (`Config.recordingRoots`) — for sessions that finished
    /// (meta.json exists) but were never transcribed, and transcripts whose
    /// automatic summary was cut short (`pending`).
    ///
    /// `recover` rebuilds the meta.json of sessions killed mid-meeting, at
    /// launch. Never a live one (`isLive`): sweeping a recording in progress
    /// transcribed half a meeting, and compressing it swapped its tracks out
    /// from under the writer. Mid-run (a model just installed) nothing is
    /// rebuilt at all. `skipping` names the recording running now, which is
    /// never queued either way. `rescan`: a folder that looked live is looked
    /// at once more, `liveWindow` later.
    func resumePending(roots: [URL], recover: Bool = true, skipping: [URL] = [], rescan: Bool = true) {
        lastRoots = roots
        // Audio cleanup is the queue's neighbour, not its work: sessions
        // older than the configured days lose their audio beside their
        // transcripts, off the queue and throttled (`AudioCleanup`).
        Task.detached(priority: .utility) { AudioCleanup.maybeSweep(roots: roots) }
        // Each meta.json read once for every pass below.
        let metas = MetaReads()
        // Once a launch: tracks a full disk left uncompressed, now there is room.
        if recover, rescan {
            for dir in roots.flatMap({ Self.compressionRetries(in: $0, skipping: skipping, meta: metas.json) }) {
                Self.compressIfPending(in: dir)
                metas.forget(dir)
            }
        }
        guard Config.transcriptionEnabled() else {
            // Nothing to queue, but a recording a quit stopped before its
            // enqueue still has LPCM tracks and an on_stop hook to run.
            for dir in roots.flatMap({ Self.uncompressed(in: $0, skipping: skipping, meta: metas.json) }) {
                Self.compressIfPending(in: dir)
                runHook(for: dir)
            }
            return
        }
        let found = roots.map { Self.pending(in: $0, recover: recover, skipping: skipping, metas: metas) }
        let transcribe = found.flatMap(\.transcribe), live = found.flatMap(\.live)
        for dir in transcribe where !queue.contains(.session(dir)) && current != .session(dir) {
            queue.append(.session(dir))
        }
        for dir in found.flatMap(\.interrupted) where !queue.contains(.session(dir)) && current != .session(dir) {
            if Self.markInterrupted(dir) { notifyInterrupted(dir) }
        }
        // Only while automatic summaries still run; otherwise the window's
        // Generate Summary is the way, and nothing is started unasked.
        let cutShort = found.flatMap(\.summarize)
        let summaries = cutShort.isEmpty || !ProFeature.autoSummary.isActive() ? [] : cutShort
        for dir in summaries where !queue.contains(.summary(dir)) && current != .summary(dir) {
            queue.append(.summary(dir))
        }
        if !transcribe.isEmpty || !summaries.isEmpty {
            logError(Data(
                "resuming \(transcribe.count) untranscribed, \(summaries.count) unsummarized session(s)\n".utf8
            ))
            publishActivity()
        }
        drainIfIdle()
        // A crash that launchd relaunched within seconds left tracks written
        // within the minute, which reads as live until the minute is up.
        if recover, rescan, !live.isEmpty {
            logError(Data("left \(live.count) live-looking session(s) for now\n".utf8))
            Task {
                try? await Task.sleep(for: .seconds(Self.liveWindow + 15))
                self.resumePending(roots: roots, recover: true, skipping: skipping, rescan: false)
            }
        }
    }

    /// Marks a session whose automatic summary is being written, removed when
    /// it ends either way; found at launch, it means a crash or a quit cut it short.
    static let summaryPending = ".summary-pending"

    /// What `resumePending` queues, oldest first (folder names sort
    /// chronologically): sessions with a meta.json that reads and no
    /// transcript, unless marked `untranscribable` or `transcribingMarker`,
    /// or failed `autoTries` times already, and transcripts carrying
    /// `summaryPending` with no summary. Never a
    /// folder in `skipping`. With `recover`, rebuilds a missing or unreadable
    /// meta.json first, except in the folders it returns as `live`.
    /// `interrupted`: sessions Meetfacts died transcribing.
    static func pending(in root: URL, recover: Bool, skipping: [URL], now: Date = Date(), metas: MetaReads = MetaReads())
        -> (transcribe: [URL], summarize: [URL], live: [URL], interrupted: [URL])
    {
        let fm = FileManager.default
        let skipped = Set(skipping.map(key))
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return ([], [], [], []) }
        let candidates = entries.filter { !skipped.contains(key($0)) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        func has(_ dir: URL, _ name: String) -> Bool { fm.fileExists(atPath: dir.appendingPathComponent(name).path) }

        // A session killed mid-meeting has audio but no meta.json, since that
        // is only written on a clean stop. The tracks are LPCM and perfectly
        // readable, so rebuild the missing meta rather than stranding the
        // recording — an interrupted meeting is exactly when you still want
        // the transcript.
        // So is one whose meta.json a full disk or a power cut left unreadable:
        // it failed at every launch, and Retry could not help.
        func metaReads(_ dir: URL) -> Bool { (try? SessionMeta.read(metas.json(dir), at: dir)) != nil }
        var live: [URL] = []
        if recover {
            for dir in candidates where !has(dir, "meta.json") || (!has(dir, "transcript.json") && !metaReads(dir)) {
                if isLive(dir, now: now) {
                    live.append(dir)
                } else {
                    recoverMeta(in: dir)
                    metas.forget(dir)
                }
            }
        }
        let untranscribed = candidates.filter { !has($0, "transcript.json") }
        func interrupted(_ dir: URL) -> Bool {
            has(dir, transcribingMarker) && !held(dir.appendingPathComponent(transcribingMarker))
        }
        return (
            untranscribed.filter {
                !has($0, untranscribable) && !has($0, transcribingMarker) && metaReads($0) && failures(in: $0) < autoTries
            },
            candidates.filter(summaryCutShort), live, untranscribed.filter(interrupted))
    }

    /// How recently a track must have been written for a folder without
    /// meta.json to count as still recording: the guard where `flock` is not
    /// to be had (some network volumes).
    static let liveWindow: TimeInterval = 60

    /// Whether a folder without meta.json may still be recording: a
    /// recording holds its `RecordingSession.liveMarker` locked — in this
    /// process or another — or the marker was touched, or a track written,
    /// within `liveWindow`. The marker is for a pause, which writes no track
    /// (`RecordingSession.touchLive`).
    static func isLive(_ dir: URL, now: Date = Date()) -> Bool {
        if held(dir.appendingPathComponent(RecordingSession.liveMarker)) { return true }
        return [RecordingSession.liveMarker, "mic.caf", "system.caf"].contains { name in
            let url = dir.appendingPathComponent(name)
            guard let written = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { return false }
            // Either way: a clock set back must not make a track live for good.
            return abs(now.timeIntervalSince(written)) < liveWindow
        }
    }

    /// Whether a process — this one or another — holds `marker` locked
    /// (`RecordingSession.lockLive`). A process that dies lets go of it.
    static func held(_ marker: URL) -> Bool {
        let fd = open(marker.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    /// How often a session is transcribed without being asked: at its stop,
    /// and once more at a launch. After that only Retry tries it, and its
    /// "Transcription failed" banner was said at the first failure only: a
    /// session that fails for good was tried, with a banner, at every
    /// launch, and with seven releases in three days that was one a day.
    static let autoTries = 2

    /// The failed attempts at a session, as its transcribe.log has them —
    /// so a session that failed under an earlier build counts them too. Not
    /// "not transcribed" for want of the models, which is tried again once
    /// they are there.
    static func failures(in dir: URL) -> Int {
        guard let log = try? String(contentsOf: dir.appendingPathComponent("transcribe.log"), encoding: .utf8)
        else { return 0 }
        return log.split(whereSeparator: \.isNewline).filter { $0.contains(" transcription failed: ") }.count
    }

    /// Marks a session being transcribed, held locked while it is and
    /// removed when it ends either way — or when Meetfacts quits in order
    /// (`inFlight`). Found unlocked, Meetfacts died transcribing it, maybe on
    /// that very recording: it is not tried again on its own, which could
    /// only take the app down again at every launch, but shown as failed for
    /// Retry (`markInterrupted`). Never `untranscribable`.
    static let transcribingMarker = ".transcribing"

    /// Why a session `transcribingMarker` was left in failed, as the window says it.
    static let interruptedReason =
        "Meetfacts stopped while transcribing this recording, so it isn’t tried again on its own."

    /// Log a session Meetfacts died transcribing as failed, once: true if it
    /// was not already, for a single banner.
    static func markInterrupted(_ dir: URL) -> Bool {
        guard SessionStore.NoTranscript.logTail(in: dir)?.hasSuffix(interruptedReason) != true else { return false }
        appendLog(dir, "transcription failed: \(interruptedReason)")
        return true
    }

    /// The marker of the transcription running now. A quit — the menu, an
    /// update, a logout — runs `atexit` and takes it away, so the next
    /// launch resumes that session as it always did; a crash leaves it.
    private static let inFlight = Mutex<URL?>(nil)
    private static let clearsAtExit: Void = {
        atexit {
            if let marker = TranscriptionCoordinator.inFlight.withLock({ $0 }) { unlink(marker.path) }
        }
    }()

    /// The id of a session's "Transcription failed" banner: one per session,
    /// replaced by the next failure and taken away by a success, so an old
    /// banner's Retry is never left to run over a transcript.
    static func failureNotice(_ dir: URL) -> String { "transcription-failed:\(key(dir))" }

    /// A transcript.json that reads: the session is done, and may have been
    /// edited since. Nothing queued runs over it.
    static func transcribed(_ dir: URL) -> Bool { (try? Transcript.read(from: dir, rewriting: false)) != nil }

    /// A transcript whose automatic summary was started and never finished.
    /// Asked again when its job runs: one queued while that same summary was
    /// still being written has nothing left to do.
    static func summaryCutShort(_ dir: URL) -> Bool {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: dir.appendingPathComponent(name).path) }
        return has(summaryPending) && has("transcript.json") && !has("summary.json")
    }

    /// Sessions whose meta.json says their tracks are still LPCM and were
    /// never tried: one with `compress_failed` had its hook run then.
    static func uncompressed(
        in root: URL, skipping: [URL], meta read: (URL) -> [String: Any]? = { MetaReads().json($0) }
    ) -> [URL] {
        let skipped = Set(skipping.map(key))
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return entries.filter { dir in
            guard !skipped.contains(key(dir)), let meta = read(dir) else { return false }
            return meta["compressed"] as? Bool == false && meta["compress_failed"] == nil
        }
    }

    /// How often a session's tracks are tried before those that fail are
    /// left as LPCM for good (`compress_attempts`).
    static let compressAttempts = 3

    /// Sessions whose tracks failed to compress (`compress_failed`), tried
    /// fewer than `compressAttempts` times, on a volume with twice those
    /// tracks' size free: tried again at launch (`resumePending`). A full disk
    /// that left an hour at a gigabyte may have room by then; one that still
    /// hasn't is not filled up trying. `free` is the bytes free where a folder is.
    static func compressionRetries(
        in root: URL, skipping: [URL], free: (URL) -> Int? = { TranscriptionCoordinator.freeBytes(at: $0) },
        meta read: (URL) -> [String: Any]? = { MetaReads().json($0) }
    ) -> [URL] {
        let skipped = Set(skipping.map(key))
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return entries.filter { dir in
            guard !skipped.contains(key(dir)), let meta = read(dir),
                let failed = meta["compress_failed"] as? [String],
                (meta["compress_attempts"] as? Int ?? 0) < compressAttempts
            else { return false }
            let bytes = failed.reduce(0) {
                $0 + ((try? dir.appendingPathComponent($1).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            return (free(dir) ?? 0) >= 2 * bytes
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Bytes free on the volume holding `url`: really free, not counting
    /// purgeable space, which the encoder can't write into before it is purged.
    static func freeBytes(at url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
    }

    /// Compress a stopped session's tracks if its meta.json says they are
    /// still LPCM, then say they are not. Before transcribing, so nothing
    /// reads a track while it is rewritten; on the queue, so stopping never
    /// waits for it (`RecordingSession.stop`).
    static func compressIfPending(in dir: URL) {
        let url = dir.appendingPathComponent("meta.json")
        guard let data = try? Data(contentsOf: url),
            var meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            meta["compressed"] as? Bool == false
        else { return }
        // Per track: one that failed stays LPCM, named in `compress_failed`
        // and counted in `compress_attempts`; it is tried again the next time
        // the queue takes this session, and at launch (`compressionRetries`).
        let failed = RecordingSession.compressTracks(in: dir)
        meta["compressed"] = failed.isEmpty
        meta["compress_failed"] = failed.isEmpty ? nil : failed
        meta["compress_attempts"] = failed.isEmpty ? nil : (meta["compress_attempts"] as? Int ?? 0) + 1
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The pauses' total, from a pauses.json that may be corrupt: a negative
    /// length counts as none, and the sum saturates rather than overflowing,
    /// which trapped and took the launch down with it.
    static func pausedSeconds(_ pauses: [Transcript.Pause]) -> Int {
        pauses.reduce(0) { total, pause in
            let (sum, overflow) = total.addingReportingOverflow(max(0, pause.wall_seconds))
            return overflow ? .max : sum
        }
    }

    /// Write a meta.json for a session that never got one, using whatever
    /// tracks are on disk. Start offsets are unknown here — they are measured
    /// live during recording — so both are zero, which can misalign the two
    /// tracks slightly. A slightly skewed transcript beats none.
    static func recoverMeta(in dir: URL) {
        let fm = FileManager.default
        let url = dir.appendingPathComponent("meta.json")
        // One there is rebuilt only when its bytes read and don't parse, as
        // for the tracks (`bytesRead`). Not allowed, evicted to iCloud, on a
        // volume gone away: nothing is wrong with it, and the session waits
        // as it is for a launch that can read it.
        if fm.fileExists(atPath: url.path), !bytesRead(url) { return }
        var files: [String: String] = [:]
        for (key, name) in [("mic", "mic.caf"), ("system", "system.caf")]
        where fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
            let url = dir.appendingPathComponent(name)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            // Skip empty stubs: a zero-byte track means capture never started.
            if size > 0 { files[key] = name }
        }
        guard !files.isEmpty else { return }

        let attrs = try? fm.attributesOfItem(atPath: dir.path)
        let started = (attrs?[.creationDate] as? Date) ?? Date()
        let ended =
            files.values
            .compactMap {
                try? fm.attributesOfItem(atPath: dir.appendingPathComponent($0).path)[
                    .modificationDate] as? Date
            }
            .compactMap { $0 }
            .max() ?? started

        // Its pauses, kept beside the tracks as it recorded.
        let pauses = (try? Data(contentsOf: dir.appendingPathComponent(RecordingSession.pausesFile)))
            .flatMap { try? JSONDecoder().decode([Transcript.Pause].self, from: $0) } ?? []

        let iso = ISO8601DateFormatter()
        let elapsed = max(0, Int(ended.timeIntervalSince(started)))
        var meta: [String: Any] = [
            "started": iso.string(from: started),
            "ended": iso.string(from: ended),
            "duration_seconds": elapsed - min(elapsed, pausedSeconds(pauses)),
            "files": files,
            "start_offset_ms": ["mic": 0, "system": 0],
            "recovered": true,
            // Never compressed: the recording stopped without a stop. Done
            // here and now, so a crashed hour is not left at a gigabyte.
            "compressed": false,
        ]
        if !pauses.isEmpty { meta["pauses"] = pauses.map { ["at_ms": $0.at_ms, "wall_seconds": $0.wall_seconds] } }
        meta["consent"] = Consent.stored(in: dir)
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        else { return }
        // One that can't be read is kept beside it, never written over.
        if fm.fileExists(atPath: url.path) {
            guard (try? SetAside.keep(url, "corrupt")) != nil else { return }
        }
        try? data.write(to: url, options: .atomic)
        logError(Data(
            "recovered interrupted session \(dir.lastPathComponent) — track offsets unknown\n"
                .utf8))
        compressIfPending(in: dir)
    }

    /// Generate a summary when one is wanted. Best-effort by design — a
    /// missing model or a model that answers badly is logged and moved past,
    /// because the transcript is the thing that matters. Why it failed is
    /// kept for the window by `Summarizer` (`SummaryFailure`).
    ///
    /// `retry`: one a crash or a quit cut short (`summaryPending`). Retried
    /// once, unmarked: a summary that takes the app down with it must not
    /// do so again at every launch.
    private func summarizeIfEnabled(_ dir: URL, retry: Bool = false) async {
        // Summarizer refuses without a licence anyway; stopping here keeps a
        // predictable failure out of every transcript's log.
        guard ProFeature.autoSummary.isActive() else { return }
        summarizing = true
        publishActivity()
        // Said by the job's end, a moment later: published here, it would
        // flash "transcribing" between the summary and idle.
        defer { summarizing = false }
        let marker = dir.appendingPathComponent(Self.summaryPending)
        if retry {
            try? FileManager.default.removeItem(at: marker)
        } else {
            FileManager.default.createFile(atPath: marker.path, contents: nil)
        }
        defer { try? FileManager.default.removeItem(at: marker) }
        do {
            let summary = try await Summarizer.summarize(session: dir, automatic: true)
            log(dir, "summarized with \(summary.engine)")
        } catch {
            log(dir, "summary skipped: \(error)")
        }
    }

    // MARK: -

    private func drainIfIdle() {
        guard !draining, !queue.isEmpty else { return }
        draining = true
        lastFailure = nil
        lastFailureWasModels = false
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            let job = queue.removeFirst()
            current = job
            publishActivity()
            defer {
                current = nil
                publishActivity()
            }
            let dir: URL
            switch job {
            case .session(let session):
                dir = session
            case .voiceNote(let file):
                await transcribeVoiceNote(file)
                continue
            case .summary(let session):
                guard Self.summaryCutShort(session) else { continue }
                await summarizeIfEnabled(session, retry: true)
                // The hook waits for the summary, so the quit that cut it short cut the hook too.
                sendOn(session)
                runHook(for: session)
                continue
            }
            // Trashed or moved while it waited: nothing to transcribe, and
            // nothing to say — no "failed", no Retry for a folder that is gone.
            guard Self.exists(dir) else {
                logError(Data("skipping \(dir.lastPathComponent): the folder is gone\n".utf8))
                continue
            }
            // Done already: an old banner's Retry, or a session queued twice.
            // Its transcript may have been edited, and a second run wrote over it.
            guard !Self.transcribed(dir) else {
                logError(Data("skipping \(dir.lastPathComponent): it has a transcript\n".utf8))
                withdrawNotification(Self.failureNotice(dir))
                continue
            }
            let title = SessionStore.load(dir: dir).title
            publish(.transcribing(title: title, queued: queue.count))
            let gaveUp = dir.appendingPathComponent(Self.untranscribable)
            do {
                try? FileManager.default.removeItem(at: gaveUp)
                let segments = try await transcribeMarked(dir)
                withdrawNotification(Self.failureNotice(dir))
                // The transcript is written and the audio has become text:
                // what happens to the tracks now is the person's setting,
                // not the pipeline's opinion. Before the summary and the
                // hook — a summary reads the transcript, and an on_stop hook
                // that wants the audio can have it by switching cleanup off
                // (`AudioCleanup`).
                AudioCleanup.run(afterTranscriptionOf: dir, roots: lastRoots)
                if Self.followsUp(segments: segments) {
                    // Now, not after the summary: that can take minutes, and the
                    // transcript is ready to read while it is written. One per
                    // session, so the window can take it back once it is opened;
                    // Settings can switch it off.
                    if Config.notifyTranscriptReady() {
                        notifyUser(
                            title: "Meetfacts — Transcript ready", body: title, id: NoticeID.transcriptReady(dir),
                            userInfo: [Notifications.sessionKey: dir.path])
                    }
                    // After the transcript, never instead of it: a summary that
                    // fails must not cost you the record it was made from.
                    await summarizeIfEnabled(dir)
                    sendOn(dir)
                }
                runHook(for: dir)
            } catch _ where !Self.exists(dir) {
                // Went while it was being transcribed: as above, quietly.
                logError(Data("\(dir.lastPathComponent) went while it was transcribed\n".utf8))
            } catch let problem as LocalModelProblem {
                // The recording stays exactly where it is. With no
                // transcript beside it, `resumePending` picks it up again the
                // next time Meetfacts starts, or as soon as Settings › Models
                // installs them.
                log(dir, "not transcribed: \(problem)")
                lastFailure = (dir, title)
                // Once per batch: every recording waiting behind this one
                // is about to fail for the same reason. Not at all while the
                // model is downloading: it is on its way, and `onInstalled`
                // queues this recording again the moment it lands.
                let downloading = await MainActor.run { AppController.speechModelDownloading() }
                if !lastFailureWasModels, !downloading {
                    notifyUser(
                        title: "Meetfacts — Speech model needed",
                        body: "\(title) is kept, not transcribed. Install the model under "
                            + "Settings › Models; it is transcribed once it’s there.",
                        id: NoticeID.speechModelNeeded, userInfo: [Notifications.linkKey: AppLink.models])
                }
                lastFailureWasModels = true
            } catch {
                log(dir, "transcription failed: \(error)")
                if (error as? NothingTranscribed)?.forGood == true {
                    FileManager.default.createFile(atPath: gaveUp.path, contents: nil)
                }
                lastFailure = (dir, title)
                lastFailureWasModels = false
                // The menu and the window keep saying it, with Retry.
                if Self.failures(in: dir) <= 1 { notifyFailed(dir, title: title) }
            }
        }
        await engine?.release()
        engine = nil
        diarizer?.release()
        diarizer = nil
        let needsModels = lastFailureWasModels
        publish(
            lastFailure.map {
                needsModels ? .modelsNeeded(session: $0.title) : .failed(session: $0.session, title: $0.title)
            } ?? .idle)
        draining = false
        // An enqueue that landed between the loop exiting and the release
        // finishing would otherwise sit until the next enqueue.
        drainIfIdle()
    }

    /// The banner for a session Meetfacts died transcribing, found at
    /// launch: posted then, before macOS had said whether notifications may
    /// show, it was dropped, and `markInterrupted` never says it twice. So it
    /// waits, as "Stopped unexpectedly" does, two seconds, and on while the
    /// answer is still to come (`Notifications.isUndecided`, two minutes at
    /// most). Not for a session retried and transcribed meanwhile.
    private func notifyInterrupted(_ dir: URL) {
        Task {
            try? await Task.sleep(for: .seconds(2))
            while Notifications.isUndecided { try? await Task.sleep(for: .seconds(1)) }
            guard !Self.transcribed(dir), current != .session(dir), !queue.contains(.session(dir)) else { return }
            notifyFailed(dir, title: SessionStore.load(dir: dir).title)
        }
    }

    private func notifyFailed(_ dir: URL, title: String) {
        notifyUser(
            title: "Meetfacts — Transcription failed",
            body: "\(title). The recording is kept.",
            category: Notifications.TranscriptionFailed.category,
            id: Self.failureNotice(dir),
            userInfo: [Notifications.sessionKey: dir.path])
    }

    /// Compress and transcribe under `transcribingMarker`.
    private func transcribeMarked(_ dir: URL) async throws -> Int {
        _ = Self.clearsAtExit
        let marker = dir.appendingPathComponent(Self.transcribingMarker)
        let lock = RecordingSession.lockLive(dir, Self.transcribingMarker)
        Self.inFlight.withLock { $0 = marker }
        defer {
            Self.inFlight.withLock { $0 = nil }
            if lock >= 0 { close(lock) }
            try? FileManager.default.removeItem(at: marker)
        }
        Self.compressIfPending(in: dir)
        return try await transcribe(dir)
    }

    /// Writes the transcript and says how many segments it holds.
    private func transcribe(_ dir: URL) async throws -> Int {
        let meta = try SessionMeta.read(from: dir)
        let engine = try await preparedEngine()
        let labeler = await diarize(dir, meta)
        var timings: [WordTimings.Entry] = []
        let merged = try await Self.segments(of: meta, in: dir, engine: engine, labeler: labeler, words: &timings)
        var transcript = Transcript(
            engine: engine.name,
            model: engine.model,
            created_at: ISO8601DateFormatter().string(from: Date()),
            segments: merged,
            pauses: meta.pauses.isEmpty ? nil : meta.pauses
        )
        // Your own track under your name, when you gave one (Settings ›
        // Meetings › Your name).
        let you = YourName.label()
        if you != "me" {
            for i in transcript.segments.indices where transcript.segments[i].speaker == "me" {
                transcript.segments[i].speaker = you
            }
            transcript.mic = you
        }
        // Here only when there is none that reads (`transcribed`); one that
        // doesn't is kept beside it, never written over.
        let existing = dir.appendingPathComponent("transcript.json")
        if FileManager.default.fileExists(atPath: existing.path) { try SetAside.keep(existing, "corrupt") }
        // Before the transcript, which marks the session done: timings that
        // fail to write cost the exports their exact cues, never the transcript.
        do {
            try WordTimings(entries: timings).write(to: dir)
        } catch {
            log(dir, "word timings not written (exports will estimate cue times): \(error)")
        }
        try transcript.write(to: dir)
        SpeakerSuggestions.applyAutomatic(in: dir)
        log(dir, "done — \(merged.count) segments")
        return merged.count
    }

    /// Whether a transcript gets its "Transcript ready" and its automatic
    /// summary: not one with nothing said, which has nothing to read or sum up.
    static func followsUp(segments: Int) -> Bool { segments > 0 }

    /// Marks a session whose tracks are all missing or unreadable
    /// (`NothingTranscribed.forGood`). The launch scan leaves it alone, so it
    /// is not failed again, with a banner, at every launch; Retry still queues
    /// it, and the next attempt removes the mark.
    static let untranscribable = ".untranscribable"

    /// A transcript was written, but at least one track failed to transcribe
    /// (`segments`): that track's words exist only as audio. Removed by a
    /// later transcription where every track worked.
    static let trackFailedMarker = ".track-failed"

    /// Every track failed, or none was there, or one failed and the rest held
    /// no speech: nothing was transcribed, which is not the same as nobody
    /// speaking. Thrown, so the session shows as failed and can be retried,
    /// rather than saved as an empty transcript.
    struct NothingTranscribed: Error, CustomStringConvertible {
        var description = "no track could be transcribed"
        /// Every track is missing or cannot be opened as audio, so no later
        /// attempt can do better (`untranscribable`). Not an engine that threw
        /// on a readable track, which may be the engine's fault, not the audio's.
        var forGood = false
    }

    static func exists(_ dir: URL) -> Bool { FileManager.default.fileExists(atPath: dir.path) }

    /// Whether the file's bytes can be read, whatever they are.
    static func bytesRead(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do {
            _ = try handle.read(upToCount: 4096)
            return true
        } catch {
            return false
        }
    }

    /// Diarize the system track first (when enabled and present) so its
    /// segments carry speaker labels during merging. Failure degrades to
    /// the plain "them" label rather than failing the transcript.
    private func diarize(_ dir: URL, _ meta: SessionMeta) async -> SpeakerLabeler? {
        var labeler: SpeakerLabeler?
        if Config.diarizationEnabled(),
            let systemTrack = meta.tracks.first(where: { $0.speaker == "them" })
        {
            let audio = dir.appendingPathComponent(systemTrack.file)
            if FileManager.default.fileExists(atPath: audio.path) {
                do {
                    log(dir, "diarizing \(systemTrack.file)")
                    let diarizer =
                        self.diarizer
                        ?? SpeakerDiarizer(
                            threshold: Config.diarizationThreshold()
                                ?? SpeakerDiarizer.meetingThreshold)
                    self.diarizer = diarizer
                    let result = try await diarizer.diarize(audio)
                    let (built, noted) = await Self.matchVoices(result)
                    try built.writeSidecar(to: dir)
                    labeler = built
                    log(dir, "diarization: \(built.labelSummary)")
                    switch noted {
                    case .success:
                        log(dir, "voice profiles: noted \(built.known.sorted().joined(separator: ", ")) as heard")
                    case .failure(let error):
                        log(dir, "voice profiles: couldn’t note who was heard: \(error)")
                    case nil:
                        break
                    }
                } catch {
                    log(dir, "diarization failed (continuing with plain labels): \(error)")
                }
            }
        }
        return labeler
    }

    /// The diarized voices named from the registry, and when each known one
    /// was last heard noted in it (nil when none was known). On the main
    /// actor, where naming and the Speakers sheet change the voice file too:
    /// each reads it whole and writes it back, and two at once lost one's
    /// change — a voice forgotten that moment came back.
    @MainActor
    static func matchVoices(_ result: SpeakerDiarizer.Result) -> (labeler: SpeakerLabeler, noted: Result<Void, Error>?) {
        var registry = SpeakerRegistry()
        let labeler = SpeakerLabeler(result: result, registry: registry)
        return (labeler, labeler.known.isEmpty ? nil : Result {
            try SpeakerStoreLock.with { try registry.heard(labeler.known) }
        })
    }

    /// Each track transcribed and shifted by its start offset, merged by
    /// time. One bad track (empty, truncated) costs only its own part; no
    /// track at all throws `NothingTranscribed`, and so does a failed track
    /// beside ones with no speech — an in-person meeting's silent system
    /// track must not turn a microphone that failed into "Nothing was said".
    /// Tracks that all transcribed and held no speech make a valid transcript
    /// with no segments.
    static func segments(
        of meta: SessionMeta, in dir: URL, engine: TranscriptionEngine, labeler: SpeakerLabeler?
    ) async throws -> [Transcript.Segment] {
        var words: [WordTimings.Entry] = []
        return try await segments(of: meta, in: dir, engine: engine, labeler: labeler, words: &words)
    }

    /// The same, and each segment's word timings on the transcript's clock
    /// into `words` (`WordTimings`), for the engines that give them.
    static func segments(
        of meta: SessionMeta, in dir: URL, engine: TranscriptionEngine, labeler: SpeakerLabeler?,
        words: inout [WordTimings.Entry]
    ) async throws -> [Transcript.Segment] {
        var merged: [Transcript.Segment] = []
        var transcribed = 0, failed = 0, unreadable = 0
        for track in meta.tracks {
            let audio = dir.appendingPathComponent(track.file)
            guard FileManager.default.fileExists(atPath: audio.path) else {
                appendLog(dir, "skipping missing track \(track.file)")
                unreadable += 1
                continue
            }
            // Too short to hold a word — a recording stopped, or killed, as
            // it began — is a track with nobody speaking, not a failure:
            // the engine refuses anything under 0.3 s, and the session would
            // fail again at every launch.
            let file = try? AVAudioFile(forReading: audio)
            if let file, Double(file.length) < file.fileFormat.sampleRate * ASRConstants.minimumAudioDurationSeconds {
                appendLog(dir, "\(track.file) is too short to hold speech")
                transcribed += 1
                continue
            }
            appendLog(dir, "transcribing \(track.file) (\(engine.name))")
            let segments: [TranscriptSegment]
            do {
                segments = try await engine.transcribe(audio)
            } catch {
                appendLog(dir, "skipping \(track.file): \(error)")
                failed += 1
                // Not audio, or a header no length can be worked out from
                // (0 Hz): no later attempt reads it either. Not a file that
                // can't be read at all — evicted by iCloud or Dropbox, on a
                // network volume that went away, not allowed: that one waits.
                if file?.holdsAudio != true, Self.bytesRead(audio) { unreadable += 1 }
                continue
            }
            transcribed += 1
            let offset = TimeInterval(track.offsetMs) / 1000
            func ms(_ seconds: TimeInterval) -> Int { Int((seconds + offset) * 1000) }
            for seg in segments where !seg.words.isEmpty {
                words.append(WordTimings.Entry(
                    startMs: ms(seg.start), endMs: ms(seg.end),
                    words: seg.words.map { WordTimings.Word(text: $0.text, startMs: ms($0.start), endMs: ms($0.end)) }))
            }
            merged += segments.map { seg in
                let speaker: String
                // An untimed block (an oMLX that sent no segments) spans the
                // whole track: whichever voice talked most would get all of it.
                if track.speaker == "them", seg.timed, let labeler {
                    speaker = labeler.label(start: seg.start, end: seg.end) ?? track.speaker
                } else {
                    speaker = track.speaker
                }
                return Transcript.Segment(
                    speaker: speaker,
                    start_ms: Int((seg.start + offset) * 1000),
                    end_ms: Int((seg.end + offset) * 1000),
                    text: seg.text
                )
            }
        }
        guard transcribed > 0 else { throw NothingTranscribed(forGood: unreadable == meta.tracks.count) }
        guard failed == 0 || !merged.isEmpty else {
            throw NothingTranscribed(description: "a track could not be transcribed, and the rest held no speech")
        }
        // A transcript can be written while a track failed: the other side
        // of the meeting is then only in its audio, which audio cleanup must
        // never take (`AudioCleanup.eligible`).
        let marker = dir.appendingPathComponent(trackFailedMarker)
        if failed > 0 {
            try? Data("\(failed) track(s) not transcribed\n".utf8).write(to: marker)
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
        return merged.sorted { $0.start_ms < $1.start_ms }
    }

    /// A dropped voice note: Output/<name>.txt and the audio into Done, or an
    /// .error.txt and the audio into Done/failed. A missing speech model is a
    /// failure like any other here, and the report says to install it: a note
    /// left in the Inbox is not looked at again until Meetfacts restarts, so
    /// it would sit there with nothing saying why.
    private func transcribeVoiceNote(_ file: URL) async {
        publish(.transcribing(title: file.lastPathComponent, queued: queue.count))
        let outcome = await VoiceNotes.process(
            file, in: VoiceNoteFolders(inboxFile: file), markdown: Config.voiceNotesMarkdown()
        ) { [self] audio in
            let engine = try await self.preparedEngine()
            return try await engine.transcribe(audio)
        }
        switch outcome {
        case .transcribed(let output, _):
            notifyUser(title: "Meetfacts — Voice note transcribed", body: output.lastPathComponent)
        case .failed(let report, _):
            // Not a session, so nothing for Retry to queue: the report beside
            // the note says why, and the notification opens it.
            lastFailure = (nil, file.lastPathComponent)
            lastFailureWasModels = false
            notifyUser(
                title: "Meetfacts — Voice note not transcribed",
                body: "\(file.lastPathComponent). Click to see why.",
                userInfo: [Notifications.linkKey: report.absoluteString])
        }
    }

    private func preparedEngine() async throws -> TranscriptionEngine {
        if let engine { return engine }
        let configured = Config.transcriptionEngine()
        publish(.preparingModel)
        if configured == "omlx" {
            // The server transcribes; nothing is downloaded or held here.
            let engine = OMLXSpeechEngine(requested: Config.transcriptionModel() ?? "")
            try await engine.prepare()
            self.engine = engine
            return engine
        }
        let version = ParakeetEngine.version(forConfigured: configured)
        if version == nil {
            logError(Data(
                "warning: unknown transcription engine \"\(configured)\" — using parakeet\n".utf8
            ))
        }
        let engine = ParakeetEngine(version: version ?? .v3)
        try await engine.prepare()
        self.engine = engine
        return engine
    }

    /// The meeting to every export destination that takes it automatically
    /// (Settings › Export), after its summary. Off the queue: a slow webhook
    /// must not hold up the next transcription.
    private func sendOn(_ dir: URL) {
        Task.detached { await Exports.automatic(dir) }
    }

    /// Fires the configured on_stop shell command with the session directory
    /// as its sole argument, after the transcript exists (or immediately after
    /// recording when transcription is disabled).
    private func runHook(for dir: URL) {
        guard let cmd = Config.onStop() else { return }
        let task = Process()
        task.launchPath = "/bin/sh"
        task.arguments = ["-c", "\(cmd) \"$0\"", dir.path]
        do {
            try task.run()
        } catch {
            log(dir, "on_stop hook failed to launch: \(error)")
        }
    }

    private func log(_ dir: URL, _ message: String) { Self.appendLog(dir, message) }

    /// A line in the session's transcribe.log.
    static func appendLog(_ dir: URL, _ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let url = dir.appendingPathComponent("transcribe.log")
        // The throwing calls: the others raise an exception Swift can't
        // catch when the disk is full (`logError`). Nothing written where
        // the end can't be found: opened at its start, it would go over the log.
        if let handle = FileHandle(forWritingAtPath: url.path) {
            guard (try? handle.seekToEnd()) != nil else { try? handle.close(); return }
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func publish(_ status: Status) {
        statusHandler?(status)
    }
}

/// The slice of meta.json the coordinator needs: which files exist, who they
/// represent, and how far each track started after the earliest one. Shared
/// with `meetfacts speakers redo`, which needs the same system-track lookup.
struct SessionMeta {
    struct Track {
        let file: String
        let speaker: String
        let offsetMs: Int
    }

    let tracks: [Track]
    /// Where the recording was paused. The tracks hold no gap there, so one
    /// start offset each still lines them up after every pause.
    var pauses: [Transcript.Pause] = []

    enum MetaError: Error, CustomStringConvertible {
        case unreadable(URL)
        case unsafeTrackName(String)

        var description: String {
            switch self {
            case .unreadable(let url): return "can't parse \(url.path)"
            case .unsafeTrackName(let name):
                return "meta.json names a track outside the session: \(name)"
            }
        }
    }

    /// Track filenames must stay inside the session folder. They are written by
    /// meetfacts itself, but resumePending adopts any folder carrying a meta.json —
    /// if the recordings root is ever synced or shared, this is the boundary.
    private static func validated(_ name: String) throws -> String {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            throw MetaError.unsafeTrackName(name)
        }
        return name
    }

    static func read(from dir: URL) throws -> SessionMeta {
        try read(MetaReads().json(dir), at: dir)
    }

    /// From meta.json already read (`MetaReads`), nil when it couldn't be.
    static func read(_ json: [String: Any]?, at dir: URL) throws -> SessionMeta {
        let url = dir.appendingPathComponent("meta.json")
        guard let json, let files = json["files"] as? [String: String] else { throw MetaError.unreadable(url) }

        // Sessions recorded before offsets were captured default to 0 —
        // tracks start within tens of milliseconds of each other anyway.
        let offsets = json["start_offset_ms"] as? [String: Int] ?? [:]
        var tracks: [Track] = []
        if let mic = files["mic"] {
            tracks.append(
                Track(file: try validated(mic), speaker: "me", offsetMs: offsets["mic"] ?? 0))
        }
        if let system = files["system"] {
            tracks.append(
                Track(
                    file: try validated(system), speaker: "them",
                    offsetMs: offsets["system"] ?? 0))
        }
        let pauses = (json["pauses"] as? [[String: Any]] ?? []).compactMap { pause -> Transcript.Pause? in
            guard let at = pause["at_ms"] as? Int, let wall = pause["wall_seconds"] as? Int else { return nil }
            return Transcript.Pause(at_ms: at, wall_seconds: wall)
        }
        return SessionMeta(tracks: tracks, pauses: pauses)
    }
}

/// Each session folder's meta.json, read and parsed at most once for a
/// whole launch scan (`resumePending`): read again by each of its passes,
/// 5,000 sessions took 570 ms. Not shared between threads.
final class MetaReads {
    private var parsed: [String: [String: Any]?] = [:]
    /// Files read so far, for the selftest.
    private(set) var reads = 0

    func json(_ dir: URL) -> [String: Any]? {
        let key = TranscriptionCoordinator.key(dir)
        if let known = parsed[key] { return known }
        reads += 1
        let json = (try? Data(contentsOf: dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        parsed[key] = .some(json)
        return json
    }

    /// Written since: read again at the next ask.
    func forget(_ dir: URL) { parsed[TranscriptionCoordinator.key(dir)] = nil }
}

// Transcript moved to Transcription/Transcript.swift so `meetfacts speakers`
// can read and rewrite it.
