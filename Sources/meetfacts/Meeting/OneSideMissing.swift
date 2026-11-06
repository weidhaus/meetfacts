import Foundation

/// "One side missing", the category's first complaint: a call recorded with
/// only you in it, or only them. Two tracks are what make it detectable while
/// the call is still on, so each track's silence is judged on its own. Decided
/// from numbers, so it can be checked without a call.
///
/// "Silent" is digital silence: no sample that is not exactly zero, which a
/// working source always has. A quiet room is not this, and neither is a
/// listener who says nothing for a minute.
enum OneSideMissing {
    /// A system track that has never carried signal in a call: almost always
    /// the Screen & System Audio Recording permission, so said within a minute.
    static let neverHeardLimit: TimeInterval = 60
    /// A system track that carried signal and went quiet may only mean the
    /// others are muted, so it waits three minutes — and is never said while
    /// you are the one talking: when you present, their silence is expected,
    /// and a push mid-presentation is worse than a late alarm.
    static let wentQuietLimit: TimeInterval = 180
    /// "You are talking": the microphone carried sound for at least this share
    /// of the quiet stretch.
    static let talkingShare = 0.3

    /// What `them` is decided from, kept up by the recording's once-a-second
    /// watch. Times are uptime; sound is `AudioLevel.soundSeconds`.
    struct Facts: Equatable {
        var now: TimeInterval = 0
        /// When a call app took the microphone, while one holds it.
        var callSince: TimeInterval?
        /// The microphone's sound seconds when the call began.
        var micSoundAtCall: TimeInterval = 0
        /// Since the system track last carried signal, or the recording began.
        var systemSilentFor: TimeInterval = 0
        var systemStalled: TimeInterval = 0
        /// The system track carried signal earlier in this recording.
        var systemHeard = false
        var micSound: TimeInterval = 0
        /// The microphone's sound seconds when the system track last carried signal.
        var micSoundAtSystemSignal: TimeInterval = 0
    }

    /// Them: a call app holds the microphone, the system track is running (a
    /// stalled one is `rec.system.stopped`'s), and it has carried only digital
    /// silence — counted from the later of its last signal and the call's
    /// start, so a call joined into a quiet recording starts at nought.
    static func them(_ f: Facts) -> Bool {
        guard let since = f.callSince, f.systemStalled < MicRecorder.stallLimit else { return false }
        let quiet = min(f.systemSilentFor, f.now - since)
        guard f.systemHeard else { return quiet > neverHeardLimit }
        // Both marks are sound totals, which only grow: the larger is the later.
        let talked = f.micSound - max(f.micSoundAtCall, f.micSoundAtSystemSignal)
        return quiet > wentQuietLimit && talked / max(quiet, 1) < talkingShare
    }

    /// You: digital silence for 10 s before the mic has ever sent signal, 30 s
    /// after. Sooner than `them`, and call or no call, because a microphone
    /// that sends exact zeros is muted, switched off or not allowed — never
    /// a quiet room — so a call app holding the mic adds nothing to the case.
    static func you(silentFor: TimeInterval, heardBefore: Bool, stalled: TimeInterval) -> Bool {
        stalled < MicRecorder.stallLimit && silentFor >= zerosLimit(heardBefore: heardBefore)
    }

    static func zerosLimit(heardBefore: Bool) -> TimeInterval { heardBefore ? 30 : 10 }
}
