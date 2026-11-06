import FluidAudio
import Foundation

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

        /// By path, so a folder rebuilt from its name (a notification's
        /// Retry) matches the same folder listed with a trailing slash.
        static func == (a: Job, b: Job) -> Bool {
            switch (a, b) {
            case let (.session(x), .session(y)), let (.voiceNote(x), .voiceNote(y)): samePath(x, y)
            default: false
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
    /// Sessions only; a voice note has no row in the window.
    static func activity(queued: [URL], current: URL?, summarizing: Bool) -> [String: SessionActivity] {
        var out: [String: SessionActivity] = [:]
        for dir in queued { out[key(dir)] = .queued }
        if let current { out[key(current)] = summarizing ? .summarizing : .transcribing }
        return out
    }

    /// One spelling per session folder, however its URL was built (`samePath`).
    static func key(_ dir: URL) -> String { dir.standardizedFileURL.path }

    private func publishActivity() {
        let queued = queue.compactMap { if case .session(let dir) = $0 { dir } else { nil } }
        let now: URL? = if case .session(let dir)? = current { dir } else { nil }
        activityHandler?(Self.activity(queued: queued, current: now, summarizing: summarizing))
    }

    /// Queue a finished session. With transcription disabled in config, the
    /// on_stop hook still fires — it just gets an untranscribed folder.
    func enqueue(_ sessionDir: URL) {
        guard Config.transcriptionEnabled() else {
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

    /// Scan the recordings root for sessions that finished (meta.json exists)
    /// but were never transcribed. Folder names sort chronologically, so
    /// oldest-first is a name sort.
    func resumePending(root: URL) {
        guard Config.transcriptionEnabled() else { return }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) else { return }

        let fm = FileManager.default

        // A session killed mid-meeting has audio but no meta.json, since that
        // is only written on a clean stop. The tracks are LPCM and perfectly
        // readable, so rebuild the missing meta rather than stranding the
        // recording — an interrupted meeting is exactly when you still want
        // the transcript.
        for dir in entries where !fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path)
        {
            Self.recoverMeta(in: dir)
        }

        let pending = entries
            .filter {
                fm.fileExists(atPath: $0.appendingPathComponent("meta.json").path)
                    && !fm.fileExists(atPath: $0.appendingPathComponent("transcript.json").path)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for dir in pending where !queue.contains(.session(dir)) && current != .session(dir) {
            queue.append(.session(dir))
        }
        if !pending.isEmpty {
            FileHandle.standardError.write(Data(
                "resuming \(pending.count) untranscribed session(s)\n".utf8
            ))
            publishActivity()
        }
        drainIfIdle()
    }

    /// Write a meta.json for a session that never got one, using whatever
    /// tracks are on disk. Start offsets are unknown here — they are measured
    /// live during recording — so both are zero, which can misalign the two
    /// tracks slightly. A slightly skewed transcript beats none.
    static func recoverMeta(in dir: URL) {
        let fm = FileManager.default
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

        let iso = ISO8601DateFormatter()
        var meta: [String: Any] = [
            "started": iso.string(from: started),
            "ended": iso.string(from: ended),
            "duration_seconds": Int(ended.timeIntervalSince(started)),
            "files": files,
            "start_offset_ms": ["mic": 0, "system": 0],
            "recovered": true,
        ]
        meta["consent"] = Consent.stored(in: dir)
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: dir.appendingPathComponent("meta.json"))
        FileHandle.standardError.write(Data(
            "recovered interrupted session \(dir.lastPathComponent) — track offsets unknown\n"
                .utf8))
    }

    /// Generate a summary when one is wanted. Best-effort by design — a
    /// missing model or a model that answers badly is logged and moved past,
    /// because the transcript is the thing that matters.
    private func summarizeIfEnabled(_ dir: URL) async {
        // Summarizer refuses without a licence anyway; stopping here keeps a
        // predictable failure out of every transcript's log.
        guard ProFeature.autoSummary.isActive() else { return }
        summarizing = true
        publishActivity()
        // Said by the job's end, a moment later: published here, it would
        // flash "transcribing" between the summary and idle.
        defer { summarizing = false }
        do {
            let summary = try await Summarizer.summarize(session: dir)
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
            }
            let title = SessionStore.load(dir: dir).title
            publish(.transcribing(title: title, queued: queue.count))
            do {
                try await transcribe(dir)
                // After the transcript, never instead of it: a summary that
                // fails must not cost you the record it was made from.
                await summarizeIfEnabled(dir)
                // Read again: a summary can have named the session.
                notifyUser(
                    title: "Meetfacts — Transcript ready", body: SessionStore.load(dir: dir).title,
                    userInfo: [Notifications.sessionKey: dir.lastPathComponent])
                runHook(for: dir)
            } catch let problem as LocalModelProblem {
                // The recording stays exactly where it is. With no
                // transcript beside it, `resumePending` picks it up again the
                // next time Meetfacts starts, or as soon as Settings › Models
                // installs them.
                log(dir, "not transcribed: \(problem)")
                lastFailure = (dir, title)
                // Once per batch: every recording waiting behind this one
                // is about to fail for the same reason.
                if !lastFailureWasModels {
                    notifyUser(
                        title: "Meetfacts — Speech model needed",
                        body: "\(title) is kept, not transcribed. Install the model under "
                            + "Settings › Models; it is transcribed once it’s there.",
                        userInfo: [Notifications.linkKey: AppLink.models])
                }
                lastFailureWasModels = true
            } catch {
                log(dir, "transcription failed: \(error)")
                lastFailure = (dir, title)
                lastFailureWasModels = false
                notifyUser(
                    title: "Meetfacts — Transcription failed",
                    body: "\(title). The recording is kept.",
                    category: Notifications.TranscriptionFailed.category,
                    userInfo: [Notifications.sessionKey: dir.lastPathComponent])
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

    private func transcribe(_ dir: URL) async throws {
        let meta = try SessionMeta.read(from: dir)
        let engine = try await preparedEngine()

        // Diarize the system track first (when enabled and present) so its
        // segments carry speaker labels during merging. Failure degrades to
        // the plain "them" label rather than failing the transcript.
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
                    let built = SpeakerLabeler(result: result, registry: SpeakerRegistry())
                    try built.writeSidecar(to: dir)
                    labeler = built
                    log(dir, "diarization: \(built.labelSummary)")
                } catch {
                    log(dir, "diarization failed (continuing with plain labels): \(error)")
                }
            }
        }

        var merged: [Transcript.Segment] = []
        for track in meta.tracks {
            let audio = dir.appendingPathComponent(track.file)
            guard FileManager.default.fileExists(atPath: audio.path) else {
                log(dir, "skipping missing track \(track.file)")
                continue
            }
            log(dir, "transcribing \(track.file) (\(engine.name))")
            // One bad track (empty, truncated) shouldn't cost us the other's
            // transcript — log it and keep going.
            let segments: [TranscriptSegment]
            do {
                segments = try await engine.transcribe(audio)
            } catch {
                log(dir, "skipping \(track.file): \(error)")
                continue
            }
            let offset = TimeInterval(track.offsetMs) / 1000
            merged += segments.map { seg in
                let speaker: String
                if track.speaker == "them", let labeler {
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
        merged.sort { $0.start_ms < $1.start_ms }

        let transcript = Transcript(
            engine: engine.name,
            model: engine.model,
            created_at: ISO8601DateFormatter().string(from: Date()),
            segments: merged
        )
        try transcript.write(to: dir)
        log(dir, "done — \(merged.count) segments")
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
        let version = ParakeetEngine.version(forConfigured: configured)
        publish(.preparingModel)
        if version == nil {
            FileHandle.standardError.write(Data(
                "warning: unknown transcription engine \"\(configured)\" — using parakeet\n".utf8
            ))
        }
        let engine = ParakeetEngine(version: version ?? .v3)
        try await engine.prepare()
        self.engine = engine
        return engine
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

    private func log(_ dir: URL, _ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let url = dir.appendingPathComponent("transcribe.log")
        if let handle = FileHandle(forWritingAtPath: url.path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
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
        let url = dir.appendingPathComponent("meta.json")
        guard
            let data = try? Data(contentsOf: url),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let files = json["files"] as? [String: String]
        else { throw MetaError.unreadable(url) }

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
        return SessionMeta(tracks: tracks)
    }
}

// Transcript moved to Transcription/Transcript.swift so `meetfacts speakers`
// can read and rewrite it.
