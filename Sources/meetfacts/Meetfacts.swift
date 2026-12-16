import AVFoundation
import AppKit
import ArgumentParser
import Foundation
import Observation
import UniformTypeIdentifiers
import UserNotifications

@main
struct Meetfacts: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "meetfacts",
        abstract: "Local meeting recorder + transcriber. Records mic and system audio as two tracks, then transcribes on-device.",
        subcommands: [Run.self, Doctor.self, ModelsCommand.self, Devices.self, MeetingCommand.self, NotifyCommand.self, SummarizeCommand.self, ConfigCommand.self, Install.self, BundleCommand.self, Speakers.self, Diarize.self, SessionsCommand.self, TranscribeCommand.self, MCPCommand.self, SelfTest.self, LiveBench.self],
        defaultSubcommand: Run.self
    )

    /// Before any subcommand, because every one of them reads settings, the
    /// licence or the speaker registry out of a directory the rebrand renamed.
    static func main() {
        // Before anything can reach a FluidAudio loader: Meetfacts does not
        // fetch models, whichever subcommand this turns out to be.
        ModelFetch.forbid()
        // Before anything can touch the keychain (holdfn#82).
        Keychain.quietUnlessReleased()
        Rebrand.migrateStateDirectories()
        main(nil)
    }
}

/// A line for stderr, the LaunchAgent's err.log, that never takes the app
/// down: `FileHandle.write(_:)` raises an Objective-C exception when the
/// write fails, which Swift can't catch, so a full disk aborted the app at
/// its first log line, then at every relaunch.
func logError(_ data: Data) {
    try? FileHandle.standardError.write(contentsOf: data)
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
        // A build signed with the profile keeps its items in the
        // data-protection keychain (holdfn#82): copied over before anything
        // reads them. Nothing without the profile.
        Keychain.migrate(services: [Trial.keychainService, KeychainVault().service, OMLXKey.service, ExportSecrets.service])
        Trial.keepSeen()
        Trial.startIfNeeded()
        try MainActor.assumeIsolated { try runMain() }
    }


    /// Another copy of this same app, already running.
    ///
    /// Launch Services only lists processes started from the bundle, so a
    /// terminal-run binary neither counts nor is counted — which is what makes
    /// this safe to check on every start.
    static func otherRunningInstance() -> pid_t? {
        // A bare binary has a bundle identifier too — Info.plist is linked
        // into it — so without this it counted the installed app as another
        // copy of itself and quit (CI's smoke run on a Mac running Meetfacts).
        guard Bundle.main.bundleURL.pathExtension == "app", let id = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .map(\.processIdentifier)
            .first { $0 != getpid() }
    }

    @MainActor
    private func runMain() throws {
        let root = Config.resolveRoot(cliOverride: out)

        // Ask Polar whether the stored licence is still good, if it has been
        // a week. Detached and unawaited: nothing on the way to a working
        // recorder waits on a network that may not be there. A check that finds
        // the licence good again turns Pro on for this run when it lands; one
        // that finds it refused or out of grace changes nothing until the next
        // launch, because Pro is held per run (`RunPro`) — taking summaries and
        // meeting alerts away under a meeting would be worse. That launch says
        // so once (`LicenceStore.noteProEndedIfNeeded`).
        LicenceStore.refreshInBackground()

        // One menu bar, one recorder. Double-clicking the app while the
        // LaunchAgent copy is already running used to start a second one: two
        // Ms in the menu bar, and two CoreAudio process taps created the
        // moment either started recording, which reconfigures the audio HAL
        // twice and stalls it audibly.
        if let running = Self.otherRunningInstance() {
            logError(Data(
                "meetfacts is already running (pid \(running)) — leaving it alone\n".utf8))
            throw ExitCode(0)
        }

        // Sparkle relaunches the app through Launch Services after an update,
        // and Finder opens it the same way; neither copy is the one launchd
        // supervises. Give way to the LaunchAgent when there is one.
        if !Updater.launchedByAgent(ProcessInfo.processInfo.environment) {
            let agent = Updater.agentDescription()
            if Updater.shouldHandOff(agent: agent, pid: getpid(), executable: Bundle.main.executablePath) {
                logError(Data("handing over to the LaunchAgent \(LoginItem.label)\n".utf8))
                // Not booked, this copy carries on rather than leave nothing running.
                if Updater.handOffToAgent() { throw ExitCode(0) }
            }
            // No LaunchAgent: an update's relaunch, or the comeback itself,
            // got here, and the job booked to open Meetfacts again is not needed.
            if agent == nil { Updater.cancelComeback() }
        }

        Config.dropRetiredKeys()
        // Moved or renamed since open at login was switched on, the next
        // login would start nothing.
        LoginItem.repairIfStale()
        Task.detached(priority: .utility) { LocalModelStore.standard.sweepLeftovers() }
        if let logs = try? LoginItem.logPaths() { [logs.out, logs.err].forEach { LoginItem.trimLog(at: $0) } }

        // Report and carry on — this comment used to say "not fatal" directly
        // above a `throw`. meetfacts is LSUIElement, so exiting here means no
        // window, no icon and no message: a denied microphone made the app
        // permanently unlaunchable with no visible symptom. The failure is
        // shown in the menu bar instead, where it can be fixed.
        let checks = DoctorReport.run(recordingsRoot: root)
        if !DoctorReport.allOK(checks) {
            logError(Data("startup checks reported problems:\n".utf8))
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
        // Checks the feed once a day without asking first (SUEnableAutomaticChecks):
        // Sparkle's own question came at the second launch, out of nowhere.
        // Settings › About turns it off.
        Updater.shared.start()

        RunPro.start(LicenceStore.allowsPro)
        let controller = AppController(rootOverride: out)
        // Settings › iPhone: serve HoldFn for iPhone if it was left on.
        MainActor.assumeIsolated { LinkHost.shared.startIfOn() }
        // Once the notification delegate is in place and macOS has had a
        // moment to answer: a notice posted before then is dropped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { LicenceStore.noteProEndedIfNeeded() }

        // ^C from a terminal, and SIGTERM from launchd — a logout, a
        // `launchctl kickstart -k` — quit the way the menu does, so a
        // recording in progress is stopped and saved rather than cut off.
        let signals = [SIGINT, SIGTERM].map { number in
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                logError(Data("\nshutting down\n".utf8))
                MainActor.assumeIsolated { controller.shutdown(force: true) }
            }
            source.resume()
            signal(number, SIG_IGN)
            return source
        }

        logError(Data(
            "meetfacts up · recordings → \(root.path) · ^C to quit\n".utf8
        ))
        withExtendedLifetime(signals) { app.run() }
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

    func run() throws {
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
        abstract: "Summarize a session's transcript with Apple's on-device model or your chosen oMLX model."
    )

    @Argument(help: "Session folder. Defaults to the most recent.")
    var session: String?

    @Flag(name: .long, help: "List the models oMLX is serving.")
    var models: Bool = false

    @Option(name: .long, help: "Model to use, as oMLX names it. Empty string clears the choice.")
    var model: String?

    @Flag(name: .long, help: "Turn on automatic summaries after each transcript.")
    var enable: Bool = false

    @Flag(name: .long, help: "List the summary templates, and which this session would get.")
    var templates: Bool = false

    @Option(name: .long, help: "Template to summarize with, by id (see --templates). Remembered for the session.")
    var template: String?

    func run() throws {
        if templates {
            let dir = try? Speakers.resolveSession(session)
            let picked = dir.map { SummaryTemplate.resolve(session: $0) }
            for t in SummaryTemplate.all() {
                let mark = t.id == picked?.template.id ? "•" : " "
                let edited = t.isBuiltIn && SummaryTemplate.isEdited(t.id) ? " (edited)" : (t.isBuiltIn ? "" : " (yours)")
                print("\(mark) \(t.id.padding(toLength: 20, withPad: " ", startingAt: 0)) \(t.name)\(edited)")
            }
            if let picked, let why = picked.reason.sentence { print("\n• \(why).") }
            print("\nYour templates: \((SummaryTemplate.folder.path as NSString).abbreviatingWithTildeInPath)")
            return
        }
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
        if let template {
            guard SummaryTemplate.named(template) != nil else {
                throw ValidationError("No template called “\(template)”. meetfacts summarize --templates lists them.")
            }
            try SummaryTemplate.setChoice(template, in: dir)
        }
        let summary = try runBlocking { try await Summarizer.summarize(session: dir) }
        print()
        print(summary.rendered(title: dir.lastPathComponent, notes: MeetingNotes.load(in: dir)))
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
        logError(Data(
            "warning: oMLX is not serving \"\(model)\". It has: \(served.joined(separator: ", "))\n"
                .utf8))
    }
}

