import EventKit
import Foundation

/// Action items, pushed into Apple Reminders.
///
/// A meeting's decisions are only worth writing down if they surface again
/// somewhere you already look. Meetfacts's own list is one place; Reminders is
/// where most people actually keep what they have to do, and it is on the
/// phone in their pocket rather than in a window on one Mac.
///
/// One direction, deliberately. Meetfacts creates a reminder and completes it when
/// the item is ticked here; it does not read Reminders back. Two-way sync of
/// free-text tasks means guessing which side is right when both changed, and
/// guessing wrong means a task someone did reappearing, or one they did not
/// disappearing. Neither is worth the feature.
enum RemindersExport {
    static var authorization: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .reminder)
    }

    /// Ask once. macOS never prompts twice, so a refusal is final until the
    /// user changes it in System Settings — which is what the UI has to say
    /// rather than silently doing nothing.
    static func requestAccess(store: EKEventStore = EKEventStore()) async -> Bool {
        if authorization == .fullAccess { return true }
        return (try? await store.requestFullAccessToReminders()) ?? false
    }

    /// Lists a reminder can go in, by title.
    static func lists(store: EKEventStore = EKEventStore()) -> [String] {
        guard authorization == .fullAccess else { return [] }
        return store.calendars(for: .reminder).map(\.title).sorted()
    }

    /// The list to write into: the one chosen, else the system default.
    static func list(named wanted: String?, store: EKEventStore) -> EKCalendar? {
        let all = store.calendars(for: .reminder)
        if let wanted, let found = all.first(where: { $0.title == wanted }) { return found }
        return store.defaultCalendarForNewReminders() ?? all.first
    }

    /// Push every open action item that has not been pushed before.
    ///
    /// Returns the summary with reminder ids recorded, or nil when nothing
    /// changed. The ids are what stop a second run creating duplicates — a
    /// re-summarized session would otherwise fill someone's list twice.
    static func push(
        _ summary: MeetingSummary, session: Session, listName: String?,
        store: EKEventStore = EKEventStore()
    ) throws -> MeetingSummary? {
        guard authorization == .fullAccess else { return nil }
        guard let list = list(named: listName, store: store) else { return nil }

        var updated = summary
        var changed = false
        for index in updated.actionItems.indices {
            let item = updated.actionItems[index]
            guard !item.done, item.reminderID == nil else { continue }

            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = item.task
            // The meeting it came from, because a task with no provenance is
            // one nobody can check. The owner goes here too rather than into
            // the title, which is what gets read in a list of twenty.
            var notes = "From \(session.title)"
            if let owner = item.owner, !owner.isEmpty { notes += "\nOwner: \(owner)" }
            reminder.notes = notes

            try store.save(reminder, commit: false)
            updated.actionItems[index].reminderID = reminder.calendarItemIdentifier
            changed = true
        }
        guard changed else { return nil }
        try store.commit()
        return updated
    }

    /// Mark a pushed reminder done, when its item is ticked in Meetfacts.
    ///
    /// Best-effort: the reminder may have been deleted, or the list removed,
    /// and neither is a reason to refuse the tick that was actually asked for.
    static func complete(
        _ item: MeetingSummary.ActionItem, done: Bool, store: EKEventStore = EKEventStore()
    ) {
        guard authorization == .fullAccess, let id = item.reminderID,
            let reminder = store.calendarItem(withIdentifier: id) as? EKReminder
        else { return }
        reminder.isCompleted = done
        try? store.save(reminder, commit: true)
    }
}
