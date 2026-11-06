import Foundation

/// What Pro adds to Meetfacts.
///
/// One list, used by the licence pane to say what is being offered and by
/// each feature to ask whether it may run. Free records, transcribes and
/// keeps; Pro is what Meetfacts makes of the meeting — summaries and action
/// items, and the work it does without being asked.
///
/// Summaries are Pro however they are asked for, by hand included: summarizing
/// is the whole of what Meetfacts adds on top of a recorder, and gating only
/// the automatic half would be a gate anyone could walk around by pressing a
/// button (`Summarizer.summarize(session:)`, since 50114ae).
///
/// Deliberately not on the list: recording, transcripts, speaker naming and
/// search. A meeting recorder that will not give you the transcript is not a
/// free tier.
enum ProFeature: String, CaseIterable, Identifiable {
    case summaries
    case autoSummary
    case autoName
    case calendar
    case meetingAlerts

    var id: String { rawValue }

    var label: String {
        switch self {
        case .summaries: return "Summaries and action items"
        case .autoSummary: return "Automatic summaries"
        case .autoName: return "Automatic naming"
        case .calendar: return "Calendar"
        case .meetingAlerts: return "Meeting alerts"
        }
    }

    var blurb: String {
        switch self {
        case .summaries:
            return "A summary of every meeting you ask for, with decisions and action items you can send to Reminders."
        case .autoSummary:
            return "Every recording summarized when its transcript is ready."
        case .autoName:
            return "Sessions named after what was discussed, not the date."
        case .calendar:
            return "The meeting’s title and the people in it, from your calendar."
        case .meetingAlerts:
            // Deliberately not "recording starts on its own": it does not.
            // meetfacts notices and offers; the press is still yours. Saying
            // otherwise would sell something that is not there.
            return "Meetfacts notices when a call starts and offers to record it."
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

extension ProFeature {
    /// Whether this feature runs now: switched on in Settings, and Pro. The
    /// one answer per feature, for the work and for the switch that controls
    /// it, so a switch that is on can never be quietly doing nothing.
    /// The licence is read only when the setting is on, and is a parameter
    /// so the rule can be checked without one.
    func isActive(allowsPro: @autoclosure () -> Bool = LicenceStore.allowsPro) -> Bool {
        let on = switch self {
        // No switch of its own: a summary asked for is the Pro gate alone.
        case .summaries: true
        case .autoSummary: Config.summaryEnabled()
        case .autoName: Config.autoNameSessions()
        case .calendar: Config.calendarEnabled()
        case .meetingAlerts: Config.meetingRemindersEnabled()
        }
        return on && allowsPro()
    }
}