struct MeetingCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "meeting",
        abstract: "Show what Meetfacts can tell about the meeting happening now."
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
                print("  \(a.name)\(a.isOrganizer ? " (organizer)" : "")")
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

    @Option(name: .long, help: "Transcribe audio dropped into ~/Transcribe/Inbox: on or off.")
    var voiceNotes: String?

    func run() throws {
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
                logError(Data("not writable: \(url.path)\n".utf8))
                throw ExitCode(1)
            }

            // Store the path as given, tilde and all, so it still points at the
            // right place if the home directory ever moves.
            try Config.set("recordings_dir", to: dir)
            print("recordings_dir = \(dir)")
            print("  resolves to: \(url.path)")
            print()
            print("The next recording is saved there; a running one finishes where it started.")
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
            logError(Data("--voice-notes takes on or off\n".utf8))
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

/// Hands NSApplication's "may I quit?" to `AppController`, which owns the
/// recording. Held by it: `NSApp.delegate` is weak.
@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    var shouldTerminate: () -> NSApplication.TerminateReply = { .terminateNow }
    /// Files opened with Meetfacts: Finder's Open With, a drop on its Dock
    /// icon, `open -a Meetfacts file.m4a` from a script.
    var openFiles: ([URL]) -> Void = { _ in }

    func application(_ application: NSApplication, open urls: [URL]) {
        openFiles(urls.filter(\.isFileURL))
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        shouldTerminate()
    }

    /// Nothing is restored, but without this AppKit logs a warning at every
    /// launch once there is a delegate.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

