import AppKit
import Foundation
import Sparkle

/// Self-updating, for an app launchd owns.
///
/// Sparkle's default is to replace the bundle and relaunch the app itself.
/// That is right for an ordinary app and wrong here: the relaunched copy
/// would not be the job launchd manages, so the next login would start a
/// second one beside it. Instead the update installs, this process quits, and
/// launchd brings the new binary back under its own supervision.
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


    // MARK: - SPUUpdaterDelegate

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in Updater.shared.announce(version) }
    }

    /// True when launchd started this process from our LaunchAgent.
    ///
    /// Computed once, before Sparkle replaces the bundle, and thread-safe by
    /// virtue of being a `static let`.
    nonisolated static let isLaunchdManaged: Bool = {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["print", "gui/\(getuid())/com.meetfacts.Meetfacts"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return ownsPID(String(decoding: data, as: UTF8.self), pid: getpid())
    }()

    /// Does this `launchctl print` output describe *us*?
    ///
    /// The job existing is not enough: a second copy launched from Finder
    /// while the agent runs is not the managed one, and must be relaunched by
    /// Sparkle like any ordinary app.
    nonisolated static func ownsPID(_ output: String, pid: Int32) -> Bool {
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("pid = ") else { continue }
            return Int32(trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)) == pid
        }
        return false
    }

    nonisolated func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        // Only launchd's copy is handed over to launchd. Returning false
        // unconditionally meant an app installed by dragging it out of a disk
        // image — which has no LaunchAgent at all — installed its update,
        // quit, and never came back: Sparkle had been told not to relaunch it
        // and the kickstart below had no job to start.
        !Self.isLaunchdManaged
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        // Nothing to hand over when launchd is not running us — Sparkle was
        // told it may relaunch us itself, and kickstarting a job that does
        // not exist would just fail quietly.
        guard Self.isLaunchdManaged else { return }

        // Its own launchd job, on purpose. Sparkle is about to replace the
        // bundle and kill this process, so whatever restarts it has to outlive
        // us — and has to wait until the replacement is actually on disk. A
        // plain child does not outlive us: when the agent's process exits,
        // launchd kills everything it spawned, setsid or not, so the restart
        // never ran and the app stayed gone after "Install and Relaunch". The
        // job removes itself once the kickstart has gone out.
        let job = "com.meetfacts.Meetfacts.relaunch"
        let restart = "sleep 8; /bin/launchctl kickstart -k gui/\(getuid())/com.meetfacts.Meetfacts; /bin/launchctl remove \(job)"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            "/bin/launchctl remove \(job) 2>/dev/null; /bin/launchctl submit -l \(job) -- /bin/sh -c '\(restart)'",
        ]
        // Wait for the submit, which is quick: the job has to exist before
        // Sparkle takes this process down.
        guard (try? task.run()) != nil else { return }
        task.waitUntilExit()
    }
}
