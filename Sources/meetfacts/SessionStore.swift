import Foundation
import SwiftUI

/// A recorded session on disk, as the sessions window needs it.
///
/// Everything past `dir` is optional by design: a recording that was never
/// transcribed, or predates diarization, or was made before calendar lookup
/// existed, is still a session worth listing. The window degrades a row rather
/// than hiding it — a session you cannot find is worse than one with blanks.
struct Session: Identifiable, Equatable {
    /// The folder's name, kept rather than asked of the URL each time: the
    /// list compares and looks up ids thousands of times per update.
    let id: String
    let dir: URL
    let started: Date?
    let duration: TimeInterval?
    /// From meeting.json, when the recording had calendar or app context.
    let meeting: MeetingContext?

    let hasTranscript: Bool
    let hasSummary: Bool
    let hasSpeakers: Bool

    /// A name typed by the user, from `name.txt` beside the audio.
    ///
    /// A file in the session folder rather than a preferences key, so the
    /// name travels with the recording — copied to another Mac, restored from
    /// a backup, or read by anything else, it is still called what you called
    /// it.
    var name: String? = nil

    /// A transcript was written and there are no words in it: nobody spoke,
    /// or nothing reached the microphone. Transcribing it again would only
    /// write the same empty file.
    var nothingSaid = false

    /// The last line of transcribe.log, read only for a session with no
    /// transcript: it is what tells a failed run from one never tried.
    var logTail: String? = nil

    /// The summary's own title ("Vertragsabwicklung und Orderform-PDF"),
    /// named before an app's "WhatsApp call", as HoldFn on the iPhone does.
    var summaryTitle: String? = nil

    /// The memberwise initializer, written out only to keep `id`.
    init(
        dir: URL, started: Date?, duration: TimeInterval?, meeting: MeetingContext?,
        hasTranscript: Bool, hasSummary: Bool, hasSpeakers: Bool,
        name: String? = nil, nothingSaid: Bool = false, logTail: String? = nil, summaryTitle: String? = nil
    ) {
        // Native: as bridged from the URL, every hash and comparison of it
        // went character by character through NSString.
        var id = dir.lastPathComponent
        id.makeContiguousUTF8()
        self.id = id
        self.dir = dir
        self.started = started
        self.duration = duration
        self.meeting = meeting
        self.hasTranscript = hasTranscript
        self.hasSummary = hasSummary
        self.hasSpeakers = hasSpeakers
        self.name = name
        self.nothingSaid = nothingSaid
        self.logTail = logTail
        self.summaryTitle = summaryTitle
    }

    /// When this was recorded. meta.json is authoritative; the folder name is
    /// itself a timestamp, so a session whose meta is missing or unreadable
    /// still sorts and groups correctly.
    var date: Date? { started ?? SessionStore.date(fromFolderName: dir.lastPathComponent) }

    /// Next to nothing recorded outside its pauses, which `duration_seconds`
    /// leaves out. Pauses and no words then mean it was paused throughout;
    /// with an hour recorded besides, nothing reached the microphone.
    var pausedThroughout: Bool { (duration ?? 0) < 2 }

    /// The record's name, for the title bar.
    ///
    /// `2026.09.15-1432` is a directory name, not a title. Most sessions have
    /// no calendar event, so the fallback is the name people actually read —
    /// and a bare time of day does not name anything either.
    var title: String { name ?? derivedTitle }

    /// What this would be called with no name typed.
    ///
    /// Kept separate so the rename field can show it as the placeholder:
    /// clearing the field has to show what clearing it gets you.
    var derivedTitle: String {
        if let named = meetingName { return named }
        if let date { return date.formatted(date: .abbreviated, time: .shortened) }
        return dir.lastPathComponent
    }

    /// The same name in the sidebar, where the section heading already carries
    /// the month and year and repeating them in every row is noise.
    var listTitle: String {
        if let name { return name }
        if let named = meetingName { return named }
        guard let date else { return dir.lastPathComponent }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            + ", " + date.formatted(date: .omitted, time: .shortened)
    }

    /// The name that came from the calendar or the app that was running.
    /// Internal rather than private: auto-naming has to know whether there is
    /// already something better than a date.
    var meetingName: String? {
        if let t = meeting?.title, !t.isEmpty { return t }
        if let t = summaryTitle { return t }
        if let p = meeting?.platform, !p.isEmpty { return "\(p) call" }
        return nil
    }

    /// Names worth offering when labelling this session's speakers.
    var speakerCandidates: [String] { meeting?.speakerCandidates ?? [] }

