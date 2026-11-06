import Foundation

/// What the app is doing with a session right now, so the window can say
/// "Recording…" or "Transcribing…" instead of guessing from files on disk.
/// The app (`AppController`) answers it through
/// `SessionsWindowController.activity` and posts `.sessionActivityChanged`
/// whenever any session's answer changes.
enum SessionActivity: Equatable, Sendable {
    case idle, recording, queued, transcribing, summarizing
}

extension Notification.Name {
    static let sessionActivityChanged = Notification.Name("meetfacts.sessionActivityChanged")
}
