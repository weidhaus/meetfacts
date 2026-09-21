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

    // MARK: - SPUUpdaterDelegate

    nonisolated func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        // See the note above: launchd relaunches us, not Sparkle.
        false
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        // Detached on purpose. Sparkle is about to replace the bundle and kill
        // this process, so whatever restarts it has to outlive us — and has to
        // wait until the replacement is actually on disk.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            "sleep 8; /bin/launchctl kickstart -k gui/\(getuid())/com.patronum.quill",
        ]
        try? task.run()
    }
}
