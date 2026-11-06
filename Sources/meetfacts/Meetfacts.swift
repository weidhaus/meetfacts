import AVFoundation
import AppKit
import ArgumentParser
import Foundation

@main
struct Meetfacts: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "meetfacts",
        abstract: "Local meeting recorder + transcriber. Records mic and system audio as two tracks, then transcribes on-device.",
        subcommands: [Run.self, Doctor.self, ModelsCommand.self, Devices.self, MeetingCommand.self, NotifyCommand.self, SummarizeCommand.self, ConfigCommand.self, Install.self, BundleCommand.self, Speakers.self, Diarize.self, SessionsCommand.self, SelfTest.self],
        defaultSubcommand: Run.self
    )

    /// Before any subcommand, because every one of them reads settings, the
    /// licence or the speaker registry out of a directory the rebrand renamed.
    static func main() {
        // Before anything can reach a FluidAudio loader: Meetfacts does not
        // fetch models, whichever subcommand this turns out to be.
        ModelFetch.forbid()
        Rebrand.migrateStateDirectories()
        main(nil)
    }
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run the menu-bar daemon (default)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        // Synchronous entry on purpose — see RunBlocking.swift. Awaiting
        // runMain instead would put NSApplication.run() inside a Task, which
        // leaves the main dispatch queue undrained for the life of the daemon.
        // The trial begins because the app opened — no account, no email, no
        // sign-up. Idempotent, so this is also what puts the keychain record
        // back after a delete-and-reinstall.
        Trial.startIfNeeded()
        try MainActor.assumeIsolated { try runMain() }
    }


    /// Another copy of this same app, already running.
    ///
    /// Launch Services only lists processes started from the bundle, so a
    /// terminal-run binary neither counts nor is counted — which is what makes
    /// this safe to check on every start.
    static func otherRunningInstance() -> pid_t? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .map(\.processIdentifier)
            .first { $0 != getpid() }
    }

    @MainActor
    private func runMain() throws {
        let root = Config.resolveRoot(cliOverride: out)

        // Ask Polar whether the stored licence is still good, if it has been
        // a week. Detached and unawaited: the answer lands in the keychain
        // and is read on the next launch or the next time the licence pane
        // opens, so nothing on the way to a working recorder waits on a
        // network that may not be there. A revocation that arrives mid-run
        // therefore applies from the next launch, which is deliberate —
        // taking a recording apart underneath somebody would be worse than
        // the day's grace inside the thirty we already give.
        LicenceStore.refreshInBackground()

        // One menu bar, one recorder. Double-clicking the app while the
        // LaunchAgent copy is already running used to start a second one: two
        // Ms in the menu bar, and two CoreAudio process taps created the
        // moment either started recording, which reconfigures the audio HAL
        // twice and stalls it audibly.
        if let running = Self.otherRunningInstance() {
            FileHandle.standardError.write(Data(
                "meetfacts is already running (pid \(running)) — leaving it alone\n".utf8))
            throw ExitCode(0)
        }

        // Sparkle relaunches the app through Launch Services after an update,
        // and Finder opens it the same way; neither copy is the one launchd
        // supervises. Give way to the LaunchAgent when there is one.
        if Updater.shouldHandOff(
            agent: Updater.agentDescription(), pid: getpid(), executable: Bundle.main.executablePath) {
            FileHandle.standardError.write(Data("handing over to the LaunchAgent \(LoginItem.label)\n".utf8))
            Updater.handOffToAgent()
            throw ExitCode(0)
        }

        // Report and carry on — this comment used to say "not fatal" directly
        // above a `throw`. meetfacts is LSUIElement, so exiting here means no
        // window, no icon and no message: a denied microphone made the app
        // permanently unlaunchable with no visible symptom. The failure is
        // shown in the menu bar instead, where it can be fixed.
        let checks = DoctorReport.run(recordingsRoot: root)
        if !DoctorReport.allOK(checks) {
            FileHandle.standardError.write(Data("startup checks reported problems:\n".utf8))
            DoctorReport.print(checks)
            // print() goes to stdout, which is block-buffered into the agent's
            // out.log — the report would sit unflushed and never be seen.
            fflush(stdout)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // Before anything can post: the delegate has to be in place for a
        // banner to be shown at all, and asking once here is what puts meetfacts
        // in System Settings → Notifications.
        Notifications.prepare()
        // Checks the feed on its own schedule; Sparkle asks permission before
        // the first one, so nothing reaches the network unannounced.
        Updater.shared.start()

        let controller = AppController(root: root)

        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler {
            FileHandle.standardError.write(Data("\nshutting down\n".utf8))
            MainActor.assumeIsolated { controller.shutdown() }
        }
        sigint.resume()
        signal(SIGINT, SIG_IGN)

        FileHandle.standardError.write(Data(
            "meetfacts up · recordings → \(root.path) · ^C to quit\n".utf8
        ))
        app.run()
    }
}

