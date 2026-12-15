import AppKit
import Foundation
import Sparkle

/// Self-updating, for an app launchd owns.
///
/// Sparkle does the ordinary thing: replaces the bundle, quits this process
/// and relaunches the app through Launch Services. That relaunched copy is not
/// the job launchd supervises, so at startup it hands itself back to the
/// LaunchAgent (`shouldHandOff` / `handOffToAgent`, called from `Run`).
///
/// Do not implement `updaterShouldRelaunchApplication` to return false. Sparkle
/// 2 does not read that as "install, and leave the relaunch to me": it cancels
/// the installation (SPUInstallerDriver `mayUpdateAndRestart`), so "Install and
/// Relaunch" did nothing at all while launchd ran the app. The selftest checks
/// the method stays unimplemented.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = Updater()

    private var controller: SPUStandardUpdaterController?

    /// Start checking. Safe to call once, at launch.
    ///
    /// startingUpdater is deferred to the run loop for the same reason the
    /// notification request is: this runs before NSApplication.run(), and
    /// Sparkle wants a live app.
    func start() {
        guard controller == nil else { return }
        DispatchQueue.main.async { [self] in
            controller = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Updater.shared.sessionEnding = true }
        }
    }

    /// Logging out, restarting or shutting down: for an app that opens at
    /// login, the usual quit. `quitting` then writes nothing down.
    ///
    /// ponytail: a logout someone cancels leaves it set, so a staged update
    /// installed at a later quit of this run shows no What's New. Clear it on
    /// the next user activity if that matters.
    var sessionEnding = false

    /// Menu action. Sparkle shows its own window from here.
    func checkForUpdates() {
        guard let controller else {
            logError(Data(
                "updates unavailable — the updater did not start\n".utf8))
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var canCheck: Bool { controller != nil }

    /// Sparkle's own two switches, which it keeps in Meetfacts' defaults.
    /// Off, and changing nothing, while the updater is not running.
    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyInstalls: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    /// Called with the new version when a check finds one. The daily check was
    /// already running; nothing told anyone about it. Sparkle's own prompt is
    /// suppressed entirely once "automatically install" is ticked, and these
    /// apps are LSUIElement with no window, so an update could sit staged
    /// indefinitely with no sign of it anywhere.
    var onUpdateFound: ((String) -> Void)?

    /// The same version arrives on every check until it is installed. Announce
    /// it once rather than nagging daily.
    private var announced: String?

    private func announce(_ version: String) {
        guard announced != version else { return }
        announced = version
        onUpdateFound?(version)
    }

    /// Whether a recording is running; set by `AppController`.
    var isRecording: () -> Bool = { false }

    /// Told the version an update holds back for the recording, and nil
    /// once it goes ahead, so the menu can say so.
    var onPostponed: ((String?) -> Void)?

    /// The relaunch an update is waiting to do, held back for a recording.
    private var postponed: (() -> Void)?

    /// Hold back `install` — Sparkle's quit and relaunch — while a recording
    /// runs, and say whether it was held. Quitting mid-meeting to update
    /// would end the recording there.
    func postpone(_ install: @escaping () -> Void, version: String = "") -> Bool {
        guard isRecording() else { return false }
        logError(Data("update ready — relaunching once the recording stops\n".utf8))
        postponed = install
        onPostponed?(version)
        return true
    }

    /// The recording has stopped, or a start has failed: an update held back
    /// for it installs now, unless another recording has already started.
    ///
    /// ponytail: a recording that starts after `install()` has fired is not
    /// waited for — Sparkle's quit stops and saves it (`AppDelegate`), cut
    /// short. Rare (seconds between the two); hold the quit in
    /// `applicationShouldTerminate` if it ever bites.
    func recordingStopped() {
        guard !isRecording(), let install = postponed else { return }
        postponed = nil
        onPostponed?(nil)
        install()
    }

    /// An update downloaded by itself and staged to install when Meetfacts
    /// quits (`willInstallUpdateOnQuit`).
    private var stagedForQuit: UpdateAttempt?

    /// Meetfacts is quitting: an update staged for the quit is about to be
    /// installed by Sparkle's installer, after this process has gone, and
    /// nothing else would write it down (`willInstallUpdate` is not called
    /// for it). Called from willTerminate.
    func quitting(now: Date = Date()) {
        Self.attemptOnQuit(stagedForQuit, now: now, sessionEnding: sessionEnding)?.write()
    }

    /// What `quitting` writes down: the staged update, stamped now — the
    /// install happens in the next seconds, whenever it was downloaded.
    /// Nothing when none is staged, or Uninstall has run; nor when the
    /// session is ending, as a shutdown can kill the installer, which is no
    /// failure — Sparkle installs the staged update at the next launch — yet
    /// would read as one there ("Something on this Mac stopped the update").
    /// Pure.
    nonisolated static func attemptOnQuit(
        _ staged: UpdateAttempt?, now: Date, sessionEnding: Bool = false, uninstalled: Bool = Uninstall.done
    ) -> UpdateAttempt? {
        guard var attempt = staged, !sessionEnding, !uninstalled else { return nil }
        attempt.at = now
        return attempt
    }


    // MARK: - SPUUpdaterDelegate

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in Updater.shared.announce(version) }
    }

    /// Sparkle quits Meetfacts before its installer runs, so an installer
    /// that fails (seen: an endpoint-security tool refused moving the
    /// bundle) tells nobody, and the same update is offered again as if new.
    /// What was about to be installed is written down here for the copy that
    /// starts next to compare itself with (`UpdateAttempt.verdict`).
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        UpdateAttempt(item, at: Date()).write()
    }

    /// An update downloaded by itself, staged for the next quit. False: the
    /// install stays Sparkle's, on quit as it would be. Kept, so the quit can
    /// write it down (`quitting`).
    func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        stagedForQuit = UpdateAttempt(item, at: Date())
        return false
    }

    /// Held while a recording runs (`postpone`).
    func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        postpone(installHandler, version: item.displayVersionString)
    }

    // MARK: - SPUStandardUserDriverDelegate

    /// Gentle reminders: a scheduled check that finds an update while
    /// someone is busy elsewhere does not open Sparkle's window behind their
    /// windows, where a menu-bar app's window lands. The notification and
    /// the menu row say it instead (`announce`), and clicking either brings
    /// Sparkle's window up in front.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Sparkle shows it itself only when it would be in front anyway: just
    /// after launch, or after the Mac sat idle. Pure.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        announce(update.displayVersionString)
    }

    /// Seen: the notification has done its job.
    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        withdrawNotification(Self.availableNotification)
    }

    /// The id "Meetfacts X is available" is posted under.
    nonisolated static let availableNotification = "meetfacts.update-available"

    /// Sparkle's installer quits the app with a quit Apple event, and AppKit
    /// refuses that while any window has a sheet up ("App termination blocked
    /// by modal sheet"). Meetfacts has Check for Updates inside its Settings
    /// sheet, so Install and Relaunch waited there until the window was
    /// closed. Sparkle calls this just before it asks for the quit.
    ///
    /// It also books Meetfacts to come back once the installer is done. When the install
    /// fails (seen: the installer refused moving the old app, "Permission
    /// denied"), Sparkle relaunches nothing and launchd does not restart a
    /// clean exit, so the app was simply gone. With the LaunchAgent the job
    /// kickstarts it, and after a good install the relaunched copy's own
    /// hand-off replaces this job (same label) first. Without one — every
    /// install dragged from the disk image, and a login item written but not
    /// loaded yet — the job opens the bundle again, and the relaunched copy
    /// removes it as it starts (`cancelComeback`).
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        Self.scheduleComeback(agent: Self.agentDescription() != nil, after: 2, waitForInstall: true)
    }

    // MARK: - Handing over to launchd

    /// Started by launchd as the LaunchAgent itself, which sets
    /// XPC_SERVICE_NAME to the job's label: nothing to hand off to, so the
    /// `launchctl print` below (75 ms at every launch) need not run.
    nonisolated static func launchedByAgent(_ environment: [String: String]) -> Bool {
        environment["XPC_SERVICE_NAME"] == LoginItem.label
    }

    /// `launchctl print` for our LaunchAgent, or nil when it is not loaded.
    nonisolated static func agentDescription() -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["print", "gui/\(getuid())/\(LoginItem.label)"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// The first `key = value` line of `launchctl print` output.
    nonisolated static func value(of key: String, in output: String) -> String? {
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("\(key) = ") { return String(trimmed.dropFirst(key.count + 3)) }
        }
        return nil
    }

    /// Should this process give way to the LaunchAgent?
    ///
    /// Yes when the agent is loaded, is not this process, and runs this very
    /// executable: that is Sparkle's relaunch after an update, or the app
    /// opened from Finder. No agent (a drag install), a build run from a
    /// checkout, or a copy somewhere else keeps running as it is.
    nonisolated static func shouldHandOff(agent: String?, pid: Int32, executable: String?) -> Bool {
        guard let agent, let executable else { return false }
        return value(of: "pid", in: agent) != String(pid)
            && value(of: "program", in: agent) == executable
    }

    /// Start the LaunchAgent in this process's place. The caller exits next —
    /// only if this returns true, because false means nothing will start it.
    ///
    /// The kickstart runs from a launchd job of its own, two seconds later:
    /// started at once, the agent's copy could still find this one in
    /// `otherRunningInstance` and quit, leaving nothing running; and a plain
    /// child would not outlive us. The job removes itself once the kickstart
    /// has gone out (submitted jobs are kept alive until removed).
    @discardableResult
    static func handOffToAgent(after seconds: Int = 2) -> Bool {
        scheduleComeback(agent: true, after: seconds, waitForInstall: false)
    }

    /// The launchd job that brings Meetfacts back once this process is gone.
    nonisolated static let comebackJob = "\(LoginItem.label).relaunch"

    /// How long the comeback waits for this process to go before giving up:
    /// a quit that never finishes must not leave a job that opens Meetfacts
    /// whenever it finally does — after a quit someone meant.
    nonisolated static let comebackPatience = 30

    /// How long, counted with `comebackPatience` from the end of the first
    /// sleep, the comeback waits for the install to finish: for a build other
    /// than this one in the bundle, or for Sparkle's installer to be gone —
    /// finished, or refused, as a managed Mac's endpoint security refuses it.
    /// Nothing is started while the bundle is being swapped.
    nonisolated static let comebackInstallLimit = 60

    /// True while Sparkle's installer for this app runs. Sparkle 2 starts it
    /// as `Autoupdate <host bundle id> <home> <user>`, so the bundle id tells
    /// Meetfacts' installer from HoldFn's (a bare `pgrep -x Autoupdate` saw
    /// both). The bracket keeps the pattern from matching the comeback
    /// job's own `sh -c`, whose arguments hold this very text.
    nonisolated static let installerRunning = installerRunning(for: LoginItem.label)

    /// `installerRunning` for the app with bundle id `id`. Pure.
    nonisolated static func installerRunning(for id: String) -> String {
        "/usr/bin/pgrep -f '[A]utoupdate \(id.replacingOccurrences(of: ".", with: #"\."#)) '"
    }

    /// What that job runs, `seconds` from now. Once process `pid` has exited
    /// — within `comebackPatience` seconds, or never, and then nothing is
    /// started — and, with `waitForInstall`, after three seconds more, the
    /// bundle holds a build other than `build`, or no `Autoupdate` process of
    /// Meetfacts' is left (seen twice, a second apart), or `comebackInstallLimit` is up: a
    /// kickstart of the LaunchAgent when there is one, else `open -g` of
    /// `bundle` (Launch Services' own start, as Finder's would be, kept in
    /// the background). Then it removes itself. A blocked install used to
    /// leave nothing running for a fixed minute; now it is a few seconds.
    /// Only Sparkle's relaunch waits for an install: a hand-off from Finder
    /// or a relaunched copy has none to wait for, and waited seven seconds,
    /// or a minute while any app's `Autoupdate` ran. The pid, the path and
    /// the build are the script's arguments, so none is ever parsed as shell. Pure.
    nonisolated static func comeback(
        agent: Bool, after seconds: Int, waitForInstall: Bool, uid: uid_t, pid: Int32, bundle: String, build: String
    ) -> [String] {
        let start = agent ? "/bin/launchctl kickstart gui/\(uid)/\(LoginItem.label)" : #"/usr/bin/open -g "$2""#
        let installer = "\(installerRunning) >/dev/null"
        let install = #"/bin/sleep 3; gone=0; while [ "$i" -lt \#(comebackInstallLimit) ]; do "#
            + #"v=$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$2/Contents/Info.plist" 2>/dev/null) || v=; "#
            + #"[ -n "$v" ] && [ "$v" != "$3" ] && break; "#
            + "if \(installer); then gone=0; else gone=$((gone+1)); [ \"$gone\" -ge 2 ] && break; fi; "
            + #"/bin/sleep 1; i=$((i+1)); done; "#
        let wait = #"i=0; while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt \#(comebackPatience) ]; do /bin/sleep 1; i=$((i+1)); done; "#
            + #"/bin/kill -0 "$1" 2>/dev/null || { "# + (waitForInstall ? install : "")
        let script = "/bin/sleep \(seconds); \(wait)\(start); }; /bin/launchctl remove \(comebackJob)"
        return ["/bin/sh", "-c", script, "sh", String(pid), bundle, build]
    }

    /// Book the comeback. False when it could not be: no LaunchAgent and no
    /// app bundle to open (a bare binary), or launchctl refused.
    @discardableResult
    static func scheduleComeback(agent: Bool, after seconds: Int, waitForInstall: Bool) -> Bool {
        let bundle = Bundle.main.bundlePath
        guard agent || bundle.hasSuffix(".app") else { return false }
        _ = launchctl(["remove", comebackJob])
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let status = launchctl(
            ["submit", "-l", comebackJob, "--"]
                + comeback(
                    agent: agent, after: seconds, waitForInstall: waitForInstall, uid: getuid(), pid: getpid(),
                    bundle: bundle, build: build))
        guard status == 0 else {
            logError(Data(
                "could not book Meetfacts' comeback: launchctl submit exited \(status)\n".utf8))
            return false
        }
        return true
    }

    /// This copy is the comeback, or Sparkle's relaunch got here first: the
    /// job that would open Meetfacts again is not needed. Only without the
    /// LaunchAgent; with it, the hand-off's job is the one that started us
    /// and removes itself.
    static func cancelComeback() {
        _ = launchctl(["remove", comebackJob])
    }

    /// launchctl with `arguments`, waited for; its exit status, or -1 when it
    /// could not be started.
    @discardableResult
    nonisolated static func launchctl(_ arguments: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            logError(Data("launchctl \(arguments.first ?? "") failed: \(error)\n".utf8))
            return -1
        }
        task.waitUntilExit()
        return task.terminationStatus
    }
}
