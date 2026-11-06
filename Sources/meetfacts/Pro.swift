import Foundation

/// What Pro adds to Meetfacts.
///
/// One list, used by the licence pane to say what is being offered and by
/// each feature to ask whether it may run. Free records, transcribes and
/// keeps; Pro is the work Meetfacts does without being asked — the things that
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
    case meetingAlerts

    var id: String { rawValue }

    var label: String {
        switch self {
        case .autoSummary: return "Automatic summaries"
        case .autoName: return "Automatic naming"
        case .calendar: return "Calendar"
        case .meetingAlerts: return "Meeting alerts"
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
        case .autoSummary: Config.summaryEnabled()
        case .autoName: Config.autoNameSessions()
        case .calendar: Config.calendarEnabled()
        case .meetingAlerts: Config.meetingRemindersEnabled()
        }
        return on && allowsPro()
    }
}