struct NotifyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "notify",
        abstract: "Post a test notification, to check it appears and carries meetfacts's icon."
    )

    @Flag(name: .long, help: "Send a test notification.")
    var test: Bool = false

    @Flag(name: .long, help: "Send the meeting notification, with its Start Recording button.")
    var meeting: Bool = false

    @Flag(name: .long, help: "Send a test push to the ntfy topic alerts go to.")
    var push: Bool = false

    func run() throws {
        if push {
            guard let url = Config.alertsNtfyURL(),
                  let request = Push.request(
                    title: "Meetfacts — test", body: "Alerts reach this device.", urgent: false,
                    url: url, token: Config.alertsNtfyToken())
            else {
                print("✗ no alerts_ntfy_url — set one with: meetfacts config --alerts-ntfy-url https://host/topic")
                throw ExitCode(1)
            }
            let status = try runBlocking {
                ((try await URLSession.shared.data(for: request)).1 as? HTTPURLResponse)?.statusCode ?? 0
            }
            guard (200..<300).contains(status) else {
                print("✗ \(url.absoluteString) answered HTTP \(status)\(status == 401 || status == 403 ? " — check the token" : "")")
                throw ExitCode(1)
            }
            print("✓ pushed to \(url.absoluteString)")
            return
        }
        guard test || meeting else {
            print("nothing to do — pass --test to send one")
            return
        }

        // Report what is actually true rather than inferring it. The old
        // version decided from Bundle.main.bundleIdentifier, which is set even
        // for the bare binary because the plist is linked into it — so it
        // promised meetfacts's icon and then delivered Script Editor's.
        guard Notifications.isBundled else {
            print("✗ this is the bare binary — a notification from here wears the generic script icon")
            print()
            print("Run the copy inside the app wrapper to see the real icon:")
            print("  /Applications/meetfacts.app/Contents/MacOS/meetfacts notify --test")
            throw ExitCode(1)
        }

        // Read, never request. Asking from here is what made this command
        // report failure while the daemon was posting perfectly well.
        let status = Notifications.statusBlocking()
        print("system setting: \(Notifications.name(of: status))")
        print()

        if status == .denied {
            print("✗ notifications are switched off for meetfacts — the daemon cannot post either")
            print("  → System Settings → Notifications → meetfacts")
            throw ExitCode(1)
        }

        // The button only appears on the real thing, so --meeting posts the
        // actual meeting notification. Tapping it is handled by the running
        // daemon, which is the app Launch Services knows — not this process,
        // which exits in a moment.
        let (title, body, category) =
            meeting
            ? (
                "Meetfacts — a meeting looks live",
                "Not recording yet.",
                Notifications.Meeting.category
            )
            : ("Meetfacts — test", "If this shows the M with the amber dot, the icon is right.", nil as String?)

        if let error = Notifications.postBlocking(title: title, body: body, category: category) {
            // Expected, and not a fault in the setting. UserNotifications
            // serves apps that Launch Services launched; a copy started from a
            // terminal is not one, however correct its bundle path is. The
            // daemon is launched properly and is unaffected.
            print("! this copy cannot post through UserNotifications:")
            print("  \(error.localizedDescription)")
            print()
            print("  That is expected when the binary is run from a terminal — it is not the")
            print("  app Launch Services launched, so notifications are refused here whatever")
            print("  the setting says. The daemon is launched properly and is unaffected.")
            print()
            print("  Check it there instead: the menu bar shows a warning when notifications")
            print("  are off, and ~/Library/Logs/meetfacts.err.log records the result at startup.")
            print()
            print("Posting via AppleScript instead, so you still get one — with its icon.")
            notifyViaAppleScriptForTest()
            return
        }
        print("✓ posted — expect meetfacts's icon, the M with the amber dot")
    }
}

struct SummarizeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "summarize",
        abstract: "Summarize a session's transcript on this machine."
    )

    @Argument(help: "Session folder. Defaults to the most recent.")
    var session: String?

    @Flag(name: .long, help: "List the models oMLX is serving.")
    var models: Bool = false

    @Option(name: .long, help: "Model to use, as oMLX names it. Empty string clears the choice.")
    var model: String?

    @Flag(name: .long, help: "Turn on automatic summaries after each transcript.")
    var enable: Bool = false

    func run() throws {
        if models {
            try runBlocking { try await Self.listModels() }
            return
        }
        if let model {
            if model.isEmpty {
                try Config.remove("summary_model")
                print("✓ summary model cleared — Apple's on-device model leads again")
            } else {
                // Not validated against a catalogue, because there is not one:
                // oMLX serves whatever is in its model directory under
                // whatever name it was given. A name it does not know is
                // reported by the engine, with the list, rather than refused
                // here on a guess.
                try Config.set("summary_model", to: model)
                print("✓ summary model set to \(model)")
                try runBlocking { await Self.warnIfUnknown(model) }
            }
        }
        if enable {
            try Config.set("summary_enabled", to: true)
            print("✓ summaries will be generated after each transcript")
        }
        if model != nil || enable { return }

        let dir = try Speakers.resolveSession(session)
        let summary = try runBlocking { try await Summarizer.summarize(session: dir) }
        print()
        print(summary.rendered(title: dir.lastPathComponent))
    }

    private static func listModels() async throws {
        let engine = OMLXEngine(model: "")
        guard let served = try? await engine.models() else {
            print("oMLX is not running on this Mac.")
            print("It serves MLX models on Apple Silicon: https://github.com/jundot/omlx")
            print("Apple's on-device model needs nothing installed and works without it.")
            return
        }
        guard !served.isEmpty else {
            print("oMLX is running but serving no models.")
            print("Add one from its dashboard: http://localhost:8000/admin")
            return
        }
        let chosen = Config.summaryModelChoice()
        for name in served {
            print("\(name == chosen ? "•" : " ") \(name)")
        }
    }

    /// Say so immediately when the chosen name is not one oMLX knows, rather
    /// than leaving it to be discovered at the end of a long meeting.
    private static func warnIfUnknown(_ model: String) async {
        let engine = OMLXEngine(model: "")
        guard let served = try? await engine.models(), !served.isEmpty else { return }
        guard !served.contains(model) else { return }
        FileHandle.standardError.write(Data(
            "warning: oMLX is not serving \"\(model)\". It has: \(served.joined(separator: ", "))\n"
                .utf8))
    }
}

