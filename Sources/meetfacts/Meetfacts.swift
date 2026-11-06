import AVFoundation
import AppKit
import ArgumentParser
import Foundation
import UserNotifications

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
        // in System Settings › Notifications. Not while the welcome window is
        // still to come: it asks at its own step, where the question makes sense.
        Notifications.prepare(ask: !AppController.onboardingPending())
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
        abstract: "Post a test notification, to check it appears and carries Meetfacts’ icon."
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
            print("  → System Settings › Notifications › Meetfacts")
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
        print("✓ posted — expect Meetfacts’ icon, the M with the amber dot")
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
                    print("  → System Settings › Privacy & Security › Calendars")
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
                    print("  Ask as meetfacts instead:  switch on the calendar in Settings › Meetings")
                    print("  The app runs as meetfacts.app, so that request is unambiguous.")
                }
                print()
                print("  (status before asking: \(CalendarLookup.name(of: before)))")
                throw ExitCode(1)
            }
            try Config.set("calendar_enabled", to: true)
            print("✓ calendar access granted and enabled")
            print()
        }

        print("calendar: \(Config.calendarEnabled() ? "enabled" : "off — Settings › Meetings, or `meetfacts meeting --enable-calendar`")")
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
    /// Asks the others before every recording while `Consent.isEnabled` (D12),
    /// which is opt-in (`consent_enabled`) and read at each start.
    private let consent = ConsentPanel()
    private var ticker: Timer?
    /// A start is in flight: not recording yet, and not idle either.
    private var starting = false
    /// The menu's Sound Check while nothing records.
    private let soundCheck = SoundCheck()
    /// The meter opened its own devices, so closing it must close them.
    private var soundCheckOwnsDevices = false
    /// Everything currently wrong, and the one way the user hears of it. Held
    /// back while macOS has not yet asked about notifications (for a while at
    /// most), and while the welcome window is up — except a recording's own
    /// problems, which never wait for it — and sent once that ends (`Health`).
    private let health = Health(deferring: { id in
        AppController.holdsAlert(id, onboarding: AppController.onboardingVisible(), undecided: Notifications.isUndecided)
    }) {
        alertUser(title: $0.title, body: $0.body, urgent: $0.urgent,
                  userInfo: $0.link.map { [Notifications.linkKey: $0] } ?? [:])
    }
    /// The self-check and heartbeat, once a minute whether or not recording.
    private var healthTimer: Timer?
    /// Said once per recording: a forgotten one ran 71 hours over a weekend.
    private var longRecordingNoted = false
    /// The Transcribe drop folder, while `voice_notes.enabled` is on.
    private var voiceNotes: VoiceNoteWatcher?
    /// What the menu, the heartbeat and notifications call the recording
    /// running now: the meeting's title, else its date (`SessionStore`).
    private var recordingTitle: String?
    /// Auto-stop's view of the recording running now (`AutoStop`).
    private var autoStop = AutoStop.Facts(now: 0, lastSound: 0, callAppCapturing: false, micFault: false)
    /// Asking Core Audio which apps hold the mic every second is waste; every five is plenty.
    private var lastCallCheck: TimeInterval = 0
    /// The one-side-missing watch's view of the recording running now (`OneSideMissing`).
    private var oneSide = OneSideMissing.Facts()
    /// The session behind "Transcription failed", for the menu's Retry.
    private var failedTranscription: URL?
    /// The transcription queue's sessions as it last reported them, keyed by
    /// `TranscriptionCoordinator.key`: the coordinator is an actor, and the
    /// window asks synchronously, on the main actor.
    private var jobs: [String: SessionActivity] = [:]
    /// Sessions just stopped and on their way into the queue, which reads as
    /// queued until the coordinator has them — rather than a moment of
    /// "Not Transcribed Yet" between the recording ending and the enqueue.
    private var handingOver: Set<String> = []

    init(root: URL) {
        self.root = root
        menuBar.onToggle = { [weak self] in self?.toggle() }
        menuBar.onQuit = { [weak self] in self?.shutdown() }
        // Same shutdown from the window's ⌘Q, so a recording in progress is
        // finalized either way rather than cut off by a terminate.
        SessionsWindowController.shared.onQuit = { [weak self] in self?.shutdown() }
        SessionsWindowController.shared.onRetryTranscription = { [weak self] in self?.retryTranscription($0) }
        SessionsWindowController.shared.activity = { [weak self] dir in
            guard let self else { return .idle }
            return Self.activity(
                of: dir, recording: self.session?.dir, jobs: self.jobs, handingOver: self.handingOver)
        }
        menuBar.onMenuOpen = { [weak self] in self?.refreshProblem() }
        // An install in Settings › Models transcribes what was waiting for
        // it now, rather than at the next launch.
        ModelInstaller.shared.onInstalled = { [weak self] in
            guard let self else { return }
            self.refreshProblem()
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
                title: "Meetfacts \(version) is available",
                body: "Click to install it, or choose “Update to Meetfacts \(version)…” in the Meetfacts menu.",
                userInfo: [Notifications.linkKey: AppLink.update])
        }
        menuBar.update(recording: false, elapsed: nil)
        health.onChange = { [weak self] in self?.showHealth() }
        // Picking a mic used to wait for the next recording, silently.
        menuBar.onMicPicked = { [weak self] in self?.session?.useMic(Config.inputDeviceUID()) }
        // A choice that failed to save used to reach stderr and nowhere else.
        menuBar.onSettingSaved = { [weak self] what, error in self?.settingSaved(what, error) }
        menuBar.onRetryTranscription = { [weak self] in
            guard let self, let dir = self.failedTranscription else { return }
            self.retryTranscription(dir)
        }
        menuBar.onKeepRecording = { [weak self] in self?.keepRecording() }
        if let gone = Heartbeat.uncleanExit(Heartbeat.read()) {
            FileHandle.standardError.write(Data("\(Health.stamp()) previous run ended unexpectedly\n".utf8))
            // After Notifications.prepare has put its delegate in place, or
            // the banner is never shown.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                alertUser(title: "Meetfacts — Stopped unexpectedly", body: gone)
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
        // The ends of a deferral: the welcome window closing, and macOS
        // answering about notifications. A window has closed once this runs
        // a turn later, so it no longer counts as visible.
        // Launch left the notifications question to the welcome window; closed
        // before its page, nothing would ask it this session, and every alert
        // would be dropped until the next launch. So it is asked on the way out.
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if window.map(Self.isOnboarding) == true, Notifications.neverAnswered {
                    Notifications.ask { _ in }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.health.releaseDeferred() } }
        }
        Notifications.onDecided = { [weak self] in MainActor.assumeIsolated { self?.health.releaseDeferred() } }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshProblem()
                // Re-read here too, not only when the menu opens: notifications
                // switched back on must carry the next alert.
                Notifications.refresh()
                self?.health.releaseDeferred()
                self?.beat(clean: false)
            }
        }
        // Before the first check, so what that finds waits for the window.
        OnboardingWindow.shared.showIfNeeded()
        refreshProblem()

        // Every notification click, and every button on one, lands here.
        Notifications.onAction { [weak self] action, info in self?.handleNotification(action, info) }
        // Always running: whether Pro allows it is asked at each tick, so a
        // trial or a licence applies without a restart.
        meetingWatcher.isRecording = { [weak self] in self?.session != nil }
        meetingWatcher.onMeetingDetected = { context in
            let what = context?.title ?? context?.platform ?? "A meeting"
            notifyUser(
                title: "Meetfacts — \(what) looks live",
                // Short on purpose: a banner truncates mid-sentence, and the
                // button already says what to do.
                body: "Not recording yet.",
                category: Notifications.Meeting.category,
                userInfo: [Notifications.linkKey: AppLink.menu])
        }
        meetingWatcher.start()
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
            // The main queue rather than a Task: it runs in order, so an older
            // snapshot can never land after a newer one.
            await transcription.setActivityHandler { snapshot in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.jobsChanged(snapshot) } }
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

    /// Whether problem `id` waits to alert: while notification permission is
    /// undecided (`Notifications.undecidedLimit` caps that), and while the
    /// welcome window is up, unless it is a recording's own problem, which is
    /// news now whatever window is open.
    static func holdsAlert(_ id: String, onboarding: Bool, undecided: Bool) -> Bool {
        undecided || (onboarding && !id.hasPrefix("rec."))
    }

    /// What the app is doing with session folder `dir` (`SessionActivity`):
    /// recording wins, then whatever the transcription queue said, then
    /// queued for one being handed over to it.
    nonisolated static func activity(
        of dir: URL, recording: URL?, jobs: [String: SessionActivity], handingOver: Set<String> = []
    ) -> SessionActivity {
        let key = TranscriptionCoordinator.key(dir)
        if let recording, TranscriptionCoordinator.key(recording) == key { return .recording }
        return jobs[key] ?? (handingOver.contains(key) ? .queued : .idle)
    }

    private func jobsChanged(_ snapshot: [String: SessionActivity]) {
        guard snapshot != jobs else { return }
        jobs = snapshot
        activityChanged()
    }

    /// Tell the window a session's `SessionActivity` changed.
    private func activityChanged() {
        NotificationCenter.default.post(name: .sessionActivityChanged, object: nil)
    }

    /// The welcome window will open at this launch, and ask about
    /// notifications itself, in context (`Notifications.ask`). The same test
    /// `OnboardingWindow.showIfNeeded` makes, read before it marks itself seen.
    static func onboardingPending() -> Bool {
        !Config.onboarded() && (try? LocalModelStore.standard.ready(ModelsCommand.wanted()[0])) == nil
    }

    /// The welcome window is open. Onboarding.swift keeps its window private,
    /// so this asks AppKit: the window hosting OnboardingView.
    static func onboardingVisible() -> Bool {
        NSApp.windows.contains { $0.isVisible && isOnboarding($0) }
    }

    static func isOnboarding(_ window: NSWindow) -> Bool {
        window.contentView.map { String(describing: type(of: $0)).contains("OnboardingView") } == true
    }

    /// A notification, or a button on one. The default action opens what it
    /// is about: its session, its settings pane, or the menu.
    private func handleNotification(_ action: String, _ info: [String: String]) {
        switch action {
        case Notifications.Meeting.startRecording:
            guard session == nil, !starting else { return }
            askThenStart()
        case Notifications.TranscriptionFailed.retry:
            if let name = info[Notifications.sessionKey] { retryTranscription(root.appendingPathComponent(name)) }
        case Notifications.AutoStop.keepRecording:
            keepRecording()
        case UNNotificationDefaultActionIdentifier:
            if let name = info[Notifications.sessionKey] {
                SessionsWindowController.shared.show(session: name)
            } else if info[Notifications.linkKey] == AppLink.keepRecording {
                // Clicking the countdown is an answer; the cautious one.
                keepRecording()
            } else if let link = info[Notifications.linkKey] {
                menuBar.open(link: link)
            }
        default:
            break
        }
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
                let said = Self.sentence(check.name, detail, root: root)
                health.report(id, said.text, detail: said.detail, settingsURL: check.settingsURL)
            // Not a failure to the CLI, but every recording would stay
            // untranscribed until someone noticed. The one row for it, which
            // opens Settings › Models.
            case .warn(let detail) where check.name == "transcription" && detail != "disabled in config":
                health.report(
                    id, detail.hasSuffix("damaged") ? "The speech model is damaged" : "The speech model isn’t installed",
                    detail: "Recordings are kept, but not transcribed until it is.", settingsURL: AppLink.models)
            default:
                health.clear(id, resolved: Self.sentence(check.name, nil).text)
            }
        }
        // About 1 GB per recorded hour before compression.
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        if let free, free < 2_000_000_000 {
            let gb = String(format: "%.1f", Double(free) / 1e9)
            health.report(
                "disk.space", "Only \(gb) GB of disk space left", detail: "A long recording may not fit.",
                settingsURL: "x-apple.systempreferences:com.apple.settings.Storage")
        } else {
            health.clear("disk.space", resolved: "There’s enough disk space again")
        }
    }

    /// A failing startup check as the menu says it, or with no `detail`, as
    /// "it is fixed" says it. Doctor's words are for the terminal.
    static func sentence(_ check: String, _ detail: String?, root: URL? = nil) -> (text: String, detail: String?) {
        switch (check, detail) {
        case ("microphone", nil): return ("Meetfacts can use the microphone again", nil)
        case ("microphone", _):
            return ("Meetfacts can’t use the microphone",
                    "Your side of a call isn’t recorded. Allow Meetfacts under Privacy & Security › Microphone.")
        case ("recordings folder", nil): return ("Recordings can be saved again", nil)
        case ("recordings folder", _):
            let place = ((root ?? Config.resolveRoot(cliOverride: nil)).path as NSString).abbreviatingWithTildeInPath
            return ("Recordings can’t be saved",
                    "Meetfacts can’t write to \(place). Make it writable, or pick another folder in Settings.")
        case ("transcription", nil): return ("The speech model is ready", nil)
        case (let name, nil): return ("\(name.prefix(1).uppercased() + name.dropFirst()) is OK again", nil)
        case (let name, let detail?): return ("\(name.prefix(1).uppercased() + name.dropFirst()) isn’t working", detail)
        }
    }

    /// One row per problem in the menu, and the badge on the mark.
    private func showHealth() {
        menuBar.setProblems(health.problems)
    }

    /// A choice made in the menu did or did not reach the config file.
    private func settingSaved(_ what: String, _ error: Error?) {
        guard error != nil else { return health.clear("settings.save") }
        let folder = Config.path.deletingLastPathComponent()
        health.report(
            "settings.save", "Your \(what) choice wasn’t saved",
            detail: "Meetfacts can’t write its settings in \((folder.path as NSString).abbreviatingWithTildeInPath).",
            settingsURL: folder.absoluteString)
    }

    private func beat(clean: Bool) {
        Heartbeat.write(.init(at: Date(), clean: clean, recording: session.map { recordingTitle ?? $0.dir.lastPathComponent }))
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
                    title: "Meetfacts — Microphone is off",
                    body: "Only the other side will be recorded. Allow Meetfacts under Privacy & Security › Microphone.",
                    userInfo: [
                        Notifications.linkKey:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
                    ])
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
                title: "Meetfacts — Still starting",
                body: "The audio devices haven’t opened yet.")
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
                // Dropped, not cleared: the next failed start answers a press
                // of the button, so it must not come back quietly.
                self.health.clearAll("rec.start")
                self.recordingTitle = SessionStore.load(dir: newSession.dir).title
                self.autoStop = AutoStop.Facts(
                    now: newSession.startedUptime, lastSound: newSession.startedUptime,
                    callAppCapturing: false, micFault: false)
                self.lastCallCheck = 0
                self.oneSide = OneSideMissing.Facts()
                self.menuBar.update(
                    recording: true, elapsed: "0:00", title: self.recordingTitle, mic: newSession.micName)
                self.activityChanged()
                self.consent.recordingStarted()
                self.ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                self.beat(clean: false)
                self.refreshProblem()
            case .failure(let error):
                FileHandle.standardError.write(Data("recording start failed: \(error)\n".utf8))
                // A row in the menu until the next start succeeds, not only a
                // banner that is gone in five seconds.
                let why = RecordingSession.whyNotStarted(error)
                // Dropped first, so a second failure in a row banners again
                // instead of only rewording a row nobody is looking at.
                self.health.clearAll("rec.start")
                self.health.report("rec.start", "Recording didn’t start", detail: why.detail, settingsURL: why.link)
                self.consent.close()
                self.menuBar.update(recording: false, elapsed: nil)
            }
        }
    }

    /// `automatically`: auto-stop ended it, and says so.
    private func stopSession(automatically: Bool = false) {
        guard let session else { return }
        let shortfalls = session.shortfalls()
        session.stop()
        let elapsed = Self.format(Date().timeIntervalSince(session.startedAt))
        FileHandle.standardError.write(Data(
            "\(Health.stamp()) ○ stopped\(automatically ? " (auto)" : "") · \(elapsed) · \(session.dir.path)\n".utf8
        ))
        let dir = session.dir
        let key = TranscriptionCoordinator.key(dir)
        handingOver.insert(key)
        self.session = nil
        activityChanged()
        recordingTitle = nil
        health.clearAll("rec.")
        longRecordingNoted = false
        beat(clean: false)
        // meeting.json is final now; a summary can still rename it later.
        let title = SessionStore.load(dir: session.dir).title
        let opens = [Notifications.sessionKey: session.dir.lastPathComponent]
        // Right as the meeting ends — not at the next look at the transcript.
        if !shortfalls.isEmpty {
            FileHandle.standardError.write(Data("  incomplete: \(shortfalls.joined(separator: " "))\n".utf8))
            alertUser(title: "Meetfacts — \(title) is incomplete", body: shortfalls.joined(separator: " "), userInfo: opens)
        }
        if automatically {
            // Replaces the countdown, under the same id; pushed like it.
            alertUser(
                title: "Meetfacts — Recording stopped", body: "The meeting seemed over. \(title) is saved.",
                urgent: false, id: Notifications.AutoStop.id, userInfo: opens)
        } else if autoStop.promptedAt != nil {
            withdrawNotification(Notifications.AutoStop.id)
        }
        autoStop.promptedAt = nil
        menuBar.setAutoStop(nil)
        consent.close()
        ticker?.invalidate()
        ticker = nil
        menuBar.update(recording: false, elapsed: nil)

        meetingWatcher.start()

        // On the main actor: the coordinator's snapshot of the enqueue is on
        // the main queue ahead of this continuation, so the hand-over ends
        // only once the queue has spoken (or, with transcription off, declined).
        Task { [weak self, transcription] in
            await transcription.enqueue(dir)
            self?.handingOver.remove(key)
            self?.activityChanged()
        }
    }

    private func showTranscription(_ status: TranscriptionCoordinator.Status) {
        failedTranscription = nil
        switch status {
        case .idle:
            menuBar.updateTranscription(nil, transcribing: false)
        case .preparingModel:
            menuBar.updateTranscription("Loading the speech model…", transcribing: true)
        case .transcribing(let title, let queued):
            menuBar.updateTranscription(
                queued > 0 ? "Transcribing \(title) · \(queued) queued" : "Transcribing \(title)",
                transcribing: true
            )
        case .failed(let dir, let title):
            failedTranscription = dir
            menuBar.updateTranscription("Transcription failed · \(title)", transcribing: false, canRetry: dir != nil)
        case .modelsNeeded:
            menuBar.updateTranscription("Recording kept, not transcribed", transcribing: false)
            refreshProblem()
        }
    }

    /// Queue a failed transcription again, from the menu or the notification.
    private func retryTranscription(_ dir: URL) {
        Task { [transcription] in await transcription.enqueue(dir) }
    }

    private func tick() {
        guard let session else { return }
        let elapsed = Date().timeIntervalSince(session.startedAt)
        let mic = session.micName
        menuBar.update(recording: true, elapsed: Self.format(elapsed), title: recordingTitle, mic: mic)
        watchCall()
        watchRecording(session, mic: mic, elapsed: elapsed)
        watchForMeetingEnd(session)
    }

    /// Whether a call app holds the microphone, for the one-side-missing
    /// alarm and auto-stop, every five seconds (`lastCallCheck`).
    private func watchCall() {
        let now = MicRecorder.uptime
        guard now - lastCallCheck >= 5 else { return }
        lastCallCheck = now
        let capturing = !AudioProcesses.capturingBundleIDs().isDisjoint(with: MeetingDetector.callApps)
        if autoStop.callAppCapturing, !capturing { autoStop.callAppReleasedAt = now }
        if !autoStop.callAppCapturing, capturing {
            oneSide.callSince = now
            oneSide.micSoundAtCall = session?.micSoundSeconds ?? 0
        }
        if !capturing { oneSide.callSince = nil }
        autoStop.callAppCapturing = capturing
    }

    /// Once a second while recording: has the meeting ended without anyone
    /// pressing stop? `AutoStop` decides; this gathers what it needs and acts.
    private func watchForMeetingEnd(_ session: RecordingSession) {
        let now = MicRecorder.uptime
        autoStop.now = now
        autoStop.lastSound = max(autoStop.lastSound, session.lastSoundUptime ?? 0)
        // A muted headset sends zeros and a stalled mic nothing; both read as
        // silence. watchRecording has just raised whichever applies.
        autoStop.micFault = health.problems.contains { $0.id.hasPrefix("rec.mic.") }
        // Settings › Meetings, read live: off takes back a countdown already running.
        autoStop.enabled = Config.autoStopEnabled()
        switch AutoStop.decide(autoStop) {
        case .wait:
            break
        case .prompt:
            autoStop.promptedAt = now
            FileHandle.standardError.write(Data("\(Health.stamp()) auto-stop: the meeting seems over\n".utf8))
            // Pushed as well: with notifications off, the countdown would
            // otherwise run out unseen.
            alertUser(
                title: "Meetfacts — Meeting seems over, stopping in 60 s",
                body: (AutoStop.quietLimit(autoStop) == AutoStop.quietAfterCall
                    ? "The call has ended and nothing has been heard for 2 minutes."
                    : "Nothing has been heard for 10 minutes.") + " Keep Recording if it’s still going.",
                category: Notifications.AutoStop.category, id: Notifications.AutoStop.id,
                userInfo: [Notifications.linkKey: AppLink.keepRecording])
        case .withdraw:
            autoStop.promptedAt = nil
            withdrawNotification(Notifications.AutoStop.id)
        case .stop:
            return stopSession(automatically: true)
        }
        menuBar.setAutoStop(autoStop.promptedAt.map { Int((AutoStop.grace - (now - $0)).rounded(.up)) })
    }

    /// "Keep Recording": no auto-stop for the next 15 minutes.
    private func keepRecording() {
        guard session != nil else { return }
        autoStop.promptedAt = nil
        autoStop.snoozedUntil = MicRecorder.uptime + AutoStop.snooze
        withdrawNotification(Notifications.AutoStop.id)
        menuBar.setAutoStop(nil)
    }

    /// Once a second while recording: every way this meeting can be going
    /// unrecorded right now, raised within seconds and cleared when it is
    /// over. Each one is the pattern of a meeting that was actually lost.
    private func watchRecording(_ session: RecordingSession, mic: String, elapsed: TimeInterval) {
        let (micStalled, micZeros, systemStalled, systemZeros) = session.keepAlive()

        // 11.05: the engine stopped 1.4 s in; the rest of a 72-minute call was lost.
        // The details hold no running counts: a row that changed every
        // second would be rebuilt every second, under the pointer.
        if micStalled >= 10 {
            health.report(
                "rec.mic.stopped", "\(mic) stopped sending audio — you’re not being recorded",
                detail: "Nothing has come from \(mic) for over 10 seconds. Meetfacts keeps retrying; "
                    + "check it’s connected, or pick another microphone.",
                settingsURL: AppLink.microphone)
        } else {
            health.clear("rec.mic.stopped", resolved: "Recording you again from \(mic)")
        }

        // 10.13, 10.30: buffers kept coming, every sample exactly zero — a
        // muted or switched-off headset, or no permission. A live mic never
        // sends exact zeros for this long; a quiet room is not this.
        if OneSideMissing.you(silentFor: micZeros, heardBefore: session.micHeardSignal, stalled: micStalled) {
            let zerosLimit = OneSideMissing.zerosLimit(heardBefore: session.micHeardSignal)
            let cause = session.micIsLidMuted
                ? "The lid is closed, which switches the built-in mic off. Pick another microphone."
                : "Is it muted, switched off or out of range?"
            health.report(
                "rec.mic.zeros", "\(mic) is sending no signal — you’re not being recorded",
                detail: "\(mic) has sent only digital silence for over \(Int(zerosLimit)) seconds. \(cause)",
                settingsURL: AppLink.microphone)
        } else if micZeros < 1 {
            health.clear("rec.mic.zeros", resolved: "\(mic) is sending sound again")
        }

        // 09.09, 09.24: the other side came out empty; 10.12, 10.23: it began half a minute late.
        if systemStalled >= 10 {
            health.report(
                "rec.system.stopped", "Other apps’ audio stopped recording",
                detail: "Nothing has come from other apps for over 10 seconds; Meetfacts keeps reopening it. "
                    + "Sound Check shows whether anything is playing.",
                settingsURL: AppLink.soundCheck)
        } else {
            health.clear("rec.system.stopped", resolved: "Other apps’ audio is recording again")
        }
        // The category's first complaint: a call recorded with one side missing.
        // Never heard at all is the permission; heard, then gone, is the
        // call's audio going somewhere the recording isn't.
        let callActive = autoStop.callAppCapturing
        let never = !session.systemHeardSignal
        oneSide.now = MicRecorder.uptime
        oneSide.systemSilentFor = systemZeros
        oneSide.systemStalled = systemStalled
        oneSide.systemHeard = !never
        oneSide.micSound = session.micSoundSeconds
        if systemZeros < 1 { oneSide.micSoundAtSystemSignal = oneSide.micSound }
        if OneSideMissing.them(oneSide) {
            health.report(
                "rec.system.silent", "No sound from your call is being recorded",
                detail: never
                    ? "A call has been on for over a minute and nothing from other apps has been recorded. "
                        + "Allow Meetfacts under Privacy & Security › Screen & System Audio Recording."
                    : "Nothing from other apps for minutes while a call is on. Check Record System Audio "
                        + "From includes your call app; Sound Check shows what is playing.",
                settingsURL: never
                    ? "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                    : AppLink.soundCheck)
        } else if systemZeros < 1 {
            health.clear("rec.system.silent", resolved: "Your call’s audio is recording")
        } else if !callActive {
            // The call ended: nothing to record, and nothing recovered either.
            health.clear("rec.system.silent")
        }

        // The error's own text is in the log; the row says what to do.
        if session.writeError != nil {
            health.report(
                "rec.write", "Part of this recording isn’t being saved",
                detail: "Writing it to disk failed. Check the disk with the recordings folder has space.",
                settingsURL: "x-apple.systempreferences:com.apple.settings.Storage")
        }
        // Kept beside auto-stop, which a meeting that never goes quiet never meets.
        if elapsed >= 3 * 3600, !longRecordingNoted {
            longRecordingNoted = true
            alertUser(
                title: "Meetfacts — Still recording after 3 hours",
                body: "Stop it from the menu if the meeting is over.",
                userInfo: [Notifications.linkKey: AppLink.menu])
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
