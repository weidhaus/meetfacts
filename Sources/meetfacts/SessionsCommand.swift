import AppKit
import ArgumentParser

/// Open the sessions window without starting the daemon.
///
/// The window is also on the menu, which is where it is meant to be used from.
/// This exists so it can be opened — and looked at — while a daemon is already
/// running, without a second menu bar item fighting the first.
struct SessionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sessions",
        abstract: "Open the sessions window."
    )

    func run() throws {
        // Synchronous entry, and the whole body inside assumeIsolated — see
        // Run.run() and RunBlocking.swift. NSApplication.run() must be entered
        // from the main thread, and putting it inside a Task leaves the main
        // dispatch queue undrained for the life of the process.
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            // .accessory, like the daemon: no dock icon, no menu bar of its
            // own. Closing the window is the only way out, so that is what
            // quits.
            app.setActivationPolicy(.accessory)
            SessionsWindowController.shared.onClose = { NSApp.terminate(nil) }
            SessionsWindowController.shared.show()
            app.run()
        }
    }
}
