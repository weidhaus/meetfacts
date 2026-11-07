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
    /// Certain causes, said within a minute: a Record System Audio From that
    /// leaves the call app out, and a system track that has never carried
    /// signal on a Mac that has never recorded system audio — almost always
    /// the Screen & System Audio Recording permission.
    static let neverHeardLimit: TimeInterval = 60
    /// A system track that carried signal and went quiet may only mean the
    /// others are muted, so it waits three minutes — and is never said while
    /// you are the one talking: when you present, their silence is expected,
    /// and an alert mid-presentation is worse than a late alarm. A track that
    /// never carried signal, on a Mac where system audio has worked, waits as
    /// long (a lobby), but talking does not quiet it: a permission macOS reset
    /// loses a normal two-way call, which is all talking.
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
        /// Some recording on this Mac has carried system audio, so the
        /// permission was granted and silence is more likely a lobby.
        var workedOnThisMac = false
        /// Record System Audio From leaves out the call app on the
        /// microphone (`leftOut(by:callApps:)`).
        var scopeLeavesOutCall = false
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
        // Before any lobby rule: a scope without the call app is certain.
        if f.scopeLeavesOutCall { return quiet > neverHeardLimit }
        // Never carried signal in this recording: the permission, or (where
        // system audio has worked) a lobby. Talking says nothing either way.
        guard f.systemHeard else { return quiet > (f.workedOnThisMac ? wentQuietLimit : neverHeardLimit) }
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

    // MARK: - What the alarm says

    /// The ids `words` can raise: `rec.system.quiet` is a warning, the other critical (`Health.severity`).
    static let ids = ["rec.system.silent", "rec.system.quiet"]

    struct Words: Equatable {
        let id: String
        let text: String
        let detail: String
        let link: String
    }

    /// What the alarm says once `them` holds, most certain cause first.
    ///
    /// A scope that leaves the call app out is certain, so it is named. A
    /// track that never carried signal used to be blamed on the permission
    /// every time — a critical badge and a push saying "Allow…" for joining
    /// early, a lobby, a call nobody had spoken in. Once system audio has
    /// worked on this Mac the permission has been granted (macOS has no
    /// public way to ask whether it still is), so that is "not yet", a
    /// warning that names the permission as the other possibility — a macOS
    /// update or a re-signed build can reset it; only a Mac that never
    /// recorded any is told outright to allow it.
    static func words(heardThisRecording: Bool, workedOnThisMac: Bool, leftOut app: String?) -> Words {
        if let app {
            return Words(
                id: "rec.system.silent", text: "\(app) isn’t being recorded",
                detail: "Record System Audio From leaves out \(app), so the other side of your call is missing. "
                    + "Choose Everything in the Meetfacts menu, then stop and start the recording.",
                link: AppLink.menu)
        }
        if heardThisRecording {
            return Words(
                id: "rec.system.silent", text: "No sound from your call is being recorded",
                detail: "Nothing from other apps for minutes while a call is on. Check that your call app is "
                    + "included in Record System Audio From; Sound Check shows what is playing.",
                link: AppLink.soundCheck)
        }
        if workedOnThisMac {
            return Words(
                id: "rec.system.quiet", text: "No sound from the other side yet",
                detail: "Nothing from other apps has been recorded since the call began — expected in a lobby "
                    + "or before anyone speaks. If they are talking, Sound Check shows what is playing; if macOS "
                    + "reset the permission, allow Meetfacts under Privacy & Security › Screen & System Audio Recording.",
                link: AppLink.soundCheck)
        }
        return Words(
            id: "rec.system.silent", text: "No sound from your call is being recorded",
            detail: "A call has been on for over a minute and nothing from other apps has been recorded. "
                + "Allow Meetfacts under Privacy & Security › Screen & System Audio Recording.",
            link: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    /// The call app the recording's Record System Audio From leaves out: not
    /// on an "only these" list, or on an "everything except" one — when no
    /// call app on the microphone is let in. nil when one is, or the scope is everything.
    static func leftOut(by scope: SystemAudioRecorder.Scope, callApps: Set<String>) -> String? {
        let apps = callApps.sorted()
        switch scope {
        case .everything: return nil
        case .only(let ids): return apps.contains(where: ids.contains) ? nil : apps.first
        case .excluding(let ids): return apps.allSatisfy(ids.contains) ? apps.first : nil
        }
    }

    /// Whether any recording on this Mac has carried system audio: proof the
    /// Screen & System Audio Recording permission was granted.
    static var systemAudioWorked: Bool { UserDefaults.standard.bool(forKey: workedKey) }

    static func noteSystemAudioWorked() {
        guard !systemAudioWorked else { return }
        UserDefaults.standard.set(true, forKey: workedKey)
    }

    private static let workedKey = "system_audio_worked"
}
