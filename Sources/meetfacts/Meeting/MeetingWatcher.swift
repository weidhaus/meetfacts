import Foundation

/// Watches for a meeting starting and nudges you to record it once.
///
/// The failure this exists for: finishing a call and realising meetfacts was never
/// started. It fires at most once per meeting and stays quiet while recording,
/// because a reminder you have already acted on is just noise. The nudge is
/// withdrawn once the call is recorded or over (`NoticeID.meetingNudge`).
@MainActor
final class MeetingWatcher {
    /// How often to look. Meetings do not start on sub-minute boundaries, and
    /// polling audio processes is cheap but not free.
    private let interval: TimeInterval
    private var timer: Timer?

    /// The meeting already nudged about, by its calendar title and its app,
    /// so a single call cannot notify twice: not when the app lets go of the
    /// mic while muted, nor when the calendar event ends before the call.
    private var nudged: (title: String?, app: String?)?
    /// That nudge is still delivered.
    private var nudgeShown = false
    /// Consecutive looks with no meeting in them.
    private var empty = 0
    /// A call is over after this many empty looks in a row (two minutes):
    /// one empty look was enough, and a blip every ten minutes nudged five
    /// times in a 45-minute call.
    static let forgetAfter = 6
    /// Withdraws a delivered notification; the selftest watches instead.
    var withdraw: (String) -> Void = Notifications.withdraw

    /// Consecutive ticks the same meeting has held.
    ///
    /// Slack, Discord and WhatsApp play audio for notification dings, not just
    /// calls, so a single observation means nothing — the difference between a
    /// ding and a meeting is that a meeting keeps making noise. Requiring the
    /// signal to persist is what stops meetfacts nagging every time Slack chimes.
    private var streak = 0
    private var streakKey: String?

    /// How many consecutive observations before believing it.
    static let requiredStreak = 3

    /// Asked whether recording is already running; no point nudging if so.
    var isRecording: (() -> Bool)?
    /// Called when a meeting looks live and meetfacts is idle.
    var onMeetingDetected: ((MeetingContext?) -> Void)?

    /// How a tick looks at the machine, given whether the calendar is on.
    /// Run off the main thread: walking the audio processes and asking the
    /// calendar took about 30 ms of it every tick.
    private let look: @Sendable (_ calendar: Bool) -> MeetingDetector.Look
    /// A look is under way; a tick that finds one still going lets it finish.
    private var looking = false
    /// Whether Pro is on. Both are parameters for the selftest, which must
    /// not read the keychain or this Mac's audio and calendar.
    private let allowsPro: () -> Bool

    init(
        interval: TimeInterval = 20,
        allowsPro: @escaping () -> Bool = { LicenceStore.allowsPro },
        look: @escaping @Sendable (_ calendar: Bool) -> MeetingDetector.Look = { .now(calendar: $0) }
    ) {
        self.interval = interval
        self.allowsPro = allowsPro
        self.look = look
    }

    func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Meetings do not start to the second: let the system batch the wake.
        timer?.tolerance = interval / 10
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func forget() {
        nudged = nil
        streak = 0
        streakKey = nil
        empty = 0
        withdrawNudge()
    }

    private func withdrawNudge() {
        guard nudgeShown else { return }
        nudgeShown = false
        withdraw(NoticeID.meetingNudge)
    }

    private func tick() {
        // Read here rather than in `start`, so switching the setting off in
        // Settings takes effect at the next tick instead of at the next
        // launch. A toggle that does nothing until you restart the app is
        // worse than no toggle.
        guard Config.meetingRemindersEnabled() else { return forget() }
        // Pro, asked at every tick rather than once at launch, so a trial
        // started or a licence entered applies within a tick, without a
        // restart. First, because it is cached (`LicenceCache`) and nothing
        // a look finds can lead anywhere without it: a free Mac never walks
        // the audio processes for this at all.
        guard allowsPro() else {
            if isRecording?() != true { forget() }
            return
        }
        guard !looking else { return }
        looking = true
        // `Config.calendarActive()`, with Pro already known.
        let calendar = Config.calendarEnabled()
        DispatchQueue.global(qos: .utility).async { [weak self, look] in
            let found = look(calendar)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.looked(found) }
            }
        }
    }

    /// What a tick's look found, back on the main thread. Internal for the
    /// selftest, which plays a whole call through it.
    func looked(_ found: MeetingDetector.Look) {
        looking = false
        let signal = found.signal
        if signal == nil {
            // A ding lasts one tick, so the streak needs looks in a row.
            streak = 0
            streakKey = nil
            empty += 1
            if empty >= Self.forgetAfter { forget() }
        } else {
            empty = 0
        }
        // Never interrupt a recording that is already running, and take back
        // the nudge it answered. Asked now, not when the look began: a
        // recording started meanwhile counts.
        guard isRecording?() != true else { return withdrawNudge() }
        guard let signal else { return }

        // Key on the meeting, not the moment or the signal: one nudge per
        // call, though the signal changes as the app holds and lets go of the mic.
        let title = found.context?.title, app = signal.app
        let key = title ?? app ?? "calendar"
        streak = key == streakKey ? streak + 1 : 1
        streakKey = key
        // A ding lasts one tick; a call lasts the whole meeting.
        guard streak >= Self.requiredStreak else { return }
        if let nudged, key == nudged.title || key == nudged.app { return }
        nudged = (title, app)
        nudgeShown = true
        onMeetingDetected?(found.context)
    }
}

extension MeetingDetector.Signal {
    /// The app the signal is about; nil for a calendar event alone.
    var app: String? {
        switch self {
        case .callInProgress(let app), .meetingApp(let app), .browserDuringEvent(let app): return app
        case .calendarOnly: return nil
        }
    }
}
