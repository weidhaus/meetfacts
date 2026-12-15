import Foundation

/// What letting go of the files being dragged over the menu-bar icon would
/// do, in the words the drop overlay shows. Built once per drag, before the
/// drop, so it says what is going to happen rather than what did.
struct VoiceNoteDropSummary: Equatable, Sendable {
    /// Names of the files that will be transcribed: audio or video
    /// (`MediaImport.accepts`).
    var audio: [String] = []
    /// Files an app hands over only on drop, so their names and types are not
    /// known yet.
    var promised = 0
    /// Files that will be left alone: not a type that is read, or a folder.
    var skipped = 0
    /// Combined length of `audio`, when every one of them could be read.
    var seconds: Double?

    var count: Int { audio.count + promised }

    var title: String {
        switch count {
        case 0: return "Nothing to transcribe"
        case 1: return "Transcribe 1 file"
        default: return "Transcribe \(count) files"
        }
    }

    var details: [String] {
        guard count > 0 else { return ["Drop audio or video files"] }
        var lines: [String] = []
        if count == 1, let name = audio.first { lines.append(name) }
        // Short enough not to truncate at the card's width (VoiceNoteDropCard).
        lines.append(seconds.map { "\(Self.duration($0)) · stays on this Mac" } ?? "Stays on this Mac")
        lines.append("Speakers, summary and search in Meetfacts")
        if skipped > 0 {
            lines.append("\(skipped) \(skipped == 1 ? "file" : "files") skipped — not audio or video")
        }
        return lines
    }

    /// After the drop: the files are on their way into the library, and
    /// that is all that is known.
    static func added(_ count: Int) -> (title: String, details: [String]) {
        count == 1
            ? ("Added to Meetfacts",
               ["Your original stays where it was", "A notification says when the transcript is ready"])
            : ("\(count) added to Meetfacts",
               ["Your originals stay where they were", "A notification says when each transcript is ready"])
    }

    /// `42 s`, `3 min 12 s`, `1 h 4 min`.
    static func duration(_ seconds: Double) -> String {
        let s = max(1, Int(seconds.rounded()))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s" }
        return "\(s / 3600) h \(s % 3600 / 60) min"
    }
}
