import Foundation

/// Ending a recording the meeting has already left: a forgotten one ran 71
/// hours over a weekend, and a three-hour reminder is a long time to wait.
///
/// It asks first and never stops anything someone is talking into, nor a
/// recording with a microphone fault: a muted headset sends zeros and a
/// stalled mic sends nothing, and both would read as silence. The strong
/// signal is a call app letting go of the microphone in this quiet stretch,
/// or within a minute before it began; then two quiet minutes are enough.
/// Otherwise (a meeting in the room, an app it cannot see, or a call that
/// let go long before) it takes ten. Either way it prompts, waits a minute
/// for "Keep Recording", and stops through the normal stop path only if
/// nothing was heard meanwhile.
enum AutoStop {
    static let quietAfterCall: TimeInterval = 120
    static let quietWithoutCall: TimeInterval = 600
    /// From the prompt to the stop.
    static let grace: TimeInterval = 60
    /// How long "Keep Recording" holds it off.
    static let snooze: TimeInterval = 900
    /// How long before the quiet began a call app's release still counts.
    static let releaseLead: TimeInterval = 60

    enum Decision: Equatable {
        case wait
        /// Ask: "Meeting seems over, stopping in 60 s".
        case prompt
        /// Nobody answered and nothing was heard: stop.
        case stop
        /// Sound came back, a call app took the mic again, the mic has a
        /// fault, or auto-stop was switched off: take the question back.
        case withdraw
    }

    /// Times are uptime, as the recorders keep them.
    struct Facts: Equatable {
        var now: TimeInterval
        /// The latest real sound on either track, or the recording's start.
        var lastSound: TimeInterval
        /// A call app holds the microphone now.
        var callAppCapturing: Bool
        /// When a call app last let go of the microphone, if one has.
        var callAppReleasedAt: TimeInterval?
        /// A `rec.mic.*` problem is active: silence here proves nothing.
        var micFault: Bool
        var promptedAt: TimeInterval?
        var snoozedUntil: TimeInterval?
        /// Settings' `auto_stop`. Off, it never asks, and takes back a question already out.
        var enabled = true
    }

    /// How long the quiet must last: two minutes when a call app let go
    /// during it, or just before it began; ten otherwise.
    static func quietLimit(_ f: Facts) -> TimeInterval {
        guard let released = f.callAppReleasedAt, released >= f.lastSound - releaseLead else { return quietWithoutCall }
        return quietAfterCall
    }

    static func decide(_ f: Facts) -> Decision {
        guard f.enabled else { return f.promptedAt == nil ? .wait : .withdraw }
        if let prompted = f.promptedAt {
            if f.lastSound > prompted || f.callAppCapturing || f.micFault { return .withdraw }
            return f.now - prompted >= grace ? .stop : .wait
        }
        if let until = f.snoozedUntil, f.now < until { return .wait }
        if f.callAppCapturing || f.micFault { return .wait }
        return f.now - f.lastSound >= quietLimit(f) ? .prompt : .wait
    }
}
