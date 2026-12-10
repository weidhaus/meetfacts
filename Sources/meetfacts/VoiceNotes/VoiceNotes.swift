import Foundation

/// The voice-note drop folder (off unless `voice_notes.enabled` is set):
///
///     ~/Transcribe/Inbox        drop audio here
///     ~/Transcribe/Output       <name>.txt (or .md), or <name>.error.txt
///     ~/Transcribe/Done         audio that was transcribed
///     ~/Transcribe/Done/failed  audio that was not
///
/// The audio leaves the Inbox either way, so nothing in it is ever retried
/// behind your back: to try a failed note again, move it back in.
struct VoiceNoteFolders: Equatable {
    let root: URL

    /// The folders a note sitting in `<root>/Inbox` belongs to.
    init(inboxFile: URL) {
        root = inboxFile.deletingLastPathComponent().deletingLastPathComponent()
    }

    init(root: URL) {
        self.root = root
    }

    var inbox: URL { root.appendingPathComponent("Inbox", isDirectory: true) }
    var output: URL { root.appendingPathComponent("Output", isDirectory: true) }
    var done: URL { root.appendingPathComponent("Done", isDirectory: true) }
    var failed: URL { done.appendingPathComponent("failed", isDirectory: true) }

    func create() throws {
        for dir in [inbox, output, done, failed] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

enum VoiceNotes {
    /// .ogg as well as the four asked for: it is the same Ogg Opus a voice
    /// note is, under the other name that container goes by.
    static let accepted: Set<String> = ["opus", "ogg", "m4a", "mp3", "wav"]

    enum NoteError: Error, CustomStringConvertible, Equatable {
        case unsupportedType(String)
        case noSpeech

        var description: String {
            switch self {
            case .unsupportedType(let ext):
                let shown = ext.isEmpty ? "a file with no extension" : ".\(ext) files"
                return "\(shown) are not transcribed — accepted: "
                    + accepted.sorted().map { ".\($0)" }.joined(separator: ", ")
            case .noSpeech:
                return "no speech was recognised in it"
            }
        }
    }

    enum Outcome: Equatable {
        case transcribed(output: URL, archived: URL)
        /// `archived` is nil when the audio could not be moved out of the Inbox.
        case failed(report: URL, archived: URL?)
    }

    /// Transcribe one note and put everything where it belongs. Never throws:
    /// every failure ends as an .error.txt in Output and the audio in
    /// Done/failed.
    static func process(
        _ note: URL, in folders: VoiceNoteFolders, markdown: Bool,
        transcribe: @Sendable (URL) async throws -> [TranscriptSegment]
    ) async -> Outcome {
        let base = note.deletingPathExtension().lastPathComponent
        do {
            let ext = note.pathExtension.lowercased()
            guard accepted.contains(ext) else { throw NoteError.unsupportedType(ext) }
            let text = plainText(try await transcribe(note))
            guard !text.isEmpty else { throw NoteError.noSpeech }

            let output = freeURL(in: folders.output, base: base, ext: markdown ? "md" : "txt")
            let body = markdown
                ? self.markdown(text, fileName: note.lastPathComponent, recorded: recordedAt(note))
                : text + "\n"
            try Data(body.utf8).write(to: output, options: .atomic)
            let archived = try move(note, into: folders.done)
            return .transcribed(output: output, archived: archived)
        } catch {
            let archived = try? move(note, into: folders.failed)
            let report = freeURL(in: folders.output, base: base, ext: "error.txt")
            let whereNow = archived.map {
                "The audio is in Done/failed/\($0.lastPathComponent). Move it back into Inbox to try again."
            } ?? "The audio could not be moved out of Inbox and is still there."
            let body = "\(note.lastPathComponent) was not transcribed: \(error)\n\n\(whereNow)\n"
            try? Data(body.utf8).write(to: report, options: .atomic)
            return .failed(report: report, archived: archived)
        }
    }

    /// The transcript as running text: segments joined into paragraphs, with
    /// a new paragraph wherever the speaker paused for two seconds or more.
    static func plainText(_ segments: [TranscriptSegment]) -> String {
        var paragraphs: [[String]] = []
        var lastEnd: TimeInterval?
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let lastEnd, segment.start - lastEnd < 2, !paragraphs.isEmpty {
                paragraphs[paragraphs.count - 1].append(text)
            } else {
                paragraphs.append([text])
            }
            lastEnd = segment.end
        }
        return paragraphs.map { $0.joined(separator: " ") }.joined(separator: "\n\n")
    }

    static func markdown(_ text: String, fileName: String, recorded: (date: Date, hasTime: Bool))
        -> String
    {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = recorded.hasTime ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return "# Voice note · \(format.string(from: recorded.date))\n\n"
            + "Source: `\(fileName)`\n\n\(text)\n"
    }

    /// When the note was recorded: the timestamp in its name when it has one
    /// (`2026-10-26 at 13.16.42`, `20261026_131642`, `PTT-20261026-WA0001`),
    /// otherwise the file's modification date.
    static func recordedAt(_ note: URL) -> (date: Date, hasTime: Bool) {
        if let named = timestamp(inName: note.lastPathComponent) { return named }
        let modified = try? note.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        return (modified ?? Date(), true)
    }

    /// A date, and the time when there is one, written into a file name.
    /// Read as local time: that is how phones write them.
    static func timestamp(inName name: String) -> (date: Date, hasTime: Bool)? {
        let pattern =
            #"(?<!\d)(20\d\d)-?(\d\d)-?(\d\d)(?:(?: at |[ _T-])(\d\d)[.:]?(\d\d)[.:]?(\d\d))?(?!\d)"#
        guard
            let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(
                in: name, range: NSRange(name.startIndex..., in: name))
        else { return nil }
        func number(_ group: Int) -> Int? {
            guard let range = Range(match.range(at: group), in: name) else { return nil }
            return Int(name[range])
        }
        var parts = DateComponents()
        parts.year = number(1)
        parts.month = number(2)
        parts.day = number(3)
        let hasTime = number(4) != nil
        parts.hour = number(4) ?? 0
        parts.minute = number(5) ?? 0
        parts.second = number(6) ?? 0
        let calendar = Calendar(identifier: .gregorian)
        guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else {
            return nil
        }
        return (date, hasTime)
    }

    /// `<base>.<ext>` in `dir`, or `<base> 2.<ext>`, `<base> 3.<ext>`… when
    /// taken: the same note dropped twice must not overwrite the first.
    static func freeURL(in dir: URL, base: String, ext: String) -> URL {
        var candidate = dir.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    private static func move(_ note: URL, into dir: URL) throws -> URL {
        let target = freeURL(
            in: dir, base: note.deletingPathExtension().lastPathComponent, ext: note.pathExtension)
        try FileManager.default.moveItem(at: note, to: target)
        return target
    }
}

/// Which Inbox files have finished arriving. A file is ready once two looks
/// in a row see the same size and modification date: a note copied from a
/// phone or another folder is written over seconds, and one picked up
/// mid-copy would be transcribed with its end missing.
struct VoiceNoteInboxTracker {
    struct Seen: Equatable {
        let size: Int
        let modified: Date
        /// The file itself (its file number): a new copy under a name just
        /// freed is another file, even with the same size and date.
        var file: UInt64 = 0
    }

    private var previous: [String: Seen] = [:]
    private var handedOff: [String: Seen] = [:]

    /// Given what the Inbox holds now, the names that just settled. A file is
    /// handed on once. A name is handed on again once it has left, or once
    /// another file holds it: a note done and moved out, and the next one by
    /// the same name dropped before the following look, never seemed to
    /// leave, and was never picked up.
    mutating func settled(_ current: [String: Seen]) -> [String] {
        handedOff = handedOff.filter { name, seen in current[name] == seen }
        let ready = current
            .filter { name, seen in
                seen.size > 0 && previous[name] == seen && handedOff[name] == nil
            }
            .map(\.key)
            .sorted()
        for name in ready { handedOff[name] = current[name] }
        previous = current
        return ready
    }

    /// The files in `inbox` worth tracking: visible, regular files.
    static func look(at inbox: URL) -> [String: Seen] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileIdentifierKey]
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return [:] }
        var seen: [String: Seen] = [:]
        for url in entries {
            guard
                let values = try? url.resourceValues(forKeys: Set(keys)),
                values.isRegularFile == true
            else { continue }
            seen[url.lastPathComponent] = Seen(
                size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast,
                file: values.fileIdentifier ?? 0)
        }
        return seen
    }
}

/// Looks at the Inbox every two seconds and hands settled files on.
///
/// Polling rather than a file-system event stream: an event says a file
/// appeared, not that it finished arriving, so the size check would need a
/// timer anyway. One directory listing every two seconds costs nothing.
@MainActor
final class VoiceNoteWatcher {
    private let folders: VoiceNoteFolders
    private let onReady: (URL) -> Void
    private var tracker = VoiceNoteInboxTracker()
    private var timer: Timer?

    init(folders: VoiceNoteFolders, onReady: @escaping (URL) -> Void) {
        self.folders = folders
        self.onReady = onReady
    }

    func start() {
        guard timer == nil else { return }
        scan()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func scan() {
        for name in tracker.settled(VoiceNoteInboxTracker.look(at: folders.inbox)) {
            onReady(folders.inbox.appendingPathComponent(name))
        }
    }
}
