import Foundation
import Synchronization

/// Optional user config at ~/.config/meetfacts/config.json:
///
///     {
///       "recordings_dir": "~/Recordings",
///       "transcription": { "enabled": true, "engine": "parakeet" },
///       "mic_voice_processing": true,
///       "on_stop": "my-hook"
///     }
///
/// Resolution order for the recordings root: --out flag > config file >
/// ~/Recordings. `on_stop` is a shell command spawned with the session
/// directory as its argument — after the transcript is written, or right
/// after recording when transcription is disabled.
enum Config {
    /// Where the settings live.
    ///
    /// Overridable through MEETFACTS_CONFIG so a test can point somewhere disposable.
    /// Without it `selftest` deleted and rewrote the real file — it restored a
    /// copy afterwards, but a crash in between would not have, and it printed
    /// "is not valid JSON" against the user's own path while doing it. A check
    /// that edits live settings to prove a parser works is a bad trade.
    static var path: URL {
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/meetfacts/config.json")
    }

    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Recordings", isDirectory: true)

    /// The configured recordings root, or nil if no config file / no key.
    static func recordingsDir() -> URL? {
        guard let dir = load()?["recordings_dir"] as? String, !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// Shell command to spawn after each session's transcript is written (or
    /// after recording, if transcription is disabled), or nil.
    static func onStop() -> String? {
        guard let cmd = load()?["on_stop"] as? String, !cmd.isEmpty else { return nil }
        return cmd
    }

    /// Whether finished recordings are transcribed automatically. Default on.
    static func transcriptionEnabled() -> Bool {
        transcription()?["enabled"] as? Bool ?? true
    }

    /// Configured engine name: "parakeet", "parakeet-v2", "cohere-nano" or
    /// "omlx" — the server's speech models (`LocalModel.speech`). The
    /// coordinator warns and falls back to parakeet for anything else.
    static func transcriptionEngine() -> String {
        transcription()?["engine"] as? String ?? "parakeet"
    }

    /// The oMLX speech model named for transcription, or nil: `prepare()` then
    /// resolves to the single speech model served, or says to choose one.
    static func transcriptionModel() -> String? {
        guard let model = transcription()?["model"] as? String, !model.isEmpty else { return nil }
        return model
    }

    /// Whether a recording shows a live transcript while it records, on its
    /// page in the library (`LiveTranscript`). Default on.
    static func liveTranscriptEnabled() -> Bool {
        load()?["live_transcript"] as? Bool ?? true
    }

    /// Whether a name two signals agree on is given to a voice straight away
    /// (`speaker_names` = "auto"), or waits for Approve like every other
    /// suggestion ("ask", the default). `SpeakerSuggestions`.
    static func speakerNamesAutomatic() -> Bool {
        load()?["speaker_names"] as? String == "auto"
    }

    /// Your name, shown for your own track instead of "me" in every
    /// recording (`your_name`); nil while unset. `YourName`.
    static func yourName() -> String? {
        guard let name = (load()?["your_name"] as? String)?.trimmingCharacters(in: .whitespaces),
            !name.isEmpty else { return nil }
        return name
    }

    /// Whether the system track is speaker-diarized after transcription so
    /// "them" becomes per-voice labels (or known names). Default on; needs
    /// the diarization models installed (Settings › Models), and
    /// falls back to the plain "them" label without them.
    static func diarizationEnabled() -> Bool {
        transcription()?["diarization"] as? Bool ?? true
    }

    /// Speaker-clustering distance threshold. Lower splits more eagerly.
    /// Defaults to the meeting-calibrated value in SpeakerDiarizer.
    static func diarizationThreshold() -> Double? {
        transcription()?["diarization_threshold"] as? Double
    }

    /// The voice-note drop folder (VoiceNotes.swift):
    ///
    ///     "voice_notes": { "enabled": true, "folder": "~/Transcribe", "markdown": false }
    ///
    /// Off by default, because switching it on creates folders in your home.
    /// Set from the menu bar (Voice notes), which applies it at once, or with
    /// `meetfacts config --voice-notes on`, which needs a restart.
    static func voiceNotesEnabled() -> Bool { voiceNotes()?["enabled"] as? Bool ?? false }

    static let defaultVoiceNotesFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Transcribe", isDirectory: true)

    /// The folder holding Inbox, Output and Done.
    static func voiceNotesFolder() -> URL {
        guard let dir = voiceNotes()?["folder"] as? String, !dir.isEmpty else {
            return defaultVoiceNotesFolder
        }
        return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// Write <name>.md with a date header instead of plain <name>.txt.
    static func voiceNotesMarkdown() -> Bool { voiceNotes()?["markdown"] as? Bool ?? false }

    /// Write one key inside "voice_notes", keeping the rest of it.
    static func setVoiceNotes(_ key: String, to value: Any) throws {
        var section = voiceNotes() ?? [:]
        section[key] = value
        try set("voice_notes", to: section)
    }

    private static func voiceNotes() -> [String: Any]? {
        load()?["voice_notes"] as? [String: Any]
    }

    /// Preferred microphone uid, or nil to follow the system default.
    static func inputDeviceUID() -> String? {
        guard let uid = load()?["input_device"] as? String, !uid.isEmpty else { return nil }
        return uid
    }

    /// Apps whose audio is never what you meant to record.
    ///
    /// Music, not voices. A meeting recording with someone's playlist mixed
    /// into it is worse than useless — it is a transcript full of song lyrics
    /// attributed to whoever was talking over them.
    ///
    /// Excluded by default, and removable: the list is written into the config
    /// the first time the menu is used, so it is a starting position rather
    /// than a rule. YouTube is deliberately absent — it is a browser tab, and
    /// a process tap captures a process; there is no way to take the tab's
    /// audio out without taking the whole browser's, which would cost you
    /// every call made in one.
    static let defaultMuted = [
        "com.spotify.client",
        "com.apple.Music",
        "com.apple.TV",
        "tv.plex.desktop",
        "com.soundcloud.desktop",
    ]

    /// Which system audio to capture.
    ///
    ///     "system_audio": { "mode": "exclude", "apps": ["com.spotify.client"] }
    ///
    /// mode is "all", "only", or "exclude"; apps are bundle ids as listed by
    /// `meetfacts devices`. With nothing stored the default is *not* everything:
    /// it is everything except the players above.
    static func systemAudioScope() -> SystemAudioRecorder.Scope {
        guard let section = load()?["system_audio"] as? [String: Any] else {
            return .excluding(defaultMuted)
        }
        let apps = (section["apps"] as? [String])?.filter { !$0.isEmpty } ?? []
        switch (section["mode"] as? String)?.lowercased() {
        case "only" where !apps.isEmpty: return .only(apps)
        case "exclude" where !apps.isEmpty: return .excluding(apps)
        default: return .everything
        }
    }

    /// Whether meetfacts may read the calendar for meeting titles and attendees.
    /// Off by default — a calendar is a lot to ask for, and meetfacts records
    /// perfectly well without one.
    /// The stored preference, whatever the licence says. Read by the settings
    /// UI, so a choice made during a trial is still there afterwards.
    static func calendarEnabled() -> Bool { load()?["calendar_enabled"] as? Bool ?? false }

    /// Whether every recording starts by asking the others (`Consent`). Off
    /// unless switched on in Settings.
    static func consentEnabled() -> Bool { load()?["consent_enabled"] as? Bool ?? false }

    /// Whether the welcome window has been shown (`OnboardingWindow`).
    static func onboarded() -> Bool { load()?["onboarded"] as? Bool ?? false }

    /// Whether calendar lookup actually runs. Pro, and gated in one place so
    /// no caller has to remember to ask.
    static func calendarActive() -> Bool { ProFeature.calendar.isActive() }

    /// Whether a recording the meeting has left is stopped, after asking
    /// (`AutoStop`). On unless switched off in Settings; read every second,
    /// so switching it off reaches a recording already running.
    static func autoStopEnabled() -> Bool { load()?["auto_stop"] as? Bool ?? true }

    /// Whether a finished transcript says so with a notification.
    static func notifyTranscriptReady() -> Bool { load()?["notify_transcript_ready"] as? Bool ?? true }

    /// Whether to notice a meeting has started and offer to record it.
    static func meetingRemindersEnabled() -> Bool {
        load()?["meeting_reminders"] as? Bool ?? true
    }

    /// Whether action items are pushed into Apple Reminders.
    static func remindersEnabled() -> Bool { load()?["reminders_enabled"] as? Bool ?? false }

    /// Which Reminders list, by title. nil means the system default.
    static func remindersList() -> String? {
        guard let name = load()?["reminders_list"] as? String, !name.isEmpty else { return nil }
        return name
    }

    /// Whether a summary is generated after each transcript. Off by default:
    /// it needs a model, and nothing should quietly start using one.
    static func summaryEnabled() -> Bool { load()?["summary_enabled"] as? Bool ?? false }

    /// What ⌘Q does while the window is open.
    ///
    /// Defaults to closing the window, because Meetfacts is a recorder: the
    /// reflex that closes a document should not also stop a recording that is
    /// running in the background.
    static func commandQQuits() -> Bool { load()?["cmd_q_quits"] as? Bool ?? false }

    /// Whether a generated summary may name an otherwise unnamed session.
    ///
    /// On by default, which is only safe because of how narrow it is: it
    /// replaces a date and nothing else. A calendar title or a name someone
    /// typed is never overwritten.
    static func autoNameSessions() -> Bool { load()?["auto_name"] as? Bool ?? true }

    /// The model the user actually named, or nil when nothing is set.
    ///
    /// A bare string now: oMLX identifies models by whatever the server calls
    /// them — a directory name, or an alias set in its dashboard — so there is
    /// no catalogue to validate against. An unknown name is reported by the
    /// engine's availability check rather than silently swapped for a default.
    static func summaryModelChoice() -> String? {
        guard let id = load()?["summary_model"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// The template a summary uses when nothing picks another
    /// (`SummaryTemplate.resolve`); nil is General.
    static func summaryTemplateDefault() -> String? {
        guard let id = load()?["summary_template"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// Whether a keyword in a meeting's title picks its template. On by
    /// default: the page always says which template was used and why, and
    /// one click changes it.
    static func summaryTemplateAutomatic() -> Bool { load()?["summary_template_auto"] as? Bool ?? true }

    /// Meeting titles remembered with a template ("weekly sync" → project
    /// status), keyed by `SummaryTemplate.titleKey`. A recurring meeting
    /// gets the template chosen for it once.
    static func summaryTemplateTitles() -> [String: String] {
        load()?["summary_template_titles"] as? [String: String] ?? [:]
    }

    static func rememberTemplate(_ id: String?, forTitle title: String) throws {
        var titles = summaryTemplateTitles()
        titles[SummaryTemplate.titleKey(title)] = id
        if titles.isEmpty { try remove("summary_template_titles") } else { try set("summary_template_titles", to: titles) }
    }

    /// Whether the Notes panel opens by itself when a recording starts.
    static func notesOpenOnRecord() -> Bool { load()?["notes_on_record"] as? Bool ?? false }

    /// Where oMLX is listening, when it is not on this Mac's default port.
    ///
    /// A whole address rather than a port, because the useful case is not a
    /// moved port — it is a Mac Studio under the desk doing the work for a
    /// laptop. Worth saying out loud: pointing this somewhere else sends the
    /// transcript to that machine. It stays off the internet, but "on this
    /// Mac" becomes "on that one".
    ///
    /// With no `omlx_host` of its own, Meetfacts follows the address HoldFn
    /// is set to (`siblingHost()`), but only a loopback one: a port moved on
    /// this Mac is the friction worth saving. A server on another machine is
    /// where transcripts would go, and that is Meetfacts' own setting to
    /// make — never something an update or the other app's file decides.
    static func omlxHost() -> URL? { omlxTransport().host }

    /// The oMLX address the user deliberately allowed to be used over plain
    /// HTTP, normalized the same way `omlxHost()` is so the two can be
    /// compared at all.
    ///
    /// Stored as the whole address rather than a flag so the permission cannot
    /// outlive the server it was given for. Hand-editing this file to point
    /// `omlx_host` at an `http://` machine therefore does not start sending to
    /// it; that still needs this key to name the same address.
    static func omlxInsecureOptIn() -> String? { omlxTransport().insecureOptIn }

    /// The oMLX address and the plain-HTTP permission, from one read of the
    /// file.
    ///
    /// Together rather than separately because the engine compares them: a
    /// permission is for one address, and reading the two halves from two
    /// reads would let a file rewritten in between be answered with one key
    /// from before it and one from after. Both are normalized through
    /// `OMLXEngine.address(_:)`, which is also what makes them comparable at
    /// all.
    static func omlxTransport() -> (host: URL?, insecureOptIn: String?) {
        let object = load()
        var host: URL?
        if let typed = object?["omlx_host"] as? String {
            host = OMLXEngine.address(typed)
        }
        // No address of its own: follow the one HoldFn is set to, when it is
        // on this Mac (`siblingHost` answers nil for any other).
        if host == nil, let typed = siblingHost() {
            host = OMLXEngine.address(typed)
        }
        var allowed: String?
        if let named = object?["omlx_insecure_ok"] as? String, !named.isEmpty {
            allowed = OMLXEngine.address(named)?.absoluteString
        }
        return (host, allowed)
    }

    /// HoldFn's `omlx_host`, when it has one and it is on this Mac.
    ///
    /// Loopback only. Following a remote one would send transcripts, with
    /// calendar titles and names, to another machine with nobody asking
    /// Meetfacts, and would leave "Use This Mac" — which clears Meetfacts'
    /// own address — snapping back to it.
    ///
    /// Read-only: HoldFn's file is another application's, and Meetfacts has
    /// no business editing it — the same rule `OMLXKey` applies to oMLX's
    /// own settings. A file that is not there, or does not parse, answers
    /// nil and Meetfacts runs on its own config or the default port.
    ///
    /// Overridable through MEETFACTS_SIBLING_CONFIG so a check can point it
    /// at a fixture, as `path` is by MEETFACTS_CONFIG.
    static func siblingHost() -> String? {
        let url: URL
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_SIBLING_CONFIG"],
            !override.isEmpty
        {
            url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        } else {
            url = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/holdfn/config.json")
        }
        guard let data = try? Data(contentsOf: url),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let host = object["omlx_host"] as? String, !host.isEmpty,
            OMLXEngine.isLoopback(OMLXEngine.address(host)?.host())
        else { return nil }
        return host
    }

    // MARK: - Audio cleanup

    /// The audio-cleanup section: what happens to a finished session's audio
    /// once its transcript exists. See `AudioCleanup` for what the modes do.
    private static func audioCleanup() -> [String: Any]? {
        load()?["audio_cleanup"] as? [String: Any]
    }

    /// The mode, or `.off`: audio stays until the session is deleted.
    static func audioCleanupMode() -> AudioCleanupMode {
        guard let mode = audioCleanup()?["mode"] as? String,
            let parsed = AudioCleanupMode(rawValue: mode)
        else { return .off }
        return parsed
    }

    /// The age `afterDays` deletes at. A hand-edited file outside the range
    /// is clamped into it rather than refused.
    static func audioCleanupDays() -> Int {
        let days = audioCleanup()?["days"] as? Int ?? AudioCleanup.defaultDays
        return min(max(days, AudioCleanup.daysRange.lowerBound), AudioCleanup.daysRange.upperBound)
    }

    /// Write one key inside "audio_cleanup", keeping the rest of it.
    static func setAudioCleanup(_ key: String, to value: Any) throws {
        var section = audioCleanup() ?? [:]
        section[key] = value
        try set("audio_cleanup", to: section)
    }

    /// Transcript characters per summary request, overriding the model's own
    /// figure. Set when someone wants a bigger window than the default, or a
    /// smaller one because a long request is taking too long on their machine.
    static func summaryContext() -> Int? {
        guard let value = load()?["summary_context"] as? Int, value > 0 else { return nil }
        return value
    }

    /// Window preferences. View state rather than behaviour, but a preference
    /// that forgets itself between openings is not a preference.
    static func sessionSort() -> String? { load()?["session_sort"] as? String }

    /// Which accent the window wears. See Studio.Theme.
    static func theme() -> String? { load()?["theme"] as? String }

    /// Light / dark / system for the sessions window.
    static func appearanceMode() -> String? { load()?["appearance"] as? String }

    static func remove(_ key: String) throws { try remove([key]) }

    /// Several keys, in one atomic write.
    static func remove(_ keys: [String]) throws {
        guard var object = try settings() else { return }
        for key in keys { object.removeValue(forKey: key) }
        try write(object)
    }

    /// Settings of features that are gone. 1.2.16 removed the ntfy alerts,
    /// and a file from before still held the server's address and its
    /// token, in plain text.
    static let retiredKeys = ["alerts_ntfy_url", "alerts_ntfy_token"]

    /// At launch: `retiredKeys` out of the file, in one atomic write, and no
    /// write at all when none is there. A file that can't be read is left
    /// exactly as it is (`load` has kept a copy and said so), and nothing
    /// here stops the launch.
    static func dropRetiredKeys() {
        guard let object = try? settings(), retiredKeys.contains(where: { object[$0] != nil }) else { return }
        do {
            try remove(retiredKeys)
            logError(Data("removed the old ntfy settings from \(path.path)\n".utf8))
        } catch {
            logError(Data("could not remove the old ntfy settings from \(path.path): \(error)\n".utf8))
        }
    }

    /// The whole file, in one atomic write — to the file a link names, as
    /// one renamed onto the link itself replaced a dotfiles link with a
    /// plain file. Settings are this account's own, and an atomic write
    /// lands with the default umask — readable by every account on the Mac.
    private static func write(_ object: [String: Any]) throws {
        let file = path.resolvingSymlinksInPath()
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Write a single top-level key, preserving everything else in the file.
    static func set(_ key: String, to value: Any) throws {
        var object = try settings() ?? [:]
        object[key] = value
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(object)
    }

    /// Write one key inside "transcription", keeping the rest of it.
    static func setTranscription(_ key: String, to value: Any) throws {
        var section = transcription() ?? [:]
        section[key] = value
        try set("transcription", to: section)
    }

    private static func transcription() -> [String: Any]? {
        load()?["transcription"] as? [String: Any]
    }

    /// Apple voice processing (acoustic echo cancellation) on the mic, so
    /// speaker playback doesn't bleed into the mic track and get transcribed
    /// as "me". Default off — the live voice unit ducks all other playback,
    /// and on headphones there's no echo to cancel anyway. Set true when
    /// recording meetings through the speakers.
    static func micVoiceProcessing() -> Bool {
        load()?["mic_voice_processing"] as? Bool ?? false
    }

    /// config.json exists but can't be read or doesn't parse. Meetfacts
    /// then runs on its defaults, `set` and `remove` refuse, and a copy is
    /// kept (`load`). Consent fails closed while it is true.
    static func isUnreadable() -> Bool {
        FileManager.default.fileExists(atPath: path.path) && load() == nil
    }

    /// Why `set` and `remove` refuse while the file can't be read: a file
    /// written from nothing but the one key would replace every other
    /// setting in it — the recordings folder, the hook, the summary server.
    struct Unreadable: LocalizedError, CustomStringConvertible {
        var description: String {
            "Meetfacts can’t read its settings file, \((Config.path.path as NSString).abbreviatingWithTildeInPath), "
                + "so it changes nothing in it. Fix the file or move it away, then try again."
        }
        var errorDescription: String? { description }
    }

    /// What `set` and `remove` start from: nil when there is no file.
    private static func settings() throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        guard let object = load() else { throw Unreadable() }
        return object
    }

    /// The broken contents already reported, so a file read every second
    /// is warned about, and copied, once.
    private static let reported = Mutex<Data?>(nil)

    /// Parse the config file. A malformed config is reported on stderr rather
    /// than silently ignored — recordings landing in an unexpected place is
    /// worse than a warning — and a copy is kept beside it
    /// (`config.json.broken-<date>`), in case anything does write over it.
    static func load() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let data = try? Data(contentsOf: path)
        if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return json }
        let bytes = data ?? Data()
        guard reported.withLock({ last in defer { last = bytes }; return last != bytes }) else { return nil }
        let copy = data.flatMap { try? SetAside.keep(path, "broken", copying: $0) }
        logError(Data(
            ("warning: \(path.path) can’t be read — using defaults, changing nothing in it"
                + (copy.map { "; a copy is kept as \($0.lastPathComponent)" } ?? "") + "\n").utf8))
        return nil
    }

    /// Recordings folders to finish sessions in: `current` first, then those
    /// sessions were made in before it, newest first (`rememberRoot`). A
    /// folder changed in Settings › General still has its queued,
    /// uncompressed or crash-cut sessions finished at the next launch; the
    /// library shows the current one only.
    static func recordingRoots(current: URL, _ defaults: UserDefaults = .standard) -> [URL] {
        let known = (defaults.stringArray(forKey: rootsKey) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        return ([current] + known).reduce(into: []) { roots, root in
            if !roots.contains(where: { TranscriptionCoordinator.samePath($0, root) }) { roots.append(root) }
        }
    }

    /// Remember `root` as the newest folder sessions are made in, keeping
    /// the `rootsKept` most recent.
    /// Written, and logged, only when the list changes: it is asked at
    /// every launch and every start.
    static func rememberRoot(_ root: URL, _ defaults: UserDefaults = .standard) {
        let roots = recordingRoots(current: root, defaults).prefix(rootsKept).map(\.standardizedFileURL.path)
        guard defaults.stringArray(forKey: rootsKey) != roots else { return }
        defaults.set(roots, forKey: rootsKey)
        logError(Data("recordings folders remembered: \(roots.joined(separator: ", "))\n".utf8))
    }

    static let rootsKept = 5
    private static let rootsKey = "recordings_roots"

    /// Resolve the recordings root from an optional CLI override.
    static func resolveRoot(cliOverride: String?) -> URL {
        if let cliOverride {
            return URL(
                fileURLWithPath: (cliOverride as NSString).expandingTildeInPath,
                isDirectory: true
            )
        }
        return recordingsDir() ?? defaultRoot
    }
}

/// A file Meetfacts could not read, kept beside itself under a dated name
/// (`speakers.json.corrupt-2026-11-07-134512`) rather than written over: it
/// may be the only copy of settings or voices someone could still mend.
enum SetAside {
    /// Move `url` aside — or, given its bytes, keep a copy of them — never
    /// over an existing file. A copy of bytes already kept is not made again.
    @discardableResult
    static func keep(_ url: URL, _ label: String, copying data: Data? = nil, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        if let data, let same = kept(url, label).first(where: { (try? Data(contentsOf: $0)) == data }) { return same }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = "\(url.lastPathComponent).\(label)-\(stamp.string(from: now))"
        var dest = url.deletingLastPathComponent().appendingPathComponent(base)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = url.deletingLastPathComponent().appendingPathComponent("\(base)-\(n)")
            n += 1
        }
        if let data {
            // Owner-only from the first byte, as `Config` writes settings,
            // and never over a file already there.
            let fd = open(dest.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try file.write(contentsOf: data)
                try file.close()
            } catch {
                try? fm.removeItem(at: dest)
                throw error
            }
        } else {
            try fm.moveItem(at: url, to: dest)
        }
        return dest
    }

    /// What `keep` has kept of `url`, oldest first.
    static func kept(_ url: URL, _ label: String) -> [URL] {
        let prefix = "\(url.lastPathComponent).\(label)-"
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        return entries.filter { $0.lastPathComponent.hasPrefix(prefix) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