/// Owns the menu bar, the current recording session, and the elapsed-time
/// ticker. All state transitions happen on the main actor.
@MainActor
final class AppController {
    /// `--out` for this run, if given.
    private let rootOverride: String?
    /// `--out`, else recordings_dir, read at each use: a folder chosen under
    /// Settings › General takes the next recording without a restart. A
    /// recording already running finishes in the folder it started in.
    private var root: URL { Config.resolveRoot(cliOverride: rootOverride) }
    private let appDelegate = AppDelegate()
    /// When the Mac went to sleep during the recording running now
    /// (`woke`), by the wall clock and the continuous one.
    private var asleepSince: (date: Date, clock: TimeInterval)?
    /// The speech model's download, as `watchSpeechDownload` last saw it.
    private var speechDownloading = false
    /// The call apps holding the microphone, as `watchCall` last saw them.
    private var callAppsOnMic: Set<String> = []
    /// Those of them still holding it since the pause running now began
    /// (`watchPausedCall`): a pause in the middle of a call is not news.
    private var pausedOnCall: Set<String> = []
    private let menuBar = MenuBarController()
    private let transcription = TranscriptionCoordinator()
    private var session: RecordingSession? { didSet { libraryRecording() } }
    /// The recording's live transcript, on its page in the library.
    private let live: LiveTranscriber = WindowedLiveTranscriber()
    /// Notices a meeting starting and nudges once, so a call is never
    /// discovered to have gone unrecorded only after it ends.
    private let meetingWatcher = MeetingWatcher()
    /// Asks the others before every recording while `Consent.isEnabled` (D12),
    /// which is opt-in (`consent_enabled`) and read at each start.
    private let consent = ConsentPanel()
    private var ticker: Timer?
    /// A start is in flight: not recording yet, and not idle either.
    private var starting = false { didSet { libraryRecording() } }
    /// Resume Recording is opening the devices again (`resume`).
    private var resuming = false { didSet { libraryRecording() } }
    /// Stop was pressed during that start, or that resume: carried out once
    /// the devices are open, and dropped if a start fails, there being
    /// nothing then to stop.
    private var stopOnceStarted = false
    /// A quit came during a start: AppKit was told to wait (`.terminateLater`)
    /// and is answered once the start has ended and its recording is stopped
    /// and saved, or after `quitWait` if the devices never open.
    private var quitOnceStarted = false
    nonisolated static let quitWait: Duration = .seconds(10)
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
        notifyUser(title: $0.title, body: $0.body, id: $0.id, userInfo: $0.link.map { [Notifications.linkKey: $0] } ?? [:])
    }
    /// The self-check and heartbeat, once a minute whether or not recording.
    private var healthTimer: Timer?
    /// When `refreshProblem` last ran the startup checks.
    private var checkedAt = Date.distantPast
    /// The recordings volume's free space as last read, for which folder,
    /// and when (`capacityDue`).
    private var freeSpace: (bytes: Int?, root: URL, at: Date)?
    /// Said once per recording: a forgotten one ran 71 hours over a weekend.
    private var longRecordingNoted = false
    /// Said once per pause (`longPause`).
    private var longPauseNoted = false
    /// "Microphone is off" was said this run, and it is still off (`startSession`).
    private var micOffNoted = false
    /// The Transcribe drop folder, while `voice_notes.enabled` is on.
    private var voiceNotes: VoiceNoteWatcher?
    /// Audio and video files on their way into the library: dropped on the
    /// icon or the window, chosen with Transcribe File…, opened from Finder.
    /// Set in init, once `self` can be captured.
    private var importer: SessionImporter?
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

    init(rootOverride: String?) {
        self.rootOverride = rootOverride
        // Every quit — the menu, ⌘Q, ^C, SIGTERM, logout, Sparkle — asks here
        // first, so each one stops and saves a recording in progress.
        appDelegate.shouldTerminate = { [weak self] in
            guard let self else { return .terminateNow }
            // Quit while the devices open: there is no session to stop yet,
            // and going now left a folder with a header and no audio. The
            // quit waits for the start, as a Stop pressed then does.
            if self.starting {
                self.stopOnceStarted = true
                if !self.quitOnceStarted {
                    self.quitOnceStarted = true
                    self.menuBar.updateStopping()
                    // A wedged HAL never returns: the quit is not held hostage.
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: Self.quitWait)
                        self?.replyToQuit()
                    }
                }
                return .terminateLater
            }
            self.stopSession(quitting: true)
            return .terminateNow
        }
        NSApp.delegate = appDelegate
        // A start in flight counts: a relaunch then would leave a session
        // folder with a header and nothing else; and the window's Stop
        // Recording would read as a press that did nothing. A paused one
        // counts too: it is the same recording, and carries on.
        let isRecording = { [weak self] in self?.phase.busy == true }
        Updater.shared.isRecording = isRecording
        SessionsWindowController.shared.isRecording = isRecording
        SessionsWindowController.shared.phase = { [weak self] in self?.phase ?? .idle }
        SessionsWindowController.shared.isStopping = { [weak self] in self?.resuming == true && self?.stopOnceStarted == true }
        SessionsWindowController.shared.onSetPaused = { [weak self] in self?.setPaused($0) }
        menuBar.onToggle = { [weak self] in self?.toggle() }
        menuBar.onTakeNotes = { [weak self] in self?.takeNotes() }
        menuBar.onPause = { [weak self] in
            guard let self else { return }
            self.setPaused(self.phase != .paused)
        }
        // The window's Controls › Start/Stop Recording (⌘R): the menu's own
        // path, consent step included.
        SessionsWindowController.shared.onToggleRecording = { [weak self] in self?.toggle() }
        menuBar.onQuit = { [weak self] in self?.shutdown() }
        // Same shutdown from the window's ⌘Q, so a recording in progress is
        // finalized either way rather than cut off by a terminate.
        SessionsWindowController.shared.onQuit = { [weak self] in self?.shutdown() }
        SessionsWindowController.shared.onRetryTranscription = { [weak self] in self?.retryTranscription($0) }
        let transcription = self.transcription
        let importer = SessionImporter(
            root: { [weak self] in self?.root ?? Config.defaultRoot },
            enqueue: { dir in Task { await transcription.enqueue(dir) } })
        self.importer = importer
        SessionsWindowController.shared.onImport = { importer.add($0) }
        menuBar.onTranscribeFile = { [weak self] in self?.chooseFilesToTranscribe() }
        appDelegate.openFiles = { importer.add($0) }
        SessionsWindowController.shared.activity = { [weak self] dir in
            guard let self else { return .idle }
            return Self.activity(
                of: dir, recording: self.session?.dir, jobs: self.jobs, handingOver: self.handingOver)
        }
        menuBar.onMenuOpen = { [weak self] in self?.refreshProblemIfStale() }
        // An install in Settings › Models transcribes what was waiting for
        // it now, rather than at the next launch.
        ModelInstaller.shared.onInstalled = { [weak self] in
            guard let self else { return }
            self.refreshProblem()
            // The library's rows that waited for it, from "Waiting for speech
            // model" straight to transcribing: re-read before the download
            // stops counting as one (`ModelInstaller.downloadEnded`).
            let library = SessionsWindowController.shared
            if library.isOnScreen { library.model.reload() }
            // Only once the speech model is there: speaker models alone would
            // send every waiting recording round to fail again.
            guard (try? LocalModelStore.standard.ready(ModelsCommand.wanted()[0])) != nil else { return }
            withdrawNotification(NoticeID.speechModelNeeded)
            // Never the recording running now, and nothing rebuilt: mid-run,
            // a folder without meta.json is a recording, not a crashed one.
            let live = [self.session?.dir].compactMap { $0 }
            let roots = Config.recordingRoots(current: self.root)
            Task { [transcription] in await transcription.resumePending(roots: roots, recover: false, skipping: live) }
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
                id: Updater.availableNotification, userInfo: [Notifications.linkKey: AppLink.update])
        }
        // Held for a recording: the menu says so, rather than offering an
        // install that only opens Sparkle's window again.
        Updater.shared.onPostponed = { [weak self] version in self?.menuBar.setUpdatePostponed(version) }
        noteLastInstall()
        menuBar.update(recording: false, elapsed: nil)
        health.onChange = { [weak self] in self?.showHealth() }
        health.withdraw = Notifications.withdraw
        // Picking a mic used to wait for the next recording, silently. While
        // a resume opens the devices, it is taken once they are (`resumed`).
        menuBar.onMicPicked = { [weak self] in
            guard let self, !self.resuming else { return }
            self.session?.useMic(Config.inputDeviceUID())
        }
        // A choice that failed to save used to reach stderr and nowhere else.
        menuBar.onSettingSaved = { [weak self] what, error in self?.settingSaved(what, error) }
        menuBar.onRetryTranscription = { [weak self] in
            guard let self, let dir = self.failedTranscription else { return }
            self.retryTranscription(dir)
        }
        menuBar.onKeepRecording = { [weak self] in self?.keepRecording() }
        let lastBeat = Heartbeat.read()
        let launch = Heartbeat.launched(after: lastBeat)
        Heartbeat.streak = launch.streak
        if let streak = launch.streak {
            logError(Data(
                "\(Health.stamp()) previous run ended unexpectedly (\(streak.count) in a row)\n".utf8))
        }
        if let notice = launch.notice {
            // A recording it cut short gets Start New Recording, through the
            // normal start and its consent step. Never started by itself.
            let category = lastBeat?.recording == nil ? nil : Notifications.StoppedUnexpectedly.category
            // After Notifications.prepare has put its delegate in place, or
            // the banner is never shown.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                notifyUser(
                    title: notice.title, body: notice.body, category: category,
                    id: Notifications.StoppedUnexpectedly.id)
            }
        }
        Uninstall.removeLeftovers()
        beat(clean: false)
        // Every orderly quit — the menu, Sparkle, logout — goes through
        // terminate; a crash or a kill does not, which is what the next
        // launch reads.
        // An update staged for the quit is written down as it goes, for the
        // next launch to see whether it installed (`UpdateAttempt`).
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.beat(clean: true)
                Updater.shared.quitting()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Not while paused: nothing records, so the sleep costs nothing,
            // and waking neither resumes nor ends the recording.
            MainActor.assumeIsolated {
                self?.asleepSince = self?.phase == .recording ? (Date(), MicRecorder.continuous) : nil
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.woke()
                self?.refreshProblem()
            }
        }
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
        healthTimer?.tolerance = 6
        // Before the first check, so what that finds waits for the window.
        // Opened from the disk image, it says so before anything else —
        // before any permission, which would be granted to a copy about to
        // be thrown away — and sets nothing up to open at login.
        if AppLocation.isTemporary {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if AppLocation.warn() { OnboardingWindow.shared.showIfNeeded() } }
            }
        } else {
            OnboardingWindow.shared.showIfNeeded()
        }
        menuBar.onFinishSetup = { OnboardingWindow.shared.show() }
        refreshProblem()
        watchSpeechDownload()

        // Every notification click, and every button on one, lands here.
        Notifications.onAction { [weak self] action, info in self?.handleNotification(action, info) }
        // Always running: whether Pro allows it is asked at each tick, so a
        // trial or a licence applies without a restart. Paused counts as not
        // recording here: a pause forgotten on Friday must not keep Monday's
        // meeting from being noticed (`StillPaused`).
        meetingWatcher.isRecording = { [weak self] in
            guard let phase = self?.phase else { return false }
            return phase.busy && phase != .paused
        }
        meetingWatcher.onMeetingDetected = { [weak self] context in
            if self?.phase == .paused {
                guard self?.pausedOnCall.isEmpty == true else { return }
                let notice = StillPaused.notice(context?.title ?? context?.platform)
                notifyUser(
                    title: notice.title, body: notice.body, category: StillPaused.category, id: NoticeID.meetingNudge,
                    userInfo: [Notifications.linkKey: AppLink.menu])
                return
            }
            let what = context?.title ?? context?.platform ?? "A meeting"
            notifyUser(
                title: "Meetfacts — \(what) looks live",
                // Short on purpose: a banner truncates mid-sentence, and the
                // button already says what to do.
                body: "Not recording yet.",
                category: Notifications.Meeting.category, id: NoticeID.meetingNudge,
                userInfo: [Notifications.linkKey: AppLink.menu])
        }
        meetingWatcher.start()
        menuBar.onVoiceNotesChanged = { [weak self] in self?.applyVoiceNotes() }

        // `weak self` belongs on the outer Task. Without it the Task captures
        // self strongly, the status handler stored on the coordinator captures
        // it too, and the inner `weak` protects nothing — leaving a
        // coordinator -> handler -> self -> coordinator cycle that only looks
        // like it was guarded against.
        // Every folder sessions were made in, not only today's: a change of
        // folder must not strand what was still to finish in the last one.
        let roots = Config.recordingRoots(current: root)
        Config.rememberRoot(root)
        Task { [weak self, transcription] in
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
            await transcription.resumePending(roots: roots)
        }
        applyVoiceNotes()
        menuBar.acceptDrops(into: importer)
    }

    /// The menu's Transcribe File…: an open panel in front of whatever app
    /// is, since Meetfacts lives in the menu bar and has no window to own it.
    private func chooseFilesToTranscribe() {
        let panel = NSOpenPanel()
        panel.title = "Transcribe File"
        panel.message = "Each file becomes a session in Meetfacts: transcribed on this Mac, speakers told apart. The files stay where they are."
        panel.prompt = "Transcribe"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]
        NSApp.activate()
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importer?.add(panel.urls)
    }

    /// Start, stop or move the voice-note inbox to match the config, handing
    /// what settles there to the queue recordings use (VoiceNotes.swift). At
    /// launch, and whenever the Voice notes menu changes something. A note
    /// already queued finishes in the folder it came from.
    private func applyVoiceNotes() {
        voiceNotes?.stop()
        voiceNotes = nil
        guard Config.voiceNotesEnabled() else { return }
        let folders = VoiceNoteFolders(root: Config.voiceNotesFolder())
        do {
            try folders.create()
        } catch {
            logError(Data(
                "voice notes off: cannot create \(folders.root.path): \(error)\n".utf8))
            return
        }
        let watcher = VoiceNoteWatcher(folders: folders) { [transcription] file in
            Task { await transcription.enqueueVoiceNote(file) }
        }
        watcher.start()
        voiceNotes = watcher
        logError(Data("voice notes · watching \(folders.inbox.path)\n".utf8))
    }

    /// Whether problem `id` waits to alert: while notification permission is
    /// undecided (`Notifications.undecidedLimit` caps that), and while the
    /// welcome window is up, unless it is a recording's own problem, which is
    /// news now whatever window is open. A disk getting full waits while
    /// nothing records: the menu shows it, and the banner is for when a
    /// recording may not fit — on a Mac that is always nearly full, it was
    /// every day.
    static func holdsAlert(_ id: String, onboarding: Bool, undecided: Bool, idle: Bool = idle) -> Bool {
        undecided || (onboarding && !id.hasPrefix("rec.")) || (idle && id == "disk.space")
    }

    /// Nothing records, starts or is paused (`libraryRecording` keeps it).
    private(set) static var idle = true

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
    /// `OnboardingWindow.showIfNeeded` makes.
    static func onboardingPending() -> Bool {
        OnboardingWindow.isNeeded
    }

    /// An update the last copy began installing (`UpdateAttempt`): said once
    /// if it did not happen, and kept in the menu with its download until
    /// clicked, within the day; its notes shown once it did, then forgotten.
    private func noteLastInstall() {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        guard var attempt = UpdateAttempt.read() else { return }
        switch UpdateAttempt.verdict(attempt, runningBuild: build, now: Date()) {
        case .none:
            return
        case .clear:
            UpdateAttempt.clear()
        case .whatsNew:
            UpdateAttempt.clear()
            // Once the launch has settled.
            let shown = attempt
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { WhatsNewWindow.shared.show(shown) }
            }
        case .announce:
            attempt.announced = true
            attempt.write()
            menuBar.setUpdateFailed(attempt)
            logError(Data(
                "\(Health.stamp()) update: \(attempt.version) did not install — this is still \(build)\n".utf8))
            // After the notification delegate is in place, as at a crash.
            let said = attempt
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                notifyUser(
                    title: said.title, body: said.detail, userInfo: [Notifications.linkKey: UpdateAttempt.link])
            }
        case .show:
            menuBar.setUpdateFailed(attempt)
        }
    }

    /// The welcome window is open. Onboarding.swift keeps its window private,
    /// so this asks AppKit: the window hosting OnboardingView.
    static func onboardingVisible() -> Bool {
        NSApp.windows.contains { $0.isVisible && isOnboarding($0) }
    }

    static func isOnboarding(_ window: NSWindow) -> Bool {
        window.contentView.map { String(describing: type(of: $0)).contains("OnboardingView") } == true
    }

    /// The session folder a notification is about: its full path, so a
    /// recordings folder changed since still finds it — or, in one posted
    /// before notifications carried paths, a folder name in `root`.
    nonisolated static func sessionDir(_ value: String?, root: URL) -> URL? {
        guard let value else { return nil }
        return value.hasPrefix("/")
            ? URL(fileURLWithPath: value, isDirectory: true) : root.appendingPathComponent(value, isDirectory: true)
    }

    /// Whether session folder `dir` is one the library lists: a folder
    /// directly in the current recordings folder `root`.
    nonisolated static func inLibrary(_ dir: URL, root: URL) -> Bool {
        dir.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
    }

    /// A notification, or a button on one. The default action opens what it
    /// is about: its session, its settings pane, or the menu.
    private func handleNotification(_ action: String, _ info: [String: String]) {
        switch action {
        case Notifications.Meeting.startRecording, Notifications.StoppedUnexpectedly.resumeRecording:
            guard session == nil, !starting else { return }
            askThenStart()
        case Notifications.TranscriptionFailed.retry:
            if let dir = Self.sessionDir(info[Notifications.sessionKey], root: root) { retryTranscription(dir) }
        case Notifications.AutoStop.keepRecording:
            keepRecording()
        case StillPaused.resume:
            setPaused(false)
        case StillPaused.stopAndRecord:
            guard phase == .paused else { return }
            stopSession()
            askThenStart()
        case UNNotificationDefaultActionIdentifier:
            if let dir = Self.sessionDir(info[Notifications.sessionKey], root: root) {
                // The library lists the current folder only; a session in an
                // earlier one would open it to nothing.
                if Self.inLibrary(dir, root: root) {
                    SessionsWindowController.shared.show(session: dir.lastPathComponent)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                }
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

    /// `refreshProblem` as the menu opens, unless it ran within the last
    /// `checksFreshFor`: the checks cost 12 ms of the main thread, and the
    /// minute's own run keeps them current between opens. A permission
    /// granted in System Settings is still seen at the next open, since
    /// getting there and back takes longer than that.
    private func refreshProblemIfStale() {
        guard Date().timeIntervalSince(checkedAt) >= Self.checksFreshFor else { return }
        refreshProblem()
    }

    nonisolated static let checksFreshFor: TimeInterval = 10

    /// Put the first failing startup check in the menu, or clear it once it
    /// passes. Re-run as the menu opens (`refreshProblemIfStale`): a
    /// permission granted in System Settings while meetfacts runs should not
    /// need a restart to take effect.
    ///
    /// Also once a minute and on wake: a permission switched off in System
    /// Settings, a speech model deleted or a full disk is reported when it
    /// happens, not when the menu is next opened or the next meeting fails.
    /// Run inside the agent, so it checks the agent's own permissions.
    private func refreshProblem() {
        checkedAt = Date()
        for check in DoctorReport.run(recordingsRoot: root) {
            let id = Self.problemID(check)
            if check.name == "microphone" {
                let off = id.hasSuffix(".off")
                health.clear(off ? "doctor.microphone" : "doctor.microphone.off",
                             resolved: off ? nil : Self.sentence(check.name, nil).text)
            }
            switch check.status {
            case .fail(let detail):
                let said = Self.sentence(check.name, detail, root: root)
                health.report(id, said.text, detail: said.detail, settingsURL: check.settingsURL)
            // Not a failure to the CLI, but every recording would stay
            // untranscribed until someone noticed. The one row for it, which
            // opens Settings › Models — none while it is downloading.
            case .warn(let detail) where check.name == "transcription" && detail != "disabled in config":
                if let row = Self.speechModelRow(detail, downloading: Self.speechModelDownloading()) {
                    health.report(id, row.text, detail: row.detail, settingsURL: AppLink.models)
                } else {
                    health.clear(id)
                }
            default:
                health.clear(id, resolved: Self.sentence(check.name, nil).text)
            }
        }
        // About 1 GB per recorded hour before compression.
        let root = root, now = Date()
        if freeSpace?.root != root
            || Self.capacityDue(lastBytes: freeSpace?.bytes, age: now.timeIntervalSince(freeSpace?.at ?? .distantPast))
        {
            // Important usage counts purgeable space as free, which the plain
            // capacity key does not: that one would warn of a full disk that
            // is not. But each ask is a CacheDelete round trip that logs about
            // 190 lines, so it is asked only as often as `capacityDue` says.
            let bytes = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
            freeSpace = (bytes.map { Int($0) }, root, now)
        }
        let free = freeSpace?.bytes
        if let free, Self.lowDisk(free, showing: health.problems.contains { $0.id == "disk.space" }) {
            let gb = String(format: "%.1f", Double(free) / 1e9)
            health.report(
                "disk.space", "Only \(gb) GB of disk space left", detail: "A long recording may not fit.",
                settingsURL: "x-apple.systempreferences:com.apple.settings.Storage")
        } else {
            health.clear("disk.space", resolved: "There’s enough disk space again")
        }
    }

    /// The problem a startup check raises. Switched off in Privacy &
    /// Security, the microphone is a choice: a row that warns
    /// (`doctor.microphone.off`), not the filled badge, which stayed for
    /// weeks for someone who records only the other side on purpose. Pure.
    nonisolated static func problemID(_ check: Check) -> String {
        if check.name == "microphone", case .fail("denied") = check.status { return "doctor.microphone.off" }
        return "doctor.\(check.name)"
    }

    /// Under this much free space, the menu says a long recording may not
    /// fit, and says so until there is `enoughDiskBytes` again: cleared at
    /// the same 2 GB, free space going 1.95, 2.05, 1.95 gave 320 banners in
    /// a day.
    nonisolated static let lowDiskBytes = 2_000_000_000
    nonisolated static let enoughDiskBytes = 3_000_000_000

    /// Whether `free` bytes is low, `showing` the warning already. Pure.
    nonisolated static func lowDisk(_ free: Int, showing: Bool) -> Bool {
        free < (showing ? enoughDiskBytes : lowDiskBytes)
    }

    /// Whether to ask the volume for its free space again: every five
    /// minutes, but at every check (30 s) once within twice `lowDiskBytes`
    /// of the warning, where a recording can cross it between two looks;
    /// always when the last ask had no answer.
    nonisolated static func capacityDue(lastBytes: Int?, age: TimeInterval) -> Bool {
        guard let lastBytes else { return true }
        return age >= (lastBytes < 2 * lowDiskBytes ? 30 : 300)
    }

    /// The speech model is downloading, from Settings › Models or the welcome window.
    static func speechModelDownloading() -> Bool {
        ModelInstaller.shared.isDownloading(ModelsCommand.wanted()[0])
    }

    /// The menu row for a speech model that isn't ready (`detail` is
    /// Doctor's), or nil while it downloads: the first download is not a
    /// fault, and the Models pane already shows how far it has got.
    nonisolated static func speechModelRow(_ detail: String, downloading: Bool) -> (text: String, detail: String)? {
        guard !downloading else { return nil }
        return (detail.hasSuffix("damaged") ? "The speech model is damaged" : "The speech model isn’t installed",
                "Recordings are kept, but not transcribed until it is.")
    }

    /// Re-check the speech model as a download of it starts or ends, so its
    /// row goes the moment one starts — not up to a minute later, after a
    /// badge and a notification — and is back the moment one is cancelled.
    private func watchSpeechDownload() {
        let downloading = withObservationTracking { Self.speechModelDownloading() } onChange: { [weak self] in
            // onChange runs before the change lands; read it a turn later.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.watchSpeechDownload() } }
        }
        guard downloading != speechDownloading else { return }
        speechDownloading = downloading
        refreshProblem()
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
                    "Meetfacts can’t write to \(place). Make it writable, or choose another folder in Settings › General.")
        case ("transcription", nil): return ("The speech model is ready", nil)
        case ("settings file", nil): return ("Meetfacts can read its settings again", nil)
        case ("settings file", let d?): return ("Meetfacts can’t read its settings", d)
        case ("voice profile file", nil): return ("Voice profiles can be read again", nil)
        case ("voice profile file", let d?): return ("Voice profiles can’t be read", d)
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
            detail: (error as? Config.Unreadable)?.description
                ?? "Meetfacts can’t write its settings in \((folder.path as NSString).abbreviatingWithTildeInPath).",
            settingsURL: folder.absoluteString)
    }

    private func beat(clean: Bool) {
        Heartbeat.write(.init(
            at: Date(), clean: clean, recording: session.map { recordingTitle ?? $0.dir.lastPathComponent },
            paused: session?.isPaused == true ? true : nil))
    }

    /// A recording already has both devices open, so the meter reads those
    /// rather than opening a second pair; otherwise it opens its own.
    private func startSoundCheck() {
        if let session {
            // Paused, the recording's devices are closed, and opening the
            // meter's own would light the indicators it turned off. Resuming,
            // they are opening on another thread, and nothing reads them.
            let closed = resuming ? "recording is resuming" : session.isPaused ? "recording is paused" : nil
            menuBar.soundCheckOpened(closed.map { SoundCheck.Failure(text: $0) }
                .map { .init(mic: .failure($0), system: .failure($0)) }
                ?? .init(mic: .success(session.micName), system: .success(())))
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
        if let session { return phase == .recording ? (session.micLevel, session.systemLevel) : (0, 0) }
        guard soundCheckOwnsDevices else { return (0, 0) }
        return (soundCheck.micLevel, soundCheck.systemLevel)
    }

    /// Stop and save a recording in progress, then quit. Stopped here as
    /// well as in `AppDelegate`, which every quit passes through, because
    /// AppKit refuses a quit while a sheet is up. `force`, for a signal:
    /// exit even then, rather than linger until launchd's SIGKILL — the
    /// recording is saved by this point.
    /// Lets a quit held for a start go through (`appDelegate.shouldTerminate`).
    private func replyToQuit() {
        guard quitOnceStarted else { return }
        quitOnceStarted = false
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func shutdown(force: Bool = false) {
        stopSession(quitting: true)
        NSApp.terminate(nil)
        // Reached only when AppKit refused.
        guard force else { return }
        beat(clean: true)
        exit(0)
    }

    /// The library's empty state offers Start Recording; it greys out for a
    /// start in flight, and with it, the second press that would stop it.
    private func libraryRecording() {
        Self.idle = phase == .idle
        SessionsWindowController.shared.model.recording = phase.busy
        SessionsWindowController.shared.model.paused = phase == .paused
    }

    /// Recording, paused, resuming, starting or idle, as every surface asks it.
    enum Phase: Equatable {
        /// `resuming`: Resume Recording is opening the devices again.
        case idle, starting, recording, paused, resuming

        /// A recording runs, is paused or is starting: updates wait for it,
        /// Uninstall refuses, the meeting watcher nudges for no other.
        var busy: Bool { self != .idle }
        /// Capturing, so the once-a-second watches run: keep-alive, one
        /// side missing, auto-stop. Paused, there is nothing to keep alive,
        /// no side to miss and no quiet to stop for.
        var watched: Bool { self == .recording }

        /// Whether Pause (`pause` true) or Resume does anything now: Pause
        /// only while recording — not during a start or a resume, nor twice
        /// — and Resume only while paused. Stop works in each
        /// (`toggling`), during a resume once it has opened the devices.
        func acts(pausing pause: Bool) -> Bool { pause ? self == .recording : self == .paused }
    }

    private var phase: Phase {
        if starting { return .starting }
        guard let session else { return .idle }
        if resuming { return .resuming }
        return session.isPaused ? .paused : .recording
    }

    private func toggle() {
        switch Self.toggling(recording: session != nil, starting: starting) {
        case .start: askThenStart()
        case .stop: stopSession()
        case .stopOnceStarted: stopOnceStarted = true
        }
    }

    enum Toggle { case start, stop, stopOnceStarted }

    /// What Start/Stop Recording does — the menu's, the window's ⌘R, an
    /// intent's: start when idle, stop when recording. During a start the
    /// window already says Stop Recording, and the press is kept until the
    /// recording runs: dropped, the recording started anyway and kept on.
    /// Never a second start, which would open a second tap on the same
    /// devices.
    nonisolated static func toggling(recording: Bool, starting: Bool) -> Toggle {
        starting ? .stopOnceStarted : recording ? .stop : .start
    }

    /// The menu and the meeting notification both land here; nothing else
    /// starts a recording. With the consent step off it starts straight away
    /// and the session carries no consent record.
    private func askThenStart() {
        guard Consent.isEnabled else {
            // A panel still up from when consent was on must not start a
            // second recording later.
            consent.close()
            return startSession(consent: nil)
        }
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
        // One recording at a time, whoever asks: a consent panel answered
        // late must not open a second session over the first.
        guard session == nil, !starting else { return }
        starting = true
        menuBar.updateStarting(true)
        Task { @MainActor [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            // Said at the first start of a run with it off, not at every one:
            // switched off on purpose, it was every meeting. The menu keeps
            // the row.
            let say = !granted && self?.micOffNoted == false
            self?.micOffNoted = !granted
            if !granted {
                // Still recorded: the other side is worth keeping on its own.
                logError(Data(
                    "microphone access is off — recording system audio only\n".utf8))
            }
            if say {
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
            logError(Data(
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
            let stopPressed = self.stopOnceStarted
            self.stopOnceStarted = false
            switch outcome {
            case .success(let newSession):
                self.session = newSession
                if !newSession.liveTails.isEmpty {
                    LiveTranscript.shared.begin(newSession.dir)
                    self.live.start(tails: newSession.liveTails, into: LiveTranscript.shared)
                }
                Config.rememberRoot(root)
                logError(Data(
                    "● recording → \(newSession.dir.path)\n".utf8))
                // Dropped, not cleared: the next failed start answers a press
                // of the button, so it must not come back quietly.
                self.health.clearAll("rec.start")
                self.recordingTitle = SessionStore.load(dir: newSession.dir).title
                self.startWatching(from: newSession.startedUptime)
                self.menuBar.update(
                    recording: true, elapsed: "0:00", title: self.recordingTitle, mic: newSession.micName)
                self.activityChanged()
                self.consent.recordingStarted()
                if Config.notesOpenOnRecord() { self.takeNotes() }
                self.ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                self.ticker?.tolerance = 0.1
                self.beat(clean: false)
                self.refreshProblem()
                // Stop pressed while the devices opened, now there is a
                // recording to stop: saved and queued as any other.
                if stopPressed { self.stopSession() }
            case .failure(let error):
                logError(Data("recording start failed: \(error)\n".utf8))
                // A row in the menu until the next start succeeds, not only a
                // banner that is gone in five seconds.
                let why = RecordingSession.whyNotStarted(error)
                // Dropped first, so a second failure in a row banners again
                // instead of only rewording a row nobody is looking at.
                self.health.clearAll("rec.start")
                self.health.report("rec.start", "Recording didn’t start", detail: why.detail, settingsURL: why.link)
                self.consent.close()
                self.menuBar.update(recording: false, elapsed: nil)
                // The start counted as recording (`isRecording`), so an update
                // may be waiting on it; with nothing recording, nothing else
                // would let it go until some later recording stopped.
                self.releaseHeldUpdate()
            }
            // A quit that waited for this start: its recording is saved now.
            self.replyToQuit()
        }
    }

    /// The Notes panel for the recording, its notes stamped with how far
    /// into it they were typed (`RecordingSession.captured`, pauses left
    /// out, as the transcript counts).
    private func takeNotes() {
        guard let session else { return }
        NotesPanel.shared.show(
            session: session.dir, title: recordingTitle ?? SessionStore.load(dir: session.dir).title,
            elapsed: { [weak session] in session?.captured() })
    }

    /// `automatically`: auto-stop ended it, and says so. `endedAt`, and
    /// `endedClock` on the continuous clock: when it really ended, if not now
    /// (`woke`). `quitting`: Meetfacts is quitting.
    ///
    /// Only the quick half runs here — the tracks closed, meta.json written —
    /// so a back-to-back meeting can start at once and a quit need not wait.
    /// Compressing (about 22 s per recorded hour, once on the main actor) is
    /// the queue's, before it transcribes (`compressIfPending`).
    ///
    /// While a resume opens the devices, another thread has them: the stop
    /// is carried out once it has (`resumed`), as during a start. A quit
    /// cannot wait for that, so it writes meta.json now: the recording is
    /// whole if the quit goes through, and stopped in full if it doesn't.
    private func stopSession(
        automatically: Bool = false, endedAt: Date? = nil, endedClock: TimeInterval? = nil, quitting: Bool = false
    ) {
        guard let session else { return }
        if resuming {
            stopOnceStarted = true
            menuBar.updateStopping()
            if quitting { session.writeMeta(endedAt: endedAt, endedClock: endedClock) }
            return
        }
        if session.isPaused { [NoticeID.meetingNudge, NoticeID.longPause].forEach(withdrawNotification) }
        let shortfalls = session.shortfalls()
        let lasted = session.captured(at: endedClock ?? MicRecorder.continuous)
        // First, so no pass is running when the recording's own transcription starts.
        live.stop()
        LiveTranscript.shared.end()
        session.stop(endedAt: endedAt, endedClock: endedClock)
        let elapsed = Self.format(lasted)
        logError(Data(
            "\(Health.stamp()) ○ stopped\(automatically ? " (auto)" : "") · \(elapsed) · \(session.dir.path)\n".utf8
        ))
        let dir = session.dir
        NotesPanel.shared.recordingStopped(dir)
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
        let opens = [Notifications.sessionKey: session.dir.path]
        // Right as the meeting ends — not at the next look at the transcript.
        if !shortfalls.isEmpty {
            logError(Data("  incomplete: \(shortfalls.joined(separator: " "))\n".utf8))
            notifyUser(
                title: "Meetfacts — \(title) is incomplete", body: shortfalls.joined(separator: " "),
                id: "meetfacts.incomplete.\(session.dir.lastPathComponent)", userInfo: opens)
        }
        if automatically {
            // Replaces the countdown, under the same id.
            notifyUser(
                title: "Meetfacts — Recording stopped", body: "The meeting seemed over. \(title) is saved.",
                id: Notifications.AutoStop.id, userInfo: opens)
        } else if autoStop.promptedAt != nil {
            withdrawNotification(Notifications.AutoStop.id)
        }
        autoStop.promptedAt = nil
        menuBar.setAutoStop(nil)
        consent.close()
        ticker?.invalidate()
        ticker = nil
        menuBar.update(recording: false, elapsed: nil, lasted: lasted)

        meetingWatcher.start()
        releaseHeldUpdate()
        if !quitting { recheckPro() }

        // On the main actor: the coordinator's snapshot of the enqueue is on
        // the main queue ahead of this continuation, so the hand-over ends
        // only once the queue has spoken (or, with transcription off, declined).
        Task { [weak self, transcription] in
            await transcription.enqueue(dir)
            self?.handingOver.remove(key)
            self?.activityChanged()
        }
    }

    /// Pro is held for a run (`RunPro`), so a trial or a licence that ended
    /// while Meetfacts ran for weeks went on until the next launch. Asked
    /// again at each stop with nothing recording: one that has ended stops
    /// now, never under a meeting, and says so (`noteProEndedIfNeeded`) —
    /// only when the keychain answered (`LicenceStore.proEnded`).
    private func recheckPro() {
        guard RunPro.latched, !starting, LicenceStore.proEnded() else { return }
        RunPro.start(false)
        logError(Data("\(Health.stamp()) Pro is off from now: it ended while Meetfacts ran\n".utf8))
        LicenceStore.noteProEndedIfNeeded()
    }

    /// An update's relaunch held back for a recording, or for a start that
    /// then failed, goes ahead — a moment later, so the alerts just raised
    /// go out first.
    private func releaseHeldUpdate() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { Updater.shared.recordingStopped() }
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
            menuBar.updateTranscription(
                Self.speechModelDownloading()
                    ? "Recording kept · waiting for the speech model" : "Recording kept, not transcribed",
                transcribing: false)
            refreshProblem()
        }
    }

    /// Queue a failed transcription again, from the menu or the notification.
    private func retryTranscription(_ dir: URL) {
        Task { [transcription] in await transcription.enqueue(dir) }
    }

    private func tick() {
        session?.touchLive()
        // Resuming, the menu says so until the devices are open (`resumed`).
        guard let session, !resuming else { return }
        let elapsed = session.captured()
        let mic = session.micName
        menuBar.update(
            recording: true, paused: session.isPaused, elapsed: Self.format(elapsed), title: recordingTitle, mic: mic)
        guard phase.watched else {
            watchPausedCall()
            return longPause(session)
        }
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
        callAppsOnMic = AudioProcesses.capturingBundleIDs().intersection(MeetingDetector.callApps)
        let capturing = !callAppsOnMic.isEmpty
        if autoStop.callAppCapturing, !capturing { autoStop.callAppReleasedAt = now }
        if !autoStop.callAppCapturing, capturing {
            oneSide.callSince = now
            oneSide.micSoundAtCall = session?.micSoundSeconds ?? 0
        }
        if !capturing { oneSide.callSince = nil }
        autoStop.callAppCapturing = capturing
    }

    /// While paused, every five seconds: which of the call apps on the
    /// microphone as the pause began still hold it.
    private func watchPausedCall() {
        let now = MicRecorder.uptime
        guard !pausedOnCall.isEmpty, now - lastCallCheck >= 5 else { return }
        lastCallCheck = now
        pausedOnCall.formIntersection(AudioProcesses.capturingBundleIDs())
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
            logError(Data("\(Health.stamp()) auto-stop: the meeting seems over\n".utf8))
            notifyUser(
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

    /// The watches start over: at the start, and at every resume, so a pause
    /// is never taken for quiet, or for a side gone missing.
    private func startWatching(from now: TimeInterval) {
        (autoStop, oneSide) = Self.watches(from: now)
        lastCallCheck = 0
    }

    /// Auto-stop's and the one-side-missing watch's facts, fresh at `now`.
    nonisolated static func watches(from now: TimeInterval) -> (AutoStop.Facts, OneSideMissing.Facts) {
        (AutoStop.Facts(now: now, lastSound: now, callAppCapturing: false, micFault: false), OneSideMissing.Facts())
    }

    /// Pause or Resume Recording: the menu's, the window's ⇧⌘P, an intent's.
    /// One recording throughout. Paused, nothing is captured and nothing is
    /// watched; what was wrong with the recording is dropped, and a "meeting
    /// seems over" countdown taken back. A call ending meanwhile keeps the
    /// pause: only Resume and Stop end one.
    private func setPaused(_ pause: Bool) {
        guard phase.acts(pausing: pause), let session else { return }
        guard pause else { return resume(session) }
        session.pause()
        if autoStop.promptedAt != nil { withdrawNotification(Notifications.AutoStop.id) }
        autoStop.promptedAt = nil
        menuBar.setAutoStop(nil)
        health.clearAll("rec.")
        longPauseNoted = false
        pausedOnCall = callAppsOnMic
        logError(Data("\(Health.stamp()) ‖ paused · \(session.dir.path)\n".utf8))
        menuBar.update(
            recording: true, paused: true, elapsed: Self.format(session.captured()), title: recordingTitle,
            mic: session.micName)
        libraryRecording()
        beat(clean: false)
    }

    /// Resume Recording. The pause ends now; the devices open again off the
    /// main actor, as at a start (`openDevices`): the pause let a Bluetooth
    /// headset's microphone go, and opening it again renegotiates its
    /// profile inside `engine.start`, measured at up to 48 s — which, here,
    /// froze the menu, Stop and the SIGTERM handler. Meanwhile the menu says
    /// "Resuming…", nothing is watched, and Stop waits for the devices
    /// (`stopSession`).
    private func resume(_ session: RecordingSession) {
        resuming = true
        [NoticeID.meetingNudge, NoticeID.longPause].forEach(withdrawNotification)
        let gap = session.endPause(micUID: Config.inputDeviceUID())
        menuBar.updateResuming()
        logError(Data("\(Health.stamp()) resuming · \(session.dir.path)\n".utf8))
        Task { [weak self] in
            await Task.detached { session.reopen(afterPause: gap) }.value
            self?.resumed(session)
        }
    }

    /// The devices are open again: watched from now, and a Stop pressed
    /// meanwhile carried out.
    private func resumed(_ session: RecordingSession) {
        resuming = false
        session.resumed()
        startWatching(from: MicRecorder.uptime)
        logError(Data("\(Health.stamp()) ● resumed · \(session.dir.path)\n".utf8))
        let stopPressed = stopOnceStarted
        stopOnceStarted = false
        if stopPressed { return stopSession() }
        // A microphone picked while they opened (`onMicPicked`).
        session.useMic(Config.inputDeviceUID())
        menuBar.update(
            recording: true, paused: false, elapsed: Self.format(session.captured()), title: recordingTitle,
            mic: session.micName)
        libraryRecording()
        beat(clean: false)
    }

    /// Paused for `longPauseLimit`: said once, so a pause forgotten after
    /// one meeting does not run on into the next. Paused for `pauseLimit`,
    /// the recording ends where the pause began, and says so once: left
    /// paused, it held back every update. Counted across sleep, which does
    /// not end a pause.
    private func longPause(_ session: RecordingSession) {
        guard let paused = session.pausedFor() else { return }
        switch Self.afterPause(paused, noted: longPauseNoted) {
        case .carryOn:
            return
        case .note:
            longPauseNoted = true
            notifyUser(
                title: "Meetfacts is still paused",
                body: "\(recordingTitle ?? "The recording") has been paused for 2 hours. Resume or stop it from the menu; "
                    + "it ends by itself after 12 hours.",
                id: NoticeID.longPause, userInfo: [Notifications.linkKey: AppLink.menu])
        case .end:
            let title = recordingTitle ?? SessionStore.load(dir: session.dir).title
            logError(Data("\(Health.stamp()) paused for 12 hours — ending the recording\n".utf8))
            stopSession()
            notifyUser(
                title: "Meetfacts — Recording ended after 12 hours paused",
                body: "\(title) ends where you paused it. Start a new recording for what’s next.",
                category: Notifications.Meeting.category, userInfo: [Notifications.sessionKey: session.dir.path])
        }
    }

    enum AfterPause: Equatable { case carryOn, note, end }

    /// What a pause `seconds` long calls for, `noted` once its 2-hour notice
    /// has gone out. Pure.
    nonisolated static func afterPause(_ seconds: TimeInterval, noted: Bool) -> AfterPause {
        if seconds >= pauseLimit { return .end }
        return seconds >= longPauseLimit && !noted ? .note : .carryOn
    }

    nonisolated static let longPauseLimit: TimeInterval = 2 * 3600
    nonisolated static let pauseLimit: TimeInterval = 12 * 3600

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
                detail: "Nothing has come from other apps for over 10 seconds; Meetfacts keeps retrying. "
                    + "Sound Check shows whether anything is playing.",
                settingsURL: AppLink.soundCheck)
        } else {
            health.clear("rec.system.stopped", resolved: "Other apps’ audio is recording again")
        }
        // The category's first complaint: a call recorded with one side missing.
        // Why is `OneSideMissing.words`: the scope, a lobby, or the permission.
        let callActive = autoStop.callAppCapturing
        let heard = session.systemHeardSignal
        if heard { OneSideMissing.noteSystemAudioWorked() }
        oneSide.now = MicRecorder.uptime
        oneSide.systemSilentFor = systemZeros
        oneSide.systemStalled = systemStalled
        oneSide.systemHeard = heard
        oneSide.workedOnThisMac = OneSideMissing.systemAudioWorked
        oneSide.micSound = session.micSoundSeconds
        if systemZeros < 1 { oneSide.micSoundAtSystemSignal = oneSide.micSound }
        let leftOutID = OneSideMissing.leftOut(by: session.systemScope, callApps: callAppsOnMic)
        oneSide.scopeLeavesOutCall = leftOutID != nil
        if OneSideMissing.them(oneSide) {
            let leftOut = leftOutID.map { id in
                NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName ?? id
            }
            let words = OneSideMissing.words(
                heardThisRecording: heard, workedOnThisMac: OneSideMissing.systemAudioWorked, leftOut: leftOut)
            for other in OneSideMissing.ids where other != words.id { health.clear(other) }
            health.report(words.id, words.text, detail: words.detail, settingsURL: words.link)
        } else if systemZeros < 1 {
            Self.otherSideHeard(health)
        } else if !callActive {
            // The call ended: nothing to record, and nothing recovered either.
            for id in OneSideMissing.ids { health.clear(id) }
        }

        // The error's own text is in the log; the row says what to do.
        if session.writeError != nil {
            health.report(
                "rec.write", "Part of this recording isn’t being saved",
                detail: "Writing it to disk failed. Check that the disk with the recordings folder has space.",
                settingsURL: "x-apple.systempreferences:com.apple.settings.Storage")
        }
        // Kept beside auto-stop, which a meeting that never goes quiet never meets.
        if elapsed >= 3 * 3600, !longRecordingNoted {
            longRecordingNoted = true
            notifyUser(
                title: "Meetfacts — Still recording after 3 hours", body: "Stop it from the menu if the meeting is over.",
                userInfo: [Notifications.linkKey: AppLink.menu])
        }
    }

    /// Sound from the other side ends a missing side. The permission's end is
    /// news; a lobby's is not: they joined, and a notice saying so is noise.
    static func otherSideHeard(_ health: Health) {
        health.clear("rec.system.silent", resolved: "Your call’s audio is recording")
        health.clear("rec.system.quiet")
    }

    /// The Mac woke while recording: neither track recorded while it slept.
    /// Said, and counted against the meeting; after a long sleep the
    /// recording ends where the sleep began (`afterSleep`).
    private func woke() {
        defer { asleepSince = nil }
        guard let since = asleepSince, let session else { return }
        let slept = MicRecorder.continuous - since.clock
        let title = recordingTitle ?? SessionStore.load(dir: session.dir).title
        let opens = [Notifications.sessionKey: session.dir.path]
        logError(Data("\(Health.stamp()) woke after \(Int(slept)) s asleep while recording\n".utf8))
        let after = Self.afterSleep(slept)
        if case .stopped = after {
            stopSession(endedAt: since.date, endedClock: since.clock)
        } else {
            session.sleptSeconds += slept
        }
        if let notice = Self.sleepNotice(after, title: title) {
            notifyUser(title: notice.title, body: notice.body, category: notice.category, userInfo: opens)
        }
    }

    /// What `woke` says, or nothing for a moment's sleep. A recording it
    /// ended carries Start Recording, for whatever comes next; the button
    /// does nothing while something records (`handleNotification`).
    nonisolated static func sleepNotice(
        _ after: AfterSleep, title: String
    ) -> (title: String, body: String, category: String?)? {
        switch after {
        case .carryOn:
            return nil
        case .paused(let minutes):
            return ("Meetfacts — Recording paused while your Mac was asleep (\(minutes) min)",
                    "It’s recording again. \(title) is missing those minutes.", nil)
        case .stopped(let minutes):
            return ("Meetfacts — Recording stopped while your Mac was asleep",
                    "It slept for \(minutes) min, so \(title) ends where it went to sleep. "
                        + "Start a new recording for what’s next.",
                    Notifications.Meeting.category)
        }
    }

    enum AfterSleep: Equatable {
        /// Under a minute: counted, not said.
        case carryOn
        case paused(minutes: Int)
        case stopped(minutes: Int)
    }

    /// 15 minutes: longer than a lid closed over a break in a meeting that
    /// then carries on, and past auto-stop's 10 minutes of quiet, after which
    /// a recording that heard nothing would have been stopped anyway. Kept
    /// running past it, an evening's lid-close took the next morning's call
    /// into last night's recording, and with a recording running the meeting
    /// alert never offered to record it.
    nonisolated static let longSleep: TimeInterval = 15 * 60

    nonisolated static func afterSleep(_ slept: TimeInterval) -> AfterSleep {
        let minutes = max(1, Int((slept / 60).rounded()))
        if slept >= longSleep { return .stopped(minutes: minutes) }
        return slept >= 60 ? .paused(minutes: minutes) : .carryOn
    }

    private static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
