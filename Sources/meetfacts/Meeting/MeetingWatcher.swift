import Foundation

/// Watches for a meeting starting and nudges you to record it once.
///
/// The failure this exists for: finishing a call and realising meetfacts was never
/// started. It fires at most once per meeting and stays quiet while recording,
/// because a reminder you have already acted on is just noise.
@MainActor
final class MeetingWatcher {
    /// How often to look. Meetings do not start on sub-minute boundaries, and
    /// polling audio processes is cheap but not free.
    private let interval: TimeInterval
    private var timer: Timer?

    /// The meeting already nudged about, so a single call cannot notify twice.
    private var lastNotifiedKey: String?

    /// Consecutive ticks the same signal has held.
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
        lastNotifiedKey = nil
        streak = 0
        streakKey = nil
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

    /// What a tick's look found, back on the main thread.
    private func looked(_ found: MeetingDetector.Look) {
        looking = false
        // Never interrupt a recording that is already running; once the
        // meeting has ended, the next one may notify again. Asked now, not
        // when the look began: a recording started meanwhile counts.
        let signal = found.signal
        guard isRecording?() != true else {
            if signal == nil { lastNotifiedKey = nil }
            return
        }
        guard let signal else { return forget() }

        let signalKey = String(describing: signal)
        if signalKey == streakKey {
            streak += 1
        } else {
            streakKey = signalKey
            streak = 1
        }
        // A ding lasts one tick; a call lasts the whole meeting.
        guard streak >= Self.requiredStreak else { return }

        let context = found.context
        // Key on the meeting, not the moment: one nudge per call, even though
        // the signal stays true for its whole duration.
        let key = context?.title ?? signalKey
        guard key != lastNotifiedKey else { return }
        lastNotifiedKey = key

        onMeetingDetected?(context)
    }
}
