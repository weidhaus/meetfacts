import Foundation

/// Ending a recording the meeting has already left: a forgotten one ran 71
/// hours over a weekend, and a three-hour reminder is a long time to wait.
///
/// It asks first and never stops anything someone is talking into. The
/// strong signal is a call app — one that held the microphone during this
/// recording — letting go of it; then two quiet minutes are enough. Without
/// a call app ever seen (a meeting in the room, or an app it cannot see) it
/// takes ten. Either way it prompts, waits a minute for "Keep Recording",
/// and stops through the normal stop path only if nothing was heard meanwhile.
enum AutoStop {
    static let quietAfterCall: TimeInterval = 120
    static let quietWithoutCall: TimeInterval = 600
    /// From the prompt to the stop.
    static let grace: TimeInterval = 60
    /// How long "Keep Recording" holds it off.
    static let snooze: TimeInterval = 900

    enum Decision: Equatable {
        case wait
        /// Ask: "Meeting seems over — stopping in 60 s".
        case prompt
        /// Nobody answered and nothing was heard: stop.
        case stop
        /// Sound came back, or a call app took the mic again: take the question back.
        case withdraw
    }

    /// Times are uptime, as the recorders keep them.
    struct Facts: Equatable {
        var now: TimeInterval
        /// The latest real sound on either track, or the recording's start.
        var lastSound: TimeInterval
        /// A call app captured the microphone at some point in this recording.
        var callAppSeen: Bool
        /// One does now.
        var callAppCapturing: Bool
        var promptedAt: TimeInterval?
        var snoozedUntil: TimeInterval?
    }

    static func decide(_ f: Facts) -> Decision {
        if let prompted = f.promptedAt {
            if f.lastSound > prompted || f.callAppCapturing { return .withdraw }
            return f.now - prompted >= grace ? .stop : .wait
        }
        if let until = f.snoozedUntil, f.now < until { return .wait }
        if f.callAppCapturing { return .wait }
        return f.now - f.lastSound >= (f.callAppSeen ? quietAfterCall : quietWithoutCall) ? .prompt : .wait
    }
}