struct MeetingCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "meeting",
        abstract: "Show what meetfacts can tell about the meeting happening now."
    )

    @Flag(name: .long, help: "Grant calendar access and turn on calendar lookup.")
    var enableCalendar: Bool = false

    // Synchronous, like every other subcommand: the root is a ParsableCommand,
    // so an async run() here is never awaited and the command silently prints
    // help instead of doing anything. See RunBlocking.swift.
    func run() throws {
        if enableCalendar {
            // Captured before the request: once macOS has a denial on record it
            // returns immediately without prompting, and "denied" then means
            // something quite different from "you just said no".
            let before = CalendarLookup.authorization
            guard try runBlocking({ await CalendarLookup.requestAccess() }) else {
                switch before {
                case .denied, .restricted:
                    print("✗ calendar access is denied — macOS will not ask again")
                    print("  → System Settings → Privacy & Security → Calendars")
                default:
                    // Undetermined going in, refused coming out: nothing was
                    // recorded against meetfacts, so the request was never really
                    // meetfacts's. A command-line binary asks on behalf of whatever
                    // launched it, and that is the terminal.
                    print("✗ calendar access was refused without recording meetfacts at all")
                    print()
                    print("  A command-line binary asks on behalf of whatever launched it, so")
                    print("  this was attributed to your terminal rather than to meetfacts — which")
                    print("  is why meetfacts may not even appear under Calendars.")
                    print()
                    print("  Ask as meetfacts instead:  menu bar ▸ Enable calendar access…")
                    print("  The daemon runs as meetfacts.app, so that request is unambiguous.")
                }
                print()
                print("  (status before asking: \(CalendarLookup.name(of: before)))")
                throw ExitCode(1)
            }
            try Config.set("calendar_enabled", to: true)
            print("✓ calendar access granted and enabled")
            print()
        }

        print("calendar: \(Config.calendarEnabled() ? "enabled" : "off — Settings ▸ Meetings, or `meetfacts meeting --enable-calendar`")")
        if Config.calendarEnabled(), CalendarLookup.authorization != .fullAccess {
            print("  ⚠ enabled in config but access is not granted")
        }
        print("reminders: \(Config.meetingRemindersEnabled() ? "on" : "off")")
        print()

        let audible = AudioProcesses.all().compactMap(\.bundleID)
        print("apps playing audio: \(audible.isEmpty ? "none" : audible.joined(separator: ", "))")
        print()

        switch MeetingDetector.currentSignal() {
        case .callInProgress(let app):
            print("signal: \(app) is capturing your microphone — a call is in progress")
        case .meetingApp(let app): print("signal: \(app) is playing audio")
        case .browserDuringEvent(let browser): print("signal: \(browser) audible during a calendar meeting")
        case .calendarOnly: print("signal: a calendar meeting is happening, nothing audible yet")
        case nil: print("signal: no meeting detected")
        }
        print()

        guard let context = MeetingDetector.currentContext() else {
            print("no meeting context available")
            return
        }
        print("title:     \(context.title ?? "—")")
        print("platform:  \(context.platform ?? "—")")
        print("organizer: \(context.organizer ?? "—")")
        print("sources:   \(context.sources.joined(separator: "+"))")
        if context.attendees.isEmpty {
            print("attendees: — (calendar off, or the event lists none)")
        } else {
            print("attendees:")
            for a in context.attendees {
                print("  \(a.name)\(a.isOrganizer ? " (organizer)" : "")\(a.email.map { " <\($0)>" } ?? "")")
            }
        }
    }
}

