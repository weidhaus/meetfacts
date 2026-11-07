import EventKit
import Foundation
import Synchronization

/// What meetfacts knows about the meeting a recording belongs to.
///
/// Written beside the transcript as meeting.json. Everything is optional: a
/// recording with no calendar event and no recognised app is still a perfectly
/// good recording, so nothing here is allowed to block one.
struct MeetingContext: Codable, Equatable {
    /// No email address: nothing used it. An older meeting.json that has one
    /// still reads, and is left as it is.
    struct Attendee: Codable, Equatable {
        let name: String
        let isOrganizer: Bool
    }

    var title: String?
    /// "Google Meet", "Zoom", "Microsoft Teams" … when it can be identified.
    var platform: String?
    var organizer: String?
    var attendees: [Attendee] = []
    var startedAt: Date?
    var endsAt: Date?
    /// Where this came from: "calendar", "audio", or both. Recorded so a
    /// transcript never implies more certainty than it has.
    var sources: [String] = []

    var isEmpty: Bool {
        title == nil && platform == nil && attendees.isEmpty
    }

    /// Names worth offering when labelling speakers — the other participants.
    var speakerCandidates: [String] {
        attendees.map(\.name).filter { !$0.isEmpty }
    }
}

/// Reads the calendar for the meeting happening now.
///
/// Strictly opt-in: nothing here runs, and no permission is requested, unless
/// `calendar_enabled` is true in config. Attendee names exist nowhere else —
/// not in the audio, not in a window title — so this is the only way to get
/// them, but a calendar is a lot to ask for and meetfacts works without one.
enum CalendarLookup {
    /// Meeting platforms recognised from a conference URL.
    private static let platforms: [(needle: String, name: String)] = [
        ("meet.google.com", "Google Meet"),
        ("zoom.us", "Zoom"),
        ("teams.microsoft.com", "Microsoft Teams"),
        ("teams.live.com", "Microsoft Teams"),
        ("webex.com", "Webex"),
        ("whereby.com", "Whereby"),
        ("discord.com", "Discord"),
        ("slack.com", "Slack"),
    ]

    static func platform(inText text: String) -> String? {
        let lower = text.lowercased()
        return platforms.first { lower.contains($0.needle) }?.name
    }

    /// Current authorization, without asking for anything.
    static var authorization: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    /// Readable name for a status, for diagnostics. The distinction that
    /// matters is notDetermined (never recorded) versus denied (recorded no):
    /// they need opposite advice and both print as "denied" otherwise.
    static func name(of status: EKAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "not determined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .fullAccess: return "full access"
        case .writeOnly: return "write only"
        @unknown default: return "unknown (\(status.rawValue))"
        }
    }

    /// Ask for calendar access. Returns false if denied or unavailable.
    static func requestAccess() async -> Bool {
        switch authorization {
        case .fullAccess: return true
        case .denied, .restricted: return false
        default:
            let store = EKEventStore()
            return (try? await store.requestFullAccessToEvents()) ?? false
        }
    }

    /// The meeting covering `date`, if any.
    static func meeting(at date: Date = Date()) -> MeetingContext? {
        guard authorization == .fullAccess else {
            // A store made before access was granted can go on seeing no
            // calendars after it is; the next grant starts from a new one.
            SharedStore.shared.drop()
            return nil
        }
        return SharedStore.shared.use { store in
            let predicate = store.predicateForEvents(
                withStart: date.addingTimeInterval(-60 * 60),
                end: date.addingTimeInterval(60 * 60),
                calendars: nil)
            let events = store.events(matching: predicate)
                .filter { !$0.isAllDay }
                .filter { $0.startDate <= date && $0.endDate >= date }
            return bestEvent(events).map(context(from:))
        }
    }

    /// One event store for the life of the app. The meeting watch asks every
    /// 20 s, and a store per ask opened and closed a calaccessd connection
    /// each time. Reset when EventKit says the calendar database changed, so
    /// the next ask reads the change. Used under a lock, from whatever thread
    /// asks; the notification only raises a flag, as EventKit can post it
    /// from inside a call made under that lock.
    final class SharedStore: @unchecked Sendable {
        static let shared = SharedStore()

        private let lock = NSLock()
        private var store: EKEventStore?
        private let changed = Atomic<Bool>(false)
        private var observer: NSObjectProtocol?

        func use<T>(_ body: (EKEventStore) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            if let store {
                if changed.exchange(false, ordering: .relaxed) { store.reset() }
                return body(store)
            }
            let fresh = EKEventStore()
            changed.store(false, ordering: .relaxed)
            observer = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged, object: fresh, queue: nil
            ) { [weak self] _ in self?.changed.store(true, ordering: .relaxed) }
            store = fresh
            return body(fresh)
        }

        func drop() {
            lock.lock()
            defer { lock.unlock() }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            store = nil
        }
    }

    /// The next meeting starting within `within`, for the "about to start" nudge.
    static func upcoming(
        within: TimeInterval, from date: Date = Date(), store: EKEventStore = EKEventStore()
    ) -> MeetingContext? {
        guard authorization == .fullAccess else { return nil }
        let predicate = store.predicateForEvents(
            withStart: date, end: date.addingTimeInterval(within), calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay }
            .filter { $0.startDate >= date }
            .sorted { $0.startDate < $1.startDate }
        guard let event = bestEvent(events) else { return nil }
        return context(from: event)
    }

    /// Score events so a real call beats an hour blocked out for focus time.
    static func bestEvent(_ events: [EKEvent]) -> EKEvent? {
        guard let best = events.max(by: { score($0) < score($1) }), score(best) > 0 else {
            return nil
        }
        return best
    }

    private static func score(_ event: EKEvent) -> Int {
        var score = 0
        if conferenceText(event).flatMap(platform(inText:)) != nil { score += 3 }
        if (event.attendees?.count ?? 0) > 1 { score += 2 }
        if event.organizer != nil { score += 1 }
        return score
    }

    /// Everywhere a meeting link hides.
    private static func conferenceText(_ event: EKEvent) -> String? {
        let parts = [event.url?.absoluteString, event.notes, event.location].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func context(from event: EKEvent) -> MeetingContext {
        var context = MeetingContext()
        context.title = event.title
        context.startedAt = event.startDate
        context.endsAt = event.endDate
        context.platform = conferenceText(event).flatMap(platform(inText:))
        context.organizer = event.organizer?.name
        context.sources = ["calendar"]

        let organizerName = event.organizer?.name
        context.attendees = (event.attendees ?? []).compactMap { participant in
            let name = participant.name ?? Self.nameless(participant.url)
            guard !name.isEmpty else { return nil }
            return MeetingContext.Attendee(name: name, isOrganizer: name == organizerName)
        }
        return context
    }

    /// An invitee with no name: what is before the @ of their address, so
    /// there is still someone to label a speaker with, and no address kept.
    static func nameless(_ url: URL) -> String {
        let address = url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
        return String(address.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }
}
