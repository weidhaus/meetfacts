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
final class Updater: NSObject, SPUUpdaterDelegate {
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
                startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        }
    }

    /// Menu action. Sparkle shows its own window from here.
    func checkForUpdates() {
        guard let controller else {
            FileHandle.standardError.write(Data(
                "updates unavailable — the updater did not start\n".utf8))
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var canCheck: Bool { controller != nil }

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

    /// The relaunch an update is waiting to do, held back for a recording.
    private var postponed: (() -> Void)?

    /// Hold back `install` — Sparkle's quit and relaunch — while a recording
    /// runs, and say whether it was held. Quitting mid-meeting to update
    /// would end the recording there.
    func postpone(_ install: @escaping () -> Void) -> Bool {
        guard isRecording() else { return false }
        FileHandle.standardError.write(Data("update ready — relaunching once the recording stops\n".utf8))
        postponed = install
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
        install()
    }


    // MARK: - SPUUpdaterDelegate

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in Updater.shared.announce(version) }
    }

    /// Held while a recording runs (`postpone`).
    func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        postpone(installHandler)
    }

    /// Sparkle's installer quits the app with a quit Apple event, and AppKit
    /// refuses that while any window has a sheet up ("App termination blocked
    /// by modal sheet"). Meetfacts has Check for Updates inside its Settings
    /// sheet, so Install and Relaunch waited there until the window was
    /// closed. Sparkle calls this just before it asks for the quit.
    ///
    /// It also books the LaunchAgent to start in a minute. When the install
    /// fails (seen: the installer refused moving the old app, "Permission
    /// denied"), Sparkle relaunches nothing and launchd does not restart a
    /// clean exit, so the app was simply gone. After a good install the
    /// relaunched copy's own hand-off replaces this job (same label) first.
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        if Self.agentDescription() != nil { Self.handOffToAgent(after: 60) }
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

    /// Start the LaunchAgent in this process's place. The caller exits next.
    ///
    /// The kickstart runs from a launchd job of its own, two seconds later:
    /// started at once, the agent's copy could still find this one in
    /// `otherRunningInstance` and quit, leaving nothing running; and a plain
    /// child would not outlive us. The job removes itself once the kickstart
    /// has gone out (submitted jobs are kept alive until removed).
    static func handOffToAgent(after seconds: Int = 2) {
        let job = "\(LoginItem.label).relaunch"
        let start = "sleep \(seconds); /bin/launchctl kickstart gui/\(getuid())/\(LoginItem.label); /bin/launchctl remove \(job)"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            "/bin/launchctl remove \(job) 2>/dev/null; /bin/launchctl submit -l \(job) -- /bin/sh -c '\(start)'",
        ]
        guard (try? task.run()) != nil else { return }
        task.waitUntilExit()
    }
}