struct Devices: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devices",
        abstract: "List microphones, and the apps currently playing audio."
    )

    func run() throws {
        print("Microphones")
        let mics = AudioDevices.inputs()
        if mics.isEmpty {
            print("  none found")
        } else {
            let current = AudioDevices.defaultInput()
            for d in mics {
                print("  \(d == current ? "*" : " ") \(d.name)")
                print("      uid: \(d.uid)")
            }
            print("  * = system default. Pass a name or uid to --input-device.")
        }

        print()
        print("Apps currently playing audio")
        let apps = AudioProcesses.all()
        if apps.isEmpty {
            print("  none — start playback first; this list only shows live audio processes")
        } else {
            for a in apps {
                print("  \(a.name)")
                print("      \(a.bundleID ?? "no bundle id — cannot be selected")")
            }
            print()
            print("  Set system_audio in the config file to record only some of these.")
        }
    }
}

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Show settings, or set where recordings are saved."
    )

    @Option(name: .long, help: "Set the recordings directory and save it to the config file.")
    var recordingsDir: String?

    @Option(name: .long, help: "Also push every alert to this ntfy topic URL (https://host/topic); \"off\" removes it.")
    var alertsNtfyUrl: String?

    @Option(name: .long, help: "ntfy access token for that topic.")
    var alertsNtfyToken: String?

    @Option(name: .long, help: "Transcribe audio dropped into ~/Transcribe/Inbox: on or off.")
    var voiceNotes: String?

    func run() throws {
        if alertsNtfyUrl != nil || alertsNtfyToken != nil {
            if let url = alertsNtfyUrl {
                if url == "off" {
                    try Config.remove("alerts_ntfy_url")
                    try Config.remove("alerts_ntfy_token")
                } else {
                    guard let parsed = URL(string: url),
                          Push.request(title: "", body: "", urgent: true, url: parsed, token: nil) != nil
                    else {
                        FileHandle.standardError.write(Data("not an ntfy topic URL: \(url)\n".utf8))
                        throw ExitCode(1)
                    }
                    try Config.set("alerts_ntfy_url", to: url)
                }
            }
            if let token = alertsNtfyToken { try Config.set("alerts_ntfy_token", to: token) }
            print("alerts → \(Config.alertsNtfyURL()?.absoluteString ?? "this Mac only")")
            print("Check it with: meetfacts notify --push")
            return
        }
        if let voiceNotes {
            try setVoiceNotes(voiceNotes)
            return
        }
        if let dir = recordingsDir {
            let expanded = (dir as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)

            // Create it now rather than failing at the start of a meeting.
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            guard FileManager.default.isWritableFile(atPath: url.path) else {
                FileHandle.standardError.write(Data("not writable: \(url.path)\n".utf8))
                throw ExitCode(1)
            }

            // Store the path as given, tilde and all, so it still points at the
            // right place if the home directory ever moves.
            try Config.set("recordings_dir", to: dir)
            print("recordings_dir = \(dir)")
            print("  resolves to: \(url.path)")
            print()
            print("Restart the daemon to pick it up:")
            print("  launchctl kickstart -k gui/$UID/com.meetfacts.Meetfacts")
            return
        }

        let file = Config.load()
        print("config: \(Config.path.path)\(file == nil ? "  (not present)" : "")")
        print()
        let configured = Config.recordingsDir()
        print("  recordings_dir     \(configured?.path ?? Config.defaultRoot.path)  (\(configured == nil ? "default" : "config"))")
        print("  transcription      \(Config.transcriptionEnabled() ? "on" : "off")")
        print("  engine             \(Config.transcriptionEngine())")
        print("  diarization        \(Config.diarizationEnabled() ? "on" : "off")")
        let micUID = Config.inputDeviceUID()
        let micName = micUID.flatMap { uid in
            AudioDevices.find(uid)?.name ?? "\(uid) (not connected)"
        }
        print("  microphone         \(micName ?? "system default")")
        switch Config.systemAudioScope() {
        case .everything:
            print("  system audio       everything")
        case .only(let apps):
            print("  system audio       only \(apps.joined(separator: ", "))")
        case .excluding(let apps):
            print("  system audio       everything except \(apps.joined(separator: ", "))")
        }
        print("  on_stop            \(Config.onStop() ?? "—")")
        print("  voice notes        \(Config.voiceNotesEnabled() ? "on · \(Config.voiceNotesFolder().path)" : "off")")
        print("  alerts             \(Config.alertsNtfyURL().map { "Mac + \($0.absoluteString)" } ?? "Mac only")")
        print()
        print("`--out` on `meetfacts run` overrides recordings_dir for that run.")
    }

    private func setVoiceNotes(_ value: String) throws {
        switch value.lowercased() {
        case "on":
            let folders = VoiceNoteFolders(root: Config.voiceNotesFolder())
            // Now rather than at launch, so a folder that cannot be made is
            // reported here and not in a log nobody reads.
            try folders.create()
            try Config.setVoiceNotes("enabled", to: true)
            print("voice_notes = on")
            print("  drop audio into:  \(folders.inbox.path)")
            print("  transcripts in:   \(folders.output.path)")
        case "off":
            try Config.setVoiceNotes("enabled", to: false)
            print("voice_notes = off (the folders are left as they are)")
        default:
            FileHandle.standardError.write(Data("--voice-notes takes on or off\n".utf8))
            throw ExitCode(1)
        }
        print()
        print("Restart the daemon to pick it up:")
        print("  launchctl kickstart -k gui/$UID/com.meetfacts.Meetfacts")
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check microphone, system audio, and recordings folder."
    )

    func run() throws {
        let checks = DoctorReport.run(recordingsRoot: Config.resolveRoot(cliOverride: nil))
        DoctorReport.print(checks)
        if !DoctorReport.allOK(checks) {
            throw ExitCode(1)
        }
    }
}

