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
    /// How long a call may go on with nothing from the other side before it is
    /// said: long enough that nobody speaking is unlikely, short enough to fix.
    static let callLimit: TimeInterval = 60

    /// Them: a call app holds the microphone, the system track is running, and
    /// it has carried only digital silence for over `callLimit`. A stalled track
    /// is `rec.system.stopped`'s, not this.
    static func them(callActive: Bool, silentFor: TimeInterval, stalled: TimeInterval) -> Bool {
        callActive && stalled < MicRecorder.stallLimit && silentFor > callLimit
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
