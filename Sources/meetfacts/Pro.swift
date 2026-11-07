import Foundation
import Synchronization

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
    ///
    /// Pro this run holds, or Pro the licence grants now: a trial or licence
    /// that ends mid-run leaves Pro on until the next launch (`RunPro`).
    static var allowsPro: Bool { RunPro.latched || LicenceCache.shared.entitlement().allowsPro }
}

/// The stored licence and trial start behind `allowsPro`, kept between asks.
///
/// The meeting watch asks every 20 s and the menu on every open, and each ask
/// was two keychain reads and a file read. This process is what writes the
/// licence and the trial, and every write clears the cache (`KeychainVault`,
/// `Trial`), so a licence entered or a trial started applies at the next ask.
/// The entitlement is still resolved against the clock at every ask: a trial
/// or a grace window running out is not a change anything writes. Read again
/// after `lifetime` all the same, for an item changed outside the app.
final class LicenceCache: Sendable {
    typealias Stored = (record: LicenceRecord?, trialStarted: Date?)

    static let shared = LicenceCache { (LicenceStore.keychain.read(), Trial.started()) }
    static let lifetime: TimeInterval = 300

    private struct State {
        var stored: Stored?
        var readAt = Date.distantPast
        /// Moves at every `invalidate`, so a read that overlapped a write is
        /// not kept as if it were current.
        var generation = 0
    }

    private let read: @Sendable () -> Stored
    private let state = Mutex(State())

    init(read: @escaping @Sendable () -> Stored) {
        self.read = read
    }

    func stored(now: Date = Date()) -> Stored {
        let (cached, generation) = state.withLock { state in
            // A clock set back makes the age negative, which would keep
            // the entry for ever: that is expired too.
            ((0..<Self.lifetime).contains(now.timeIntervalSince(state.readAt)) ? state.stored : nil,
             state.generation)
        }
        if let cached { return cached }
        let fresh = read()
        state.withLock { state in
            guard state.generation == generation else { return }
            state.stored = fresh
            state.readAt = now
        }
        return fresh
    }

    func entitlement(now: Date = Date()) -> Entitlement {
        let stored = stored(now: now)
        return Entitlement.resolve(record: stored.record, trialStarted: stored.trialStarted, now: now)
    }

    func invalidate() {
        state.withLock { state in
            state.stored = nil
            state.generation += 1
        }
    }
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

/// Pro as this run holds it: set at launch and whenever a licence turns Pro
/// on, never off mid-run. A trial that ends or a licence refunded while
/// Meetfacts runs does not take summaries and meeting alerts away under a
/// meeting; the next launch does, and says so (`LicenceStore.noteProEndedIfNeeded`).
///
/// Only the menu-bar app starts a run. Every other process — the CLI,
/// `selftest` — reads the licence as it stands, and writes nothing here.
enum RunPro {
    /// Nil until `start`: no run in this process.
    private static let state = Mutex<Bool?>(nil)

    /// Nil ends the run again: a check's, which starts one of its own.
    static func start(_ pro: Bool?) { state.withLock { $0 = pro } }

    static var latched: Bool { state.withLock { $0 ?? false } }

    /// Whether this process is the menu-bar app's run.
    static var isRun: Bool { state.withLock { $0 != nil } }

    /// Pro granted mid-run — a key activated, a re-check that found the
    /// licence good again: on from now, with no restart. Remembered as a run
    /// with Pro, so a licence gone by the next launch is announced there —
    /// every time, not only when Pro was off: Remove remembers no Pro
    /// (`forget`) while the run keeps it, and a key activated after that
    /// must be remembered again.
    static func turnOn(_ granted: Bool, _ defaults: UserDefaults = .standard) {
        guard granted, state.withLock({ was in
            guard was != nil else { return false }
            was = true
            return true
        }) else { return }
        defaults.set(true, forKey: ProEnded.ranWithPro)
    }

    /// The licence was removed on purpose: the next launch without Pro has
    /// nothing to announce.
    static func forget(_ defaults: UserDefaults = .standard) {
        guard isRun else { return }
        defaults.set(false, forKey: ProEnded.ranWithPro)
    }
}