    /// True when the title is only the date it was recorded.
    var isTitledByDate: Bool { name == nil && meetingName == nil && date != nil }

    /// The line under the document title: date, length, organizer.
    ///
    /// A session with no name is titled by its date already, so the line
    /// gives the weekday instead of saying the date a second time.
    var detailSubtitle: String {
        var parts: [String] = []
        if let date {
            parts.append(
                isTitledByDate
                    ? date.formatted(.dateTime.weekday(.wide))
                    : date.formatted(date: .abbreviated, time: .shortened))
        }
        if let d = duration { parts.append(Format.duration(d)) }
        if let organizer = meeting?.organizer, !organizer.isEmpty { parts.append(organizer) }
        return parts.joined(separator: " · ")
    }

    /// The sidebar row's second line. What the app is doing with the session
    /// wins over what the files say: a recording in progress has no duration
    /// and no transcript yet, and "Not transcribed" would be wrong.
    func rowSubtitle(activity: SessionActivity, mark: SessionMark? = nil) -> String {
        var parts: [String] = []
        if let d = duration { parts.append(Format.duration(d)) }
        if let busy = activity.rowLabel {
            parts.append(busy)
        } else if let mark {
            parts.append(mark.label)
        }
        if parts.isEmpty, let date {
            parts.append(date.formatted(date: .omitted, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    /// What the row marks about this session while the app is not busy
    /// with it. Only what the files and the app say: a failed run, missing
    /// models, a transcript with no words, a recording nobody queued.
    ///
    /// A speech model that is downloading is on its way, and the recording
    /// is transcribed the moment it lands: waiting, not something to do.
    func mark(
        activity: SessionActivity, modelsReady: Bool, modelDownloading: Bool = false, transcriptionOn: Bool
    ) -> SessionMark? {
        guard activity == .idle else { return nil }
        if hasTranscript { return nothingSaid ? .nothingSaid : nil }
        switch SessionStore.NoTranscript.reason(
            logTail: logTail, modelsReady: modelsReady, transcriptionEnabled: transcriptionOn)
        {
        case .off: return .audioOnly
        case .modelsMissing: return modelDownloading ? .waitingForModel : .needsModel
        case .failed: return .failed
        case .waiting: return .notTranscribed
        }
    }
}

/// A session's state at a glance, for its row and the library's Needs
/// Attention filter (interaction spec §4, status marks).
enum SessionMark: Equatable {
    case failed, needsModel, notTranscribed, nothingSaid
    /// Transcription is switched off: audio kept on purpose.
    case audioOnly
    /// The speech model it needs is downloading right now.
    case waitingForModel

    var label: String {
        switch self {
        case .failed: return "Failed"
        case .needsModel: return "Needs speech model"
        case .waitingForModel: return "Waiting for speech model"
        case .notTranscribed, .audioOnly: return "Not transcribed"
        case .nothingSaid: return "Nothing said"
        }
    }

    /// Beside the word, so the state is a shape as well as text.
    var symbol: String {
        switch self {
        case .failed: return "exclamationmark.triangle.fill"
        case .needsModel, .waitingForModel: return "arrow.down.circle"
        case .notTranscribed, .audioOnly: return "text.badge.xmark"
        case .nothingSaid: return "speaker.slash"
        }
    }

    /// Something to do about it. Audio kept with transcription off was a
    /// choice, not a problem, and a model on its way needs only waiting for.
    var needsAttention: Bool { self != .audioOnly && self != .waitingForModel }
}

extension SessionActivity {
    /// The word the sidebar shows while the app is busy with a session.
    var rowLabel: String? {
        switch self {
        case .idle: return nil
        case .recording: return "Recording…"
        case .queued: return "Queued"
        case .transcribing: return "Transcribing…"
        case .summarizing: return "Summarizing…"
        }
    }
}

/// A run of consecutive lines from one speaker.
///
/// Diarization emits a segment per utterance, so a conversation arrives as
/// hundreds of two-second fragments each restating who is talking. Reading
/// that is exhausting; merging a speaker's consecutive turns is how every
/// transcript and chat interface presents the same data.
struct TranscriptBlock: Identifiable, Equatable {
    let id: Int
    let speaker: String
    let startMs: Int
    let lines: [String]
    /// Which transcript segments this block was built from. Kept so a
    /// correction typed against the merged paragraph can be written back to
    /// the segments it actually came from.
    let segments: Range<Int>
    /// The pauses just before this paragraph, each shown as a line above it.
    var pausesBefore: [Transcript.Pause] = []

    var text: String { lines.joined(separator: " ") }
}

/// Sessions under one heading in the sidebar.
struct SessionGroup: Identifiable {
    var id: String { title }
    let title: String
    let sessions: [Session]
}

/// How the sidebar is ordered.
enum SessionSort: String, CaseIterable, Identifiable {
    case newest, oldest, longest

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newest: return "Newest First"
        case .oldest: return "Oldest First"
        case .longest: return "Longest First"
        }
    }

    var symbol: String {
        switch self {
        case .newest: return "arrow.down"
        case .oldest: return "arrow.up"
        case .longest: return "clock"
        }
    }
}

/// Reads sessions out of the recordings directory.
///
/// Listing reads only meta.json and meeting.json — both tiny. Transcripts run
/// to megabytes, so they are loaded for the selected session and not before.
enum SessionStore {
    static func list(root: URL = Config.resolveRoot(cliOverride: nil)) -> [Session] {
        let dirs = folders(in: root)
        guard !dirs.isEmpty else { return [] }
        // Side by side: each folder is a few small reads of its own, and a
        // thousand of them one after another took a fifth of a second.
        let loaded = [Session](unsafeUninitializedCapacity: dirs.count) { buffer, count in
            nonisolated(unsafe) let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: dirs.count) { (base + $0).initialize(to: load(dir: dirs[$0])) }
            count = dirs.count
        }
        // Folder names are zero-padded timestamps, so lexical order is
        // chronological — and it still sorts sessions whose meta.json is
        // missing or unreadable.
        return loaded.sorted { $0.id > $1.id }
    }

    /// The session folders under `root`, unread: what is there, for a
    /// re-read that only wants to know what came or went.
    static func folders(in root: URL) -> [URL] {
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    /// Move a session to the Trash.
    ///
    /// Deliberately the Trash and not `removeItem`. This is a recording of a
    /// conversation that cannot be made again — the one deletion in this app
    /// where being wrong is unrecoverable — so it goes somewhere the user can
    /// get it back from, and macOS shows it in the place they already know to
    /// look.
    static func trash(_ session: Session) throws {
        try FileManager.default.trashItem(at: session.dir, resultingItemURL: nil)
    }

    static func load(dir: URL) -> Session {
        tighten(dir)
        let fm = FileManager.default
        func exists(_ name: String) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent(name).path)
        }

        var started: Date?
        var duration: TimeInterval?
        if let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
            let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let s = meta["started"] as? String {
                started = isoDates.date(from: s)
            }
            duration = recordedLength(meta["duration_seconds"])
        }

