import UserNotifications

/// "Still paused on …": a meeting looks live while a recording is paused,
/// with the two ways on — this meeting is the same one, or a new one.
/// Posted under `NoticeID.meetingNudge`, so it replaces, and is withdrawn
/// with, the meeting nudge.
enum StillPaused {
    static let category = "meetfacts.still-paused"
    static let resume = "meetfacts.still-paused.resume"
    /// Stops the paused recording and starts one for this meeting, through
    /// the normal start, consent step included.
    static let stopAndRecord = "meetfacts.still-paused.stop-and-record"

    /// For `Notifications.registerCategories`. Read again before each post:
    /// whether Stop and Record This brings Meetfacts forward follows the
    /// consent setting, as Start Recording's does.
    static var notificationCategory: UNNotificationCategory {
        UNNotificationCategory(
            identifier: category,
            actions: [
                UNNotificationAction(identifier: resume, title: "Resume", options: []),
                UNNotificationAction(
                    identifier: stopAndRecord, title: "Stop and Record This",
                    options: Consent.isEnabled ? [.foreground] : []),
            ],
            intentIdentifiers: [], options: [])
    }

    /// The notice: `what` is the meeting's title or its app, as the nudge says it.
    static func notice(_ what: String?) -> (title: String, body: String) {
        ("Meetfacts — Still paused on \(what ?? "a meeting")",
         "Resume if it’s the same meeting, or stop and record this one.")
    }
}
