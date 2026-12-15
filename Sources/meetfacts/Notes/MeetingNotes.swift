import Foundation

/// What the person recording typed during the meeting: `notes.md` beside the
/// audio.
///
/// Each note carries how far into the recording it was typed, so the summary
/// can read it against what was being said at that moment — "pricing??" at
/// 14:20 means the pricing discussion at 14:20, not the one at 3:00. Granola
/// and Superwhisper take notes without that, and a terse note then has to be
/// guessed at.
///
/// Three marks, typed at the start of a note, say what it is for, because
/// that is what people use meeting notes for and what a summary otherwise
/// loses:
/// - `!` important — it must be in the summary.
/// - `?` a question they want answered — the summary answers it from the
///   transcript, or says it was not.
/// - `[]` a to-do of their own — it becomes an action item owned by them.
///
/// Plain Markdown, one note per line, so the file is readable and editable
/// anywhere and anything else can read it:
///
///     - [14:20] pricing??
///     - [32:05] ! they need SSO before signing
///     - [41:10] ? who signs off on budget
///     - [] send the security questionnaire
struct MeetingNotes: Equatable, Sendable {
    struct Note: Equatable, Sendable, Identifiable {
        enum Mark: Equatable, Sendable {
            case plain, important, question, todo
        }

        var id = UUID()
        /// Seconds into the recording, as the transcript counts them (pauses
        /// left out); nil for a note added afterwards.
        var at: Int?
        var text: String

        /// The mark, and the text without it.
        var parsed: (mark: Mark, body: String) {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            for (prefix, mark) in [("[ ]", Mark.todo), ("[]", .todo), ("!", .important), ("?", .question)] {
                if trimmed.hasPrefix(prefix) {
                    return (mark, String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
                }
            }
            return (.plain, trimmed)
        }

        static func == (a: Note, b: Note) -> Bool { a.at == b.at && a.text == b.text }
    }

    var notes: [Note] = []

    var isEmpty: Bool { notes.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }

    var questions: [String] { notes.compactMap { $0.parsed.mark == .question ? $0.parsed.body : nil } }

    static let fileName = "notes.md"

    static func url(in dir: URL) -> URL { dir.appendingPathComponent(fileName) }

    static func load(in dir: URL) -> MeetingNotes {
        guard let text = try? String(contentsOf: url(in: dir), encoding: .utf8) else { return MeetingNotes() }
        return parse(text)
    }

    /// Lenient: a note is any non-empty line; "- " and a "[m:ss]" or
    /// "[h:mm:ss]" stamp are taken off when there. A file edited in another
    /// app keeps every line it has, stamped or not.
    static func parse(_ text: String) -> MeetingNotes {
        var notes: [Note] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            // A heading someone added, or the file's own: not a note.
            if line.hasPrefix("#") || line.isEmpty { continue }
            for bullet in ["- ", "* ", "• "] where line.hasPrefix(bullet) {
                line = String(line.dropFirst(bullet.count))
            }
            var at: Int?
            if line.hasPrefix("["), let close = line.firstIndex(of: "]"),
                let seconds = seconds(String(line[line.index(after: line.startIndex)..<close]))
            {
                at = seconds
                line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }
            notes.append(Note(at: at, text: line))
        }
        return MeetingNotes(notes: notes)
    }

    /// "14:20" or "1:02:03" in seconds; nil for anything else, such as the
    /// "[]" of a to-do.
    static func seconds(_ stamp: String) -> Int? {
        let parts = stamp.split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    static func stamp(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var markdown: String {
        notes.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.map { note in
            "- " + (note.at.map { "[\(Self.stamp($0))] " } ?? "") + note.text
        }.joined(separator: "\n") + "\n"
    }

    /// Atomically, every time: a note is written the moment Return is
    /// pressed, so a crash or a quit mid-meeting loses nothing typed — the
    /// same promise the recording makes. An empty set removes the file.
    func save(in dir: URL) throws {
        let url = Self.url(in: dir)
        if isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try Data(markdown.utf8).write(to: url, options: .atomic)
    }

    /// The notes as the summary prompt reads them: stamp, mark spelled out,
    /// text. The marks are words here because a model reads "!" as
    /// punctuation.
    var forPrompt: String {
        notes.map { note in
            let (mark, body) = note.parsed
            let label: String
            switch mark {
            case .plain: label = ""
            case .important: label = "IMPORTANT: "
            case .question: label = "QUESTION: "
            case .todo: label = "MY TO-DO: "
            }
            return "- " + (note.at.map { "[\(Self.stamp($0))] " } ?? "[after the meeting] ") + label + body
        }.joined(separator: "\n")
    }

    /// The notes typed while the part of the meeting between `from` and
    /// `to` seconds was being said, give or take a minute: a note is typed
    /// after the thing it is about.
    func during(from: Int, to: Int) -> MeetingNotes {
        MeetingNotes(notes: notes.filter { note in
            guard let at = note.at else { return false }
            return at >= from && at <= to + 60
        })
    }
}
