import Foundation

/// What Pro adds to Quill.
///
/// One list, used by the licence pane to say what is being offered and by
/// each feature to ask whether it may run. Free records, transcribes and
/// keeps; Pro is the work Quill does without being asked — the things that
/// turn a recorder into something that has already handled the meeting by the
/// time you look at it.
///
/// Deliberately not on the list: recording, transcripts, speaker naming,
/// search, and summaries you ask for by hand. A meeting recorder that will not
/// give you the transcript is not a free tier.
enum ProFeature: String, CaseIterable, Identifiable {
    case autoSummary
    case autoName
    case calendar
    case autoRecord

    var id: String { rawValue }

    var label: String {
        switch self {
        case .autoSummary: return "Automatic summaries"
        case .autoName: return "Automatic naming"
        case .calendar: return "Calendar"
        case .autoRecord: return "Automatic recording"
        }
    }

    var blurb: String {
        switch self {
        case .autoSummary:
            return "Every recording summarized when its transcript is ready."
        case .autoName:
            return "Sessions named after what was discussed, not the date."
        case .calendar:
            return "The meeting's title and the people in it, from your calendar."
        case .autoRecord:
            return "Recording starts when a call does, without being asked."
        }
    }
}

extension LicenceStore {
    /// Whether Pro features may run at all.
    ///
    /// Every feature shares one gate on purpose. A per-feature entitlement is
    /// a licence format change and a support burden, for a distinction nobody
    /// buying a $39 app is asking for.
    static var allowsPro: Bool { entitlement().allowsPro }
}