        let hasTranscript = exists("transcript.json")
        return Session(
            dir: dir,
            started: started,
            duration: duration,
            meeting: meeting(in: dir),
            hasTranscript: hasTranscript,
            hasSummary: exists("summary.json"),
            hasSpeakers: exists("speakers.json"),
            name: name(in: dir),
            nothingSaid: hasTranscript && saysNothing(dir),
            logTail: hasTranscript ? nil : NoTranscript.logTail(in: dir),
            summaryTitle: storedSummaryTitle(in: dir)
        )
    }

    /// summary.json's `title`, read without decoding the whole summary.
    static func storedSummaryTitle(in dir: URL) -> String? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("summary.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    /// A session folder from before they were made owner-only (0700,
    /// `RecordingSession`), tightened as it is listed or opened: the meeting
    /// inside is no other account's to read. Only a real folder named as a
    /// session; never what a link points at, nor the recordings folder.
    static func tighten(_ dir: URL) {
        var info = stat()
        guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 != 0,
            info.st_uid == getuid(), date(fromFolderName: dir.lastPathComponent) != nil
        else { return }
        guard chmod(dir.path, info.st_mode & ~0o077) == 0 else { return }
        logError(Data("made \(dir.lastPathComponent) owner-only, as recordings are now\n".utf8))
    }

    /// One of each for every folder, rather than one per read: making a
    /// formatter or decoder costs more than the small file it reads. Both
    /// are safe to share between threads.
    nonisolated(unsafe) private static let isoDates = ISO8601DateFormatter()
    private static let isoDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// meta.json's length, if it could be one: finite, not negative, and
    /// under about thirty years. A damaged or hand-edited file said 1e20,
    /// and turning that into a whole number of seconds crashed the library.
    static func recordedLength(_ value: Any?) -> TimeInterval? {
        guard let seconds = value as? Double, seconds.isFinite, (0..<1e9).contains(seconds) else { return nil }
        return seconds
    }

    /// True for a transcript.json with no words in it. Listing reads no
    /// transcripts, so only a small file is opened: an empty one is a few
    /// hundred bytes, and one that big always holds something.
    static func saysNothing(_ dir: URL) -> Bool {
        let url = dir.appendingPathComponent("transcript.json")
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 16_384,
            let transcript = transcript(in: dir)
        else { return false }
        return blocks(from: transcript.segments).isEmpty
    }

    static func nameURL(in dir: URL) -> URL { dir.appendingPathComponent("name.txt") }

    static func name(in dir: URL) -> String? {
        guard let data = try? Data(contentsOf: nameURL(in: dir)),
            let text = String(data: data, encoding: .utf8)
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Name a session. An empty name removes the file, so the session goes
    /// back to being called after its meeting or its date rather than being
    /// stuck with a blank title.
    static func rename(_ session: Session, to name: String) throws {
        let url = nameURL(in: session.dir)
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        try Data(wanted.utf8).write(to: url, options: .atomic)
    }

    static func meeting(in dir: URL) -> MeetingContext? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meeting.json")) else {
            return nil
        }
        return try? isoDecoder.decode(MeetingContext.self, from: data)
    }

    static func summary(in dir: URL) -> MeetingSummary? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("summary.json")) else {
            return nil
        }
        return try? isoDecoder.decode(MeetingSummary.self, from: data)
    }

    /// For showing and searching; never written back (`Transcript.read`).
    static func transcript(in dir: URL) -> Transcript? {
        try? Transcript.read(from: dir, rewriting: false)
    }

    /// The session's transcript in its Markdown rendering (`transcript.md`),
    /// headed with the session's current title. Falls back to `transcript.md`
    /// on disk if `transcript.json` cannot be read.
    static func transcriptMarkdown(for session: Session) -> String? {
        if let transcript = transcript(in: session.dir) {
            return transcript.rendered(title: session.title)
        }
        return try? String(
            contentsOf: session.dir.appendingPathComponent("transcript.md"), encoding: .utf8)
    }

    /// Speaker labels present in this session, each with a sample line — the
    /// only way to tell "them 2" from "them 3" is to read something they said.
    static func speakers(in dir: URL) -> [(label: String, sample: String)] {
        guard let speakers = SessionSpeakers.read(from: dir) else { return [] }
        let segments = transcript(in: dir)?.segments ?? []
        return speakers.speakers.map { entry in
            let sample =
                segments.first { $0.speaker == entry.label && $0.text.count > 12 }?.text
                ?? segments.first { $0.speaker == entry.label }?.text
                ?? ""
            return (entry.label, sample)
        }
    }

    /// The heading for summary.md, which is what the window calls the session
    /// — so renaming a session renames its summary too rather than leaving a
    /// document titled after a folder.
    static func summaryTitle(in dir: URL) -> String { load(dir: dir).title }

    /// Tick an action item off, or back on.
    ///
    /// Written into the session's own summary.json rather than a central
    /// list. The item came out of that meeting and belongs with it: a tracker
    /// kept somewhere else outlives the recording it refers to, and then
    /// nobody can tell what the line meant.
    ///
    /// `task` is the item as the list showed it. A summary written again
    /// since may hold another item at `index`, and ticking that ticks
    /// something nobody did: then nothing is written, and this throws
    /// `ActionItemChanged` for the list to be read again.
    static func setActionItem(at index: Int, task: String, done: Bool, in dir: URL) throws {
        guard var summary = summary(in: dir), summary.actionItems.indices.contains(index),
            summary.actionItems[index].task == task
        else { throw ActionItemChanged() }
        summary.actionItems[index].done = done
        // Tick it in Reminders too, when it was pushed there. One direction
        // only — Meetfacts never reads Reminders back.
        RemindersExport.complete(summary.actionItems[index], done: done)
        try summary.write(to: dir, title: summaryTitle(in: dir))
    }

    /// The item ticked is not where the list said it was.
    struct ActionItemChanged: Error {}

    /// One action item, and the recording it came out of.
    struct TrackedAction: Identifiable {
        let session: Session
        /// Position in that summary's list, which is what identifies it —
        /// the text is not unique and can be the same in two meetings.
        let index: Int
        let item: MeetingSummary.ActionItem

        var id: String { "\(session.id)#\(index)" }
    }

    /// Every action item across the given sessions, newest recording first.
    ///
    /// Reads summary.json per session, which is small; transcripts are not
    /// touched. Sessions without a summary simply contribute nothing.
    static func actionItems(in sessions: [Session], includingDone: Bool = false)
        -> [TrackedAction]
    {
        sessions.flatMap { session -> [TrackedAction] in
            guard session.hasSummary, let summary = summary(in: session.dir) else { return [] }
            return summary.actionItems.enumerated().compactMap { index, item in
                guard includingDone || !item.done else { return nil }
                return TrackedAction(session: session, index: index, item: item)
            }
        }
    }

    /// Merge each speaker's consecutive segments into one block. A pause
    /// ends a block and goes with the next (`pausesBefore`), as the
    /// Markdown has it (`Transcript.rendered`).
    static func blocks(from segments: [Transcript.Segment], pauses: [Transcript.Pause] = []) -> [TranscriptBlock] {
        var out: [TranscriptBlock] = []
        var pauses = pauses[...]
        for (index, segment) in segments.enumerated() {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let before = pauses.prefix { $0.at_ms <= segment.start_ms }
            pauses.removeFirst(before.count)
            if before.isEmpty, let last = out.last, last.speaker == segment.speaker {
                out[out.count - 1] = TranscriptBlock(
                    id: last.id, speaker: last.speaker, startMs: last.startMs,
                    lines: last.lines + [text],
                    segments: last.segments.lowerBound..<(index + 1), pausesBefore: last.pausesBefore)
            } else {
                out.append(
                    TranscriptBlock(
                        id: out.count, speaker: segment.speaker, startMs: segment.start_ms,
                        lines: [text], segments: index..<(index + 1), pausesBefore: Array(before)))
            }
        }
        return out
    }

    /// Replace a block's text with a correction.
    ///
    /// Transcription gets names, jargon and numbers wrong, and a transcript
    /// nobody can fix is one nobody fully trusts. The segments the block was
    /// built from collapse into one covering the same span: their individual
    /// boundaries were a property of how the model chunked the audio, not
    /// anything a reader chose, and preserving them would mean guessing which
    /// edited words belong to which fragment.
    ///
    /// `block` is the paragraph as it was when editing began. Its segment
    /// range is only an address, and addresses move: a merge relabels, an
    /// earlier correction collapses segments. So the file is checked first —
    /// the same speaker and the same words at that range — and anything else
    /// throws rather than writing the correction over whatever is there now.
    static func correct(_ block: TranscriptBlock, to text: String, in dir: URL) throws {
        var transcript = try Transcript.read(from: dir)
        let range = block.segments
        guard range.lowerBound >= 0, range.upperBound <= transcript.segments.count,
            !range.isEmpty
        else { throw CorrectionError.transcriptChanged }
        // The words that make up the paragraph, as `blocks(from:)` joins them.
        let spoken = transcript.segments[range].filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard spoken.allSatisfy({ $0.speaker == block.speaker }),
            spoken.map({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
                .joined(separator: " ") == block.text
        else { throw CorrectionError.transcriptChanged }

        let first = transcript.segments[range.lowerBound]
        let last = transcript.segments[range.upperBound - 1]
        let replacement = Transcript.Segment(
            speaker: first.speaker,
            start_ms: first.start_ms,
            end_ms: last.end_ms,
            text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        transcript.segments.replaceSubrange(range, with: [replacement])
        try transcript.write(to: dir)
    }

    enum CorrectionError: Error {
        /// The paragraph being edited is no longer where it was in the file.
        case transcriptChanged
    }

    /// What to tell someone whose correction did not save. Their text stays
    /// in the editor either way; this says why, and that nothing changed.
    static func correctionFailure(_ error: Error) -> String {
        if case CorrectionError.transcriptChanged = error {
            return "The transcript changed while you were editing, so this correction was not saved. "
                + "Copy your text, cancel, and edit the paragraph again."
        }
        return "This correction could not be saved, and the transcript still has the old wording. "
            + "Your text is still here; try Save again."
    }

    /// What to say when renaming or merging a speaker fails, as a sentence
    /// rather than the error's debug text. Both write the transcript last,
    /// so whatever failed, the transcript on disk is as it was.
    static func speakerChangeFailure(_ error: Error, speaker: String, merging: Bool) -> String {
        if case SpeakerNaming.NamingError.unknownLabel = error {
            return "“\(speaker)” is no longer in this transcript; it may have been renamed or "
                + "merged in the meantime. Close this and try again."
        }
        return (merging
            ? "These speakers could not be merged, and the transcript is unchanged."
            : "The name could not be saved, and the transcript is unchanged.")
            + " Try again; if it keeps failing, check that the session’s folder still exists."
    }

    /// The paragraph ⌘E corrects when the pointer is not on one.
    ///
    /// A paragraph with keyboard focus, then the one under the pointer, then
    /// the current search match. Failing those, the one being played — but
    /// only once something has played; a player parked at 0:00 says nothing
    /// about where you are reading — and otherwise the first one on screen.
    static func paragraphToEdit(
        in blocks: [TranscriptBlock], focused: Int?, hovered: Int?, match: Int?,
        playheadMs: Int?, visible: Set<Int>
    ) -> Int? {
        if let id = focused ?? hovered ?? match { return id }
        if let playheadMs, let playing = blocks.last(where: { $0.startMs <= playheadMs }) {
            return playing.id
        }
        return blocks.first { visible.contains($0.id) }?.id ?? blocks.first?.id
    }

    /// "Covers the first 9 of 47 min", under the summary pill when the
    /// engine read only part of the meeting. Rounded down, so it never
    /// claims more than was read.
    static func coverageText(_ coverage: MeetingSummary.Coverage) -> String {
        let total = max(1, Int((Double(coverage.totalSeconds) / 60).rounded()))
        let covered = coverage.coveredSeconds / 60
        guard covered > 0 else { return "Covers less than the first minute of \(total) min" }
        return "Covers the first \(min(covered, total)) of \(total) min"
    }

    /// The pill over a summary: where it was written, then by what. "Local"
    /// only for one written on this Mac (`MeetingSummary.ranOn`).
    static func provenance(engine: String, ranOn: String?) -> String {
        let place = ranOn.map { "Written on \($0)" } ?? "Local summary"
        return engine.isEmpty ? place : "\(place) · \(engine)"
    }

    /// The machine summaries are sent to when it is not this one: the oMLX
    /// server, unless Apple's on-device model is pinned. The same test
    /// Settings › Summaries applies to the address (`ModelList`).
    static func summaryHost(
        choice: String? = Config.summaryModelChoice(), host: URL = OMLXEngine(model: "").host
    ) -> String? {
        guard choice != Summarizer.appleChoice, !OMLXEngine.isLoopback(host.host()) else { return nil }
        return host.host() ?? host.absoluteString
    }

    /// A summary that did not get written, as a sentence that says what to
    /// do. Never the error's debug text.
    static func summaryFailure(_ error: Error) -> String {
        switch error as? SummaryError {
        case .needsPro?:
            return "Summaries are part of Meetfacts Pro, so nothing was written."
        case .unavailable(let why)? where !why.isEmpty:
            // Already sentences, one per line, naming each model and why it
            // could not run (`Summarizer.noEngine`). The reason is the useful
            // part; the banner wants it as one paragraph.
            return why.split(separator: "\n").joined(separator: " ")
        case .badResponse?:
            return "The model’s reply could not be read, so the summary was not written. "
                + "Try again; another model in Settings › Summaries may do better."
        default:
            if let said = (error as? LocalizedError)?.errorDescription, !said.isEmpty { return said }
            return "The summary could not be written. The transcript and any earlier summary "
                + "are unchanged; try again."
        }
    }

    /// Distinct speakers in reading order, for the bar above the transcript.
    static func speakerOrder(in blocks: [TranscriptBlock]) -> [String] {
        var seen: Set<String> = []
        return blocks.compactMap { seen.insert($0.speaker).inserted ? $0.speaker : nil }
    }

    /// Group sessions under month headings, preserving the order given.
    ///
    /// Months rather than days: most days hold one recording, and a heading
    /// per row is just noise with a line through it.
    static func groupedByMonth(_ sessions: [Session]) -> [SessionGroup] {
        var order: [String] = []
        var buckets: [String: [Session]] = [:]
        for session in sessions {
            let title =
                session.date?.formatted(.dateTime.month(.wide).year()) ?? "Undated"
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(session)
        }
        return order.map { SessionGroup(title: $0, sessions: buckets[$0] ?? []) }
    }

    /// The timestamp encoded in a session folder name (`2026.09.15-1432`).
    static func date(fromFolderName name: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy.MM.dd-HHmm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Collision suffixes: a second recording in the same minute is
        // "2026.09.15-1432-2".
        let base = name.split(separator: "-").prefix(2).joined(separator: "-")
        return formatter.date(from: base)
    }

    /// Reorder an already-listed set. Sorting the list rather than re-reading
    /// it keeps changing the order instant, and keeps this testable.
    static func sorted(_ sessions: [Session], by order: SessionSort) -> [Session] {
        switch order {
        case .newest:
            return sessions.sorted { $0.dir.lastPathComponent > $1.dir.lastPathComponent }
        case .oldest:
            return sessions.sorted { $0.dir.lastPathComponent < $1.dir.lastPathComponent }
        case .longest:
            // A session with no meta.json has no duration; it sorts last
            // rather than counting as zero-length, which would bury it among
            // the aborted two-second recordings.
            return sessions.sorted { ($0.duration ?? -1) > ($1.duration ?? -1) }
        }
    }

    /// Text as search compares it: case folded as Foundation's
    /// case-insensitive search folds (ß is ss, ﬁ is fi, ς is σ, İ is i and a
    /// dot), then composed, so an é written as e and an accent is the é
    /// typed. Accents still count: Müller is not Muller.
    ///
    /// The one fold for the sidebar's counts, the transcript's matches and
    /// the highlights. `lowercased()` and `.caseInsensitive` disagree about
    /// ß and İ, and two folds would count matches nobody can see.
    nonisolated static func searchFolded(_ text: some StringProtocol) -> String {
        text.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }

    /// Non-overlapping occurrences of `needle` in `haystack`, both already
    /// `searchFolded`, as UTF-8 bytes: a byte search, which over a thousand
    /// transcripts is a hundred times faster than comparing as strings.
    nonisolated static func count(folded needle: [UInt8], in haystack: [UInt8]) -> Int {
        var found = 0
        eachMatch(of: needle, in: haystack) { _ in found += 1 }
        return found
    }

    /// Where each of those matches starts, in bytes. One loop for counting
    /// and marking, so the two cannot find different things.
    nonisolated static func eachMatch(of needle: [UInt8], in haystack: [UInt8], _ body: (Int) -> Void) {
        guard !needle.isEmpty, haystack.count >= needle.count else { return }
        haystack.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                var offset = 0
                while let hit = memmem(hay.baseAddress! + offset, hay.count - offset, pin.baseAddress!, pin.count) {
                    let start = hay.baseAddress!.distance(to: hit)
                    body(start)
                    offset = start + pin.count
                }
            }
        }
    }

    /// Every case-insensitive match, in order. Non-overlapping: the search
    /// after a hit resumes past it, so "aa" in "aaaa" is two matches rather
    /// than three, which is what a reader counting them would say.
    ///
    /// Folded a character at a time, remembering where each folded byte
    /// came from, so a match is marked on the characters it covers: one
    /// that ends halfway through ß's "ss" marks the whole ß.
    static func ranges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        let pin = Array(searchFolded(needle).utf8)
        guard !pin.isEmpty else { return [] }
        var folded: [UInt8] = []
        var from: [Range<String.Index>] = []
        var owner: [Int] = []
        var index = haystack.startIndex
        while index < haystack.endIndex {
            let next = haystack.index(after: index)
            let character = haystack[index..<next]
            if character.utf8.count == 1, let byte = character.utf8.first {
                // ASCII, which is most of any transcript: the fold is the
                // lower case, and asking Foundation per letter is slow.
                folded.append((65...90).contains(byte) ? byte + 32 : byte)
                owner.append(from.count)
            } else {
                let bytes = searchFolded(character).utf8
                folded.append(contentsOf: bytes)
                owner.append(contentsOf: repeatElement(from.count, count: bytes.count))
            }
            from.append(index..<next)
            index = next
        }
        var found: [Range<String.Index>] = []
        eachMatch(of: pin, in: folded) { start in
            found.append(from[owner[start]].lowerBound..<from[owner[start + pin.count - 1]].upperBound)
        }
        return found
    }

    /// Case-insensitive occurrence count, for search results. The same
    /// count `ranges` marks, by the same fold.
    static func occurrences(of needle: String, in haystack: String) -> Int {
        count(folded: Array(searchFolded(needle).utf8), in: Array(searchFolded(haystack).utf8))
    }

    /// The same text with every match marked, for display: filled, and
    /// underlined, so a match is not told by its colour alone.
    static func highlighted(
        _ text: String, matching needle: String, tint: Color
    ) -> AttributedString {
        var attributed = AttributedString(text)
        for range in ranges(of: needle, in: text) {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                let upper = AttributedString.Index(range.upperBound, within: attributed)
            else { continue }
            attributed[lower..<upper].backgroundColor = tint
            attributed[lower..<upper].swiftUI.underlineStyle = .single
        }
        return attributed
    }

    /// Why a session has no transcript, read from what is on disk.
    ///
    /// The window does not see the transcription queue, so it does not claim
    /// to: "waiting" covers queued, in progress, and not yet picked up. The
    /// two states with a remedy — models missing, and a failed run — are
    /// what the coordinator writes to transcribe.log, and are told apart from
    /// its last line.
    enum NoTranscript: Equatable {
        /// Transcription is switched off in the config.
        case off
        case waiting
        /// The speech models are not installed (Settings › Models).
        case modelsMissing
        /// The last attempt failed; it can be retried.
        case failed

        static func reason(logTail: String?, modelsReady: Bool, transcriptionEnabled: Bool)
            -> NoTranscript
        {
            guard transcriptionEnabled else { return .off }
            guard modelsReady else { return .modelsMissing }
            // "not transcribed: …" is the models case, which is over once
            // they are installed — the recording is queued again then.
            if let logTail, logTail.contains("transcription failed:") { return .failed }
            return .waiting
        }

        /// The last line of the session's transcribe.log, or nil.
        static func logTail(in dir: URL) -> String? {
            let log = try? String(
                contentsOf: dir.appendingPathComponent("transcribe.log"), encoding: .utf8)
            return log?.split(whereSeparator: \.isNewline).last.map(String.init)
        }

        /// What the empty transcript pane says: the app's own answer about
        /// the session first, the files on disk only for what the app is not
        /// doing. `activity` is nil when there is no app behind the window
        /// (`meetfacts sessions`), and then nothing is queued or running.
        enum Shown: Equatable {
            case recording, queued, transcribing, off, modelsMissing, failed
            /// Idle, nothing failed, and not in the queue: it needs a push.
            case notQueued
            /// No app to ask: it is transcribed the next time Meetfacts runs.
            case waitingForApp
        }

        static func shown(activity: SessionActivity?, reason: NoTranscript, retried: Bool = false)
            -> Shown
        {
            switch activity {
            case .recording?: return .recording
            case .transcribing?, .summarizing?: return .transcribing
            default: break
            }
            // Ahead of the queue: a queued recording with no models, or with
            // transcription off, is not going anywhere until that is fixed.
            switch reason {
            case .off: return .off
            case .modelsMissing: return .modelsMissing
            default: break
            }
            if activity == .queued || retried { return .queued }
            if reason == .failed { return .failed }
            return activity == nil ? .waitingForApp : .notQueued
        }

        static func reason(in dir: URL) -> NoTranscript {
            reason(
                logTail: logTail(in: dir), modelsReady: speechModelReady(),
                transcriptionEnabled: Config.transcriptionEnabled())
        }

        static func speechModelReady() -> Bool {
            (try? LocalModelStore.standard.ready(ModelsCommand.wanted()[0])) != nil
        }

        /// Why the last run failed, from the line the coordinator logged:
        /// the error's own sentence, without the timestamp, NSError's domain
        /// and code, or Swift's spelling of an enum case. Nil when it said
        /// nothing a person could use.
        static func failureReason(logTail: String?) -> String? {
            guard let tail = logTail, let marker = tail.range(of: "transcription failed: ") else { return nil }
            var said = tail[marker.upperBound...].trimmingCharacters(in: .whitespaces)
            if said.hasPrefix("Error Domain=") {
                // `Error Domain=… Code=… "The sentence." UserInfo={…}`
                let quoted = said.split(separator: "\"", omittingEmptySubsequences: false)
                guard quoted.count > 2 else { return nil }
                said = String(quoted[1])
            }
            if said.hasPrefix("can't parse "), said.hasSuffix("meta.json") {
                return "The file that lists the recording’s tracks (meta.json) could not be read."
            }
            // `notPrepared`, `unreadable(…)`, "(null)": not words.
            guard said.contains(" "), !said.hasPrefix("("),
                said.range(of: #"^[a-z][A-Za-z0-9]*\("#, options: .regularExpression) == nil
            else { return nil }
            said = said.prefix(1).uppercased() + said.dropFirst()
            return said.hasSuffix(".") ? said : said + "."
        }
    }

    /// True once a label has been replaced by a real name. Diarization only
    /// ever produces "me" and "them N", so anything else was named by hand.
    static func isNamed(_ label: String) -> Bool {
        let lower = label.lowercased()
        if lower == "me" { return false }
        if lower.hasPrefix("them") {
            let rest = lower.dropFirst(4).trimmingCharacters(in: .whitespaces)
            return !(rest.isEmpty || Int(rest) != nil)
        }
        return true
    }
}