/// Owns the menu bar, the current recording session, and the elapsed-time
/// ticker. All state transitions happen on the main actor.
@MainActor
final class AppController {
    private let root: URL
    private let menuBar = MenuBarController()
    private let transcription = TranscriptionCoordinator()
    private var session: RecordingSession?
    /// Notices a meeting starting and nudges once, so a call is never
    /// discovered to have gone unrecorded only after it ends.
    private let meetingWatcher = MeetingWatcher()
    /// Asks the others before every recording while `Consent.isEnabled` (D12).
    private let consent = ConsentPanel()
    private var ticker: Timer?
    /// A start is in flight: not recording yet, and not idle either.
    private var starting = false
    /// The menu's Sound Check while nothing records.
    private let soundCheck = SoundCheck()
    /// The meter opened its own devices, so closing it must close them.
    private var soundCheckOwnsDevices = false
    /// Everything currently wrong, and the one way the user hears of it.
    private let health = Health()
    /// The self-check and heartbeat, once a minute whether or not recording.
    private var healthTimer: Timer?
    /// Said once per recording: a forgotten one ran 71 hours over a weekend.
    private var longRecordingNoted = false
    /// The Transcribe drop folder, while `voice_notes.enabled` is on.
    private var voiceNotes: VoiceNoteWatcher?

