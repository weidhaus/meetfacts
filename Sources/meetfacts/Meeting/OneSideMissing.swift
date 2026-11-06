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
    /// others are muted, so it waits longer…
    static let wentQuietLimit: TimeInterval = 180
    /// …and while you are talking, longer still: when you present, the others
    /// being silent is expected, and a push mid-presentation is worse than a
    /// late alarm.
    static let wentQuietWhileTalkingLimit: TimeInterval = 300
    /// "You are talking": the microphone carried sound for at least this share
    /// of the quiet stretch.
    static let talkingShare = 0.3

    /// Them: a call app holds the microphone, the system track is running (a
    /// stalled one is `rec.system.stopped`'s), and it has carried only digital
    /// silence for `silentFor`. `heardBefore`: it had signal earlier in this
    /// recording. `micSpeech`: the share of that silent stretch in which the
    /// microphone carried sound.
    static func them(
        callActive: Bool, silentFor: TimeInterval, stalled: TimeInterval, heardBefore: Bool, micSpeech: Double
    ) -> Bool {
        guard callActive, stalled < MicRecorder.stallLimit else { return false }
        guard heardBefore else { return silentFor > neverHeardLimit }
        return silentFor > (micSpeech < talkingShare ? wentQuietLimit : wentQuietWhileTalkingLimit)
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
