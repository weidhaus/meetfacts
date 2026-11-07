import Foundation

/// Notices that you are probably in a meeting, so meetfacts can offer to record it.
///
/// Deliberately built on signals meetfacts already has: which apps are playing
/// audio, plus the calendar when it is enabled. No Accessibility permission, no
/// reading other apps' windows — the cost of a false negative is a missed
/// reminder, and the cost of another permission prompt is worse.
enum MeetingDetector {
    /// Apps whose audio is, on its own, a strong signal of a call. Chrome is
    /// deliberately absent: it plays audio for YouTube just as readily, so it
    /// only counts when a calendar event agrees.
    static let dedicatedMeetingApps: Set<String> = [
        "us.zoom.xos",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager",
        "com.hnc.Discord",
        "com.tinyspeck.slackmacgap",
        "net.whatsapp.WhatsApp",
        "com.apple.FaceTime",
    ]

    /// Browsers, which only indicate a meeting alongside a calendar event.
    static let browsers: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "org.mozilla.firefox",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
    ]

    /// Apps that hold the microphone for a call: a dedicated meeting app, or a
    /// browser running one. Auto-stop watches these let go of it.
    static let callApps = dedicatedMeetingApps.union(browsers)

    /// Call apps meetfacts never suggests recording for. WhatsApp plays voice
    /// messages and holds the microphone to record them, so it read as a call
    /// far more often than it was one, and the owner asked for no suggestions
    /// (2026-11-07). A recording started by hand during a WhatsApp call is
    /// still named after it and still stops when the call ends: only the
    /// suggestion is gone.
    static let neverSuggested: Set<String> = ["net.whatsapp.WhatsApp"]

    enum Signal: Equatable {
        /// A meeting-capable app is playing audio while the microphone is in
        /// use — the strongest signal, and the one that needs no calendar.
        case callInProgress(String)
        /// A dedicated meeting app is playing audio.
        case meetingApp(String)
        /// A browser is playing audio during a calendar event with a call link.
        case browserDuringEvent(String)
        /// A calendar event with a call link is happening, nothing audible yet.
        case calendarOnly
    }

    /// Decide from already-gathered facts, so this is testable without a Mac
    /// in a meeting.
    static func signal(
        audibleBundleIDs: Set<String>, calendarMeeting: MeetingContext?,
        capturingBundleIDs: Set<String> = []
    ) -> Signal? {
        // An app capturing your microphone is in a conversation. This is the
        // signal that catches Google Meet in a browser with no calendar — the
        // case no amount of app-versus-browser reasoning can separate from a
        // video — and it rejects a Slack chime, which never touches the mic.
        //
        // Asking *which* app captures, rather than whether the device is busy,
        // is what keeps holdfn out of it: holdfn holds the microphone open for
        // its whole idle window, so a device-level check would report a meeting
        // most of the day.
        let capturing = capturingBundleIDs.subtracting(neverSuggested)
        let audible = audibleBundleIDs.subtracting(neverSuggested)
        if let app = callApps.first(where: { capturing.contains($0) }) {
            return .callInProgress(app)
        }
        if let app = dedicatedMeetingApps.first(where: { audible.contains($0) }) {
            return .meetingApp(app)
        }
        // A browser alone proves nothing — it is just as likely to be a video.
        if let meeting = calendarMeeting, meeting.platform != nil {
            if let browser = browsers.first(where: { audible.contains($0) }) {
                return .browserDuringEvent(browser)
            }
            return .calendarOnly
        }
        return nil
    }

    /// One look at the machine: the apps playing audio, the apps holding
    /// the microphone, and the calendar's meeting when `calendar` is on.
    /// Gathered once, so the signal and the context are read from the same
    /// moment and the processes are not walked again for the context.
    struct Look: Sendable {
        let processes: [AudioProcesses.Process]
        let capturing: Set<String>
        let meeting: MeetingContext?

        /// Off the main thread is fine: CoreAudio, NSRunningApplication and
        /// the shared calendar store (`CalendarLookup`) all take any thread.
        static func now(calendar: Bool) -> Look {
            Look(
                processes: AudioProcesses.all(), capturing: AudioProcesses.capturingBundleIDs(),
                meeting: calendar ? CalendarLookup.meeting() : nil)
        }

        var audible: Set<String> { Set(processes.compactMap(\.bundleID)) }

        var signal: Signal? {
            MeetingDetector.signal(audibleBundleIDs: audible, calendarMeeting: meeting, capturingBundleIDs: capturing)
        }

        /// Everything meetfacts can say about the meeting happening now.
        var context: MeetingContext? {
            var context = meeting
            // Name the app even when the calendar knows nothing, so a transcript
            // from an ad-hoc call still records what it was.
            let audible = audible
            if let app = callApps.first(where: { capturing.contains($0) })
                ?? dedicatedMeetingApps.first(where: { audible.contains($0) })
            {
                var resolved = context ?? MeetingContext()
                if resolved.platform == nil {
                    resolved.platform = processes.first { $0.bundleID == app }?.name ?? app
                }
                resolved.sources = (resolved.sources + ["audio"]).sorted()
                context = resolved
            }
            return context.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// Live check against the current machine state.
    static func currentSignal() -> Signal? {
        Look.now(calendar: Config.calendarActive()).signal
    }

    /// Everything meetfacts can say about the meeting happening now.
    static func currentContext() -> MeetingContext? {
        Look.now(calendar: Config.calendarActive()).context
    }
}