    init(root: URL) {
        self.root = root
        menuBar.onToggle = { [weak self] in self?.toggle() }
        menuBar.onQuit = { [weak self] in self?.shutdown() }
        // Same shutdown from the window's ⌘Q, so a recording in progress is
        // finalized either way rather than cut off by a terminate.
        SessionsWindowController.shared.onQuit = { [weak self] in self?.shutdown() }
        menuBar.onMenuOpen = { [weak self] in
            self?.refreshProblem()
            self?.refreshModels()
        }
        // An install in Settings › Models transcribes what was waiting for
        // it now, rather than at the next launch.
        ModelInstaller.shared.onInstalled = { [weak self] in
            guard let self else { return }
            self.refreshModels()
            // Only once the speech model is there: speaker models alone would
            // send every waiting recording round to fail again.
            guard (try? LocalModelStore.standard.ready(ModelsCommand.wanted()[0])) != nil else { return }
            Task { [transcription, root] in await transcription.resumePending(root: root) }
        }
        menuBar.onSoundCheckStart = { [weak self] in self?.startSoundCheck() }
        menuBar.onSoundCheckStop = { [weak self] in self?.stopSoundCheck() }
        menuBar.soundCheckLevels = { [weak self] in self?.soundCheckLevels() ?? (0, 0) }
        // Two surfaces on purpose: the menu item persists until the update is
        // installed, the notification is the one moment it gets noticed.
        Updater.shared.onUpdateFound = { [weak self] version in
            self?.menuBar.setUpdateAvailable(version)
            notifyUser(
                title: "meetfacts \(version) is available",
                body: "Choose “Update to \(version)” from the meetfacts menu to install it.")
        }
        menuBar.update(recording: false, elapsed: nil)
        health.onChange = { [weak self] in self?.showHealth() }
        // Picking a mic used to wait for the next recording, silently.
        menuBar.onMicPicked = { [weak self] in self?.session?.useMic(Config.inputDeviceUID()) }
        if let gone = Heartbeat.uncleanExit(Heartbeat.read()) {
            FileHandle.standardError.write(Data("\(Health.stamp()) previous run ended unexpectedly\n".utf8))
            // After Notifications.prepare has put its delegate in place, or
            // the banner is never shown.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                alertUser(title: "Meetfacts stopped unexpectedly", body: gone)
            }
        }
        beat(clean: false)
        // Every orderly quit — the menu, Sparkle, logout — goes through
        // terminate; a crash or a kill does not, which is what the next
        // launch reads.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.beat(clean: true) } }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refreshProblem() } }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshProblem()
                self?.beat(clean: false)
            }
        }
        refreshProblem()
        refreshModels()
        OnboardingWindow.shared.showIfNeeded()

        // The notification's Start Recording button lands here.
        Notifications.onAction { [weak self] identifier in
            guard identifier == Notifications.Meeting.startRecording else { return }
            guard let self, self.session == nil, !self.starting else { return }
            self.askThenStart()
        }
        watchForMeetings()
        menuBar.onVoiceNotesChanged = { [weak self] in self?.applyVoiceNotes() }

        // `weak self` belongs on the outer Task. Without it the Task captures
        // self strongly, the status handler stored on the coordinator captures
        // it too, and the inner `weak` protects nothing — leaving a
        // coordinator -> handler -> self -> coordinator cycle that only looks
        // like it was guarded against.
        Task { [weak self, transcription, root] in
            await transcription.setStatusHandler { status in
                Task { @MainActor in
                    self?.showTranscription(status)
                }
            }
            await transcription.resumePending(root: root)
        }
        applyVoiceNotes()
    }

    /// Start, stop or move the voice-note inbox to match the config, handing
    /// what settles there to the queue recordings use (VoiceNotes.swift). At
    /// launch, and whenever the Voice notes menu changes something. A note
    /// already queued finishes in the folder it came from.
    private func applyVoiceNotes() {
        voiceNotes?.stop()
        voiceNotes = nil
        menuBar.acceptVoiceNoteDrops(into: nil)
        guard Config.voiceNotesEnabled() else { return }
        let folders = VoiceNoteFolders(root: Config.voiceNotesFolder())
        do {
            try folders.create()
        } catch {
            FileHandle.standardError.write(Data(
                "voice notes off: cannot create \(folders.root.path): \(error)\n".utf8))
            return
        }
        let watcher = VoiceNoteWatcher(folders: folders) { [transcription] file in
            Task { await transcription.enqueueVoiceNote(file) }
        }
        watcher.start()
        voiceNotes = watcher
        menuBar.acceptVoiceNoteDrops(into: folders)
        FileHandle.standardError.write(Data("voice notes · watching \(folders.inbox.path)\n".utf8))
    }

    /// Watch for a meeting starting and offer to record it.
    ///
    /// Was duplicated verbatim in init and stopSession; one copy now, because
    /// the notification it posts has a button and two copies would have drifted
    /// the moment one of them changed.
    private func watchForMeetings() {
        // Pro. Free records what you tell it to; noticing a call has started
        // is the work meetfacts does without being asked.
        guard LicenceStore.allowsPro else { return }
        meetingWatcher.isRecording = { [weak self] in self?.session != nil }
        meetingWatcher.onMeetingDetected = { context in
            let what = context?.title ?? context?.platform ?? "A meeting"
            notifyUser(
                title: "Meetfacts — \(what) looks live",
                // Short on purpose: a banner truncates mid-sentence, and the
                // button already says what to do. The menu bar remains the
                // route when the AppleScript fallback drops the button.
                body: "Not recording yet.",
                category: Notifications.Meeting.category)
        }
        meetingWatcher.start()
    }

    /// Put the first failing startup check in the menu, or clear it once it
    /// passes. Re-run whenever the menu opens: a permission granted in System
    /// Settings while meetfacts runs should not need a restart to take effect.
    ///
    /// Also once a minute and on wake: a permission switched off in System
    /// Settings, a speech model deleted or a full disk is reported when it
    /// happens, not when the menu is next opened or the next meeting fails.
    /// Run inside the agent, so it checks the agent's own permissions.
    private func refreshProblem() {
        for check in DoctorReport.run(recordingsRoot: root) {
            let id = "doctor.\(check.name)"
            switch check.status {
            case .fail(let detail):
                health.report(id, "\(check.name): \(detail)", settingsURL: check.settingsURL)
            // Not a failure to the CLI, but every recording would stay
            // untranscribed until someone noticed.
            case .warn(let detail) where check.name == "transcription" && detail != "disabled in config":
                health.report(id, "speech model: \(detail) — recordings won't be transcribed")
            default:
                health.clear(id, resolved: "\(check.name) is OK again")
            }
        }
        // About 1 GB per recorded hour before compression.
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        if let free, free < 2_000_000_000 {
            let gb = String(format: "%.1f", Double(free) / 1e9)
            health.report("disk.space", "only \(gb) GB free — a long recording may not fit")
        } else {
            health.clear("disk.space", resolved: "disk space is OK again")
        }
    }

    /// The menu says the oldest problem; the ⚠ beside the mark says there is one.
    private func showHealth() {
        if let first = health.problems.first {
            let more = health.problems.count > 1 ? " (+\(health.problems.count - 1) more)" : ""
            menuBar.setProblem(first.text + more, settingsURL: first.settingsURL)
        } else {
            menuBar.clearProblem()
        }
        menuBar.setAlerting(!health.problems.isEmpty)
    }

    private func beat(clean: Bool) {
        Heartbeat.write(.init(at: Date(), clean: clean, recording: session?.dir.lastPathComponent))
    }

    /// Offer Settings › Models while the speech model the config uses is
    /// not installed. Cheap — the receipt and the file sizes — so it is
    /// asked again whenever the menu opens.
    private func refreshModels() {
        let speech = ModelsCommand.wanted()[0]
        menuBar.setModelsNeeded(
            Config.transcriptionEnabled() && (try? LocalModelStore.standard.ready(speech)) == nil)
    }

    /// A recording already has both devices open, so the meter reads those
    /// rather than opening a second pair; otherwise it opens its own.
    private func startSoundCheck() {
        if let session {
            menuBar.soundCheckOpened(.init(mic: .success(session.micName), system: .success(())))
            return
        }
        guard !starting else {
            let busy = SoundCheck.Failure(text: "recording is starting")
            menuBar.soundCheckOpened(.init(mic: .failure(busy), system: .failure(busy)))
            return
        }
        soundCheckOwnsDevices = true
        soundCheck.start(micUID: Config.inputDeviceUID(), scope: Config.systemAudioScope()) {
            [weak self] opened in
            Task { @MainActor in self?.menuBar.soundCheckOpened(opened) }
        }
    }

    private func stopSoundCheck() {
        guard soundCheckOwnsDevices else { return }
        soundCheckOwnsDevices = false
        soundCheck.stop()
    }

    private func soundCheckLevels() -> (mic: Float, system: Float) {
        if let session { return (session.micLevel, session.systemLevel) }
        guard soundCheckOwnsDevices else { return (0, 0) }
        return (soundCheck.micLevel, soundCheck.systemLevel)
    }

    /// Stop any live session cleanly (finalizing files) and exit.
    func shutdown() {
        stopSession()
        NSApp.terminate(nil)
    }

    private func toggle() {
        // A start in flight is neither "recording" nor "idle"; pressing again
        // during it must not open a second tap on the same devices.
        guard !starting else { return }
        if session == nil {
            askThenStart()
        } else {
            stopSession()
        }
    }

    /// The menu and the meeting notification both land here; nothing else
    /// starts a recording. With the consent step off it starts straight away
    /// and the session carries no consent record.
    private func askThenStart() {
        guard Consent.isEnabled else { return startSession(consent: nil) }
        consent.ask { [weak self] record in self?.startSession(consent: record) }
    }

    /// Ask for the microphone before opening it.
    ///
    /// Without this the first recording after an install opened the mic
    /// unasked, and a capture macOS has not allowed is not an error: it
    /// delivers zeros, and the meeting is recorded without you in it. Asking
    /// here shows the prompt (once) before anything records, and answers
    /// straight away when the choice is already made.
    private func startSession(consent record: Consent.Record?) {
        starting = true
        menuBar.updateStarting(true)
        Task { @MainActor [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if !granted {
                // Still recorded: the other side is worth keeping on its own.
                FileHandle.standardError.write(Data(
                    "microphone access is off — recording system audio only\n".utf8))
                notifyUser(
                    title: "Meetfacts — microphone is off",
                    body: "Only the other side will be recorded. Turn meetfacts on in Privacy & Security → Microphone.")
            }
            self?.openDevices(consent: record)
        }
    }

    /// Begin a recording without blocking the main thread.
    ///
    /// Opening the microphone and creating the system-audio tap are
    /// synchronous CoreAudio work, and how long they take is not ours to
    /// decide: a Bluetooth headset, a busy HAL or another audio plug-in can
    /// stall them for seconds. Run on the main thread, that stall is the whole
    /// app — menu bar included — and meetfacts was observed wedged with both track
    /// files open, no audio flowing, and even SIGTERM ignored, because the
    /// signal handler runs on the main queue too.
    ///
    /// So the work happens off the main actor and the menu stays alive. It
    /// still cannot make a wedged HAL return, but the app is no longer part of
    /// the casualty.
    private func openDevices(consent record: Consent.Record?) {
        let root = self.root
        // The meter's devices close before the session's open: a second mic
        // or tap opening beside them is the stall RecordingSession.start
        // describes.
        stopSoundCheck()
        let soundCheck = self.soundCheck

        // Opening the devices should take milliseconds. When it does not, it
        // has historically taken the whole app with it and left nothing in the
        // log to say why — the completion line never runs, because the thing
        // that would print it is what is stuck. So the waiting is reported by
        // something that is not waiting.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.starting else { return }
            FileHandle.standardError.write(Data(
                "still opening the audio devices after 5s — the microphone or the system-audio tap has not returned\n"
                    .utf8))
            notifyUser(
                title: "Meetfacts — still starting",
                body: "The audio devices have not opened yet.")
        }
        Task { [weak self] in
            let outcome: Result<RecordingSession, Error> = await Task.detached {
                soundCheck.waitUntilClosed()
                do {
                    let session = try RecordingSession(root: root, consent: record)
                    do {
                        try session.start()
                    } catch {
                        // Nothing was recorded; don't leave an empty row in Sessions.
                        try? FileManager.default.removeItem(at: session.dir)
                        throw error
                    }
                    return .success(session)
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            self.starting = false
            self.menuBar.updateStarting(false)
            switch outcome {
            case .success(let newSession):
                self.session = newSession
                FileHandle.standardError.write(Data(
                    "● recording → \(newSession.dir.path)\n".utf8))
                self.menuBar.update(recording: true, elapsed: "0:00")
                self.consent.recordingStarted()
                self.ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                self.beat(clean: false)
                self.refreshProblem()
            case .failure(let error):
                FileHandle.standardError.write(Data("recording start failed: \(error)\n".utf8))
                notifyUser(title: "Meetfacts — recording failed", body: "\(error)")
                self.consent.close()
                self.menuBar.update(recording: false, elapsed: nil)
            }
        }
    }

    private func stopSession() {
        guard let session else { return }
        let shortfalls = session.shortfalls()
        session.stop()
        let elapsed = Self.format(Date().timeIntervalSince(session.startedAt))
        FileHandle.standardError.write(Data(
            "\(Health.stamp()) ○ stopped · \(elapsed) · \(session.dir.path)\n".utf8
        ))
        self.session = nil
        health.clearAll("rec.")
        longRecordingNoted = false
        beat(clean: false)
        // Right as the meeting ends — not at the next look at the transcript.
        if !shortfalls.isEmpty {
            FileHandle.standardError.write(Data("  incomplete: \(shortfalls.joined(separator: " "))\n".utf8))
            alertUser(
                title: "Meetfacts — \(session.dir.lastPathComponent) is incomplete",
                body: shortfalls.joined(separator: " "))
        }
        consent.close()
        ticker?.invalidate()
        ticker = nil
        menuBar.update(recording: false, elapsed: nil)

        watchForMeetings()

        let dir = session.dir
        Task { [transcription] in await transcription.enqueue(dir) }
    }

    private func showTranscription(_ status: TranscriptionCoordinator.Status) {
        switch status {
        case .idle:
            menuBar.updateTranscription(nil, transcribing: false)
        case .preparingModel:
            menuBar.updateTranscription("loading speech model…", transcribing: true)
        case .transcribing(let name, let queued):
            menuBar.updateTranscription(
                queued > 0 ? "transcribing \(name) · \(queued) queued" : "transcribing \(name)",
                transcribing: true
            )
        case .failed(let name):
            menuBar.updateTranscription("transcription failed · \(name)", transcribing: false)
        case .modelsNeeded:
            menuBar.updateTranscription(
                "recording kept · speech models needed", transcribing: false)
            refreshModels()
        }
    }

    private func tick() {
        guard let session else { return }
        let elapsed = Date().timeIntervalSince(session.startedAt)
        menuBar.update(recording: true, elapsed: Self.format(elapsed))
        watchRecording(session, elapsed: elapsed)
    }

    /// Once a second while recording: every way this meeting can be going
    /// unrecorded right now, raised within seconds and cleared when it is
    /// over. Each one is the pattern of a meeting that was actually lost.
    private func watchRecording(_ session: RecordingSession, elapsed: TimeInterval) {
        let (micStalled, micZeros, systemStalled) = session.keepAlive()
        let mic = session.micName

        // 11.05: the engine stopped 1.4 s in; the rest of a 72-minute call was lost.
        if micStalled >= 10 {
            health.report(
                "rec.mic.stopped", "\(mic) stopped sending audio — you are not being recorded",
                detail: "Nothing from \(mic) for \(Int(micStalled))s. Meetfacts keeps retrying; check the mic is connected.")
        } else {
            health.clear("rec.mic.stopped", resolved: "recording you again from \(mic)")
        }

        // 10.13, 10.30: buffers kept coming, every sample exactly zero — a
        // muted or switched-off headset, or no permission. A live mic never
        // sends exact zeros for this long; a quiet room is not this.
        if micStalled < MicRecorder.stallLimit, micZeros >= (session.micHeardSignal ? 30 : 10) {
            let cause = session.micIsLidMuted
                ? "The lid is closed, which switches the built-in mic off. Pick another mic in the Meetfacts menu."
                : "Is it muted, switched off or out of range?"
            health.report(
                "rec.mic.zeros", "\(mic) is sending no signal — you are not being recorded",
                detail: "\(mic) has sent only digital silence for \(Int(micZeros))s. \(cause)")
        } else if micZeros < 1 {
            health.clear("rec.mic.zeros", resolved: "\(mic) is sending sound again")
        }

        // 09.09, 09.24: the other side came out empty; 10.12, 10.23: it began half a minute late.
        if systemStalled >= 10 {
            health.report(
                "rec.system.stopped", "other apps' audio stopped recording",
                detail: "Nothing from the system audio tap for \(Int(systemStalled))s; Meetfacts keeps reopening it.")
        } else {
            health.clear("rec.system.stopped", resolved: "other apps' audio is recording again")
        }
        if session.systemHeardSignal {
            health.clear("rec.system.silent", resolved: "your call's audio is recording")
        } else if elapsed >= 180, !AudioProcesses.capturingBundleIDs().isEmpty {
            health.report(
                "rec.system.silent", "no sound from your call is being recorded",
                detail: "Three minutes into a call and nothing from other apps has been recorded. Check Screen & System Audio Recording for Meetfacts.",
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }

        if let error = session.writeError {
            health.report("rec.write", "the recording can't be saved: \(error)")
        }
        if elapsed >= 3 * 3600, !longRecordingNoted {
            longRecordingNoted = true
            alertUser(
                title: "Meetfacts — still recording after 3 hours",
                body: "Stop it from the menu if the meeting is over.")
        }
    }

    private static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
