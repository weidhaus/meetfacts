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

    init(interval: TimeInterval = 20) {
        self.interval = interval
    }

    func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Forget the current meeting so the next one can notify again.
    func resetIfMeetingEnded() {
        if MeetingDetector.currentSignal() == nil { lastNotifiedKey = nil }
    }

    private func tick() {
        // Read here rather than in `start`, so switching the setting off in
        // Settings takes effect at the next tick instead of at the next
        // launch. A toggle that does nothing until you restart the app is
        // worse than no toggle.
        guard Config.meetingRemindersEnabled() else {
            lastNotifiedKey = nil
            streak = 0
            streakKey = nil
            return
        }
        // Never interrupt a recording that is already running.
        guard isRecording?() != true else {
            resetIfMeetingEnded()
            return
        }
        // Pro, asked at every tick rather than once at launch, so a trial
        // started or a licence entered applies within a tick, without a
        // restart. After the signal, so the keychain is read only when there
        // is something to offer.
        guard let signal = MeetingDetector.currentSignal(), LicenceStore.allowsPro else {
            lastNotifiedKey = nil
            streak = 0
            streakKey = nil
            return
        }

        let signalKey = String(describing: signal)
        if signalKey == streakKey {
            streak += 1
        } else {
            streakKey = signalKey
            streak = 1
        }
        // A ding lasts one tick; a call lasts the whole meeting.
        guard streak >= Self.requiredStreak else { return }

        let context = MeetingDetector.currentContext()
        // Key on the meeting, not the moment: one nudge per call, even though
        // the signal stays true for its whole duration.
        let key = context?.title ?? signalKey
        guard key != lastNotifiedKey else { return }
        lastNotifiedKey = key

        onMeetingDetected?(context)
    }
}
