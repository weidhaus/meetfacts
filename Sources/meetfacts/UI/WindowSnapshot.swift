import AppKit
import ArgumentParser
import SwiftUI

/// Temporary: renders the Settings window page by page, and the library with
/// one made-up meeting, light and dark, to PNGs. Dropped before merge.
struct WindowSnapshot: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "window-snapshot", shouldDisplay: false)
    @Option var out: String

    func run() throws {
        MainActor.assumeIsolated { runMain() }
    }

    private struct NoVault: LicenceVault {
        func read() -> LicenceRecord? { nil }
        func write(_ record: LicenceRecord) -> Bool { false }
        func clear() -> LicenceRemoval { .removed }
    }

    private struct NoPolar: PolarTransport {
        func post(_ url: URL, body: Data) async -> PolarResponse { .unreachable("snapshot") }
    }

    @MainActor
    private func runMain() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)
        let dir = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-snap-\(UUID().uuidString)")
        let recordings = scratch.appendingPathComponent("Recordings")
        try? FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        setenv("MEETFACTS_CONFIG", scratch.appendingPathComponent("config.json").path, 1)
        try? Config.set("recordings_dir", to: recordings.path)
        var obsidian = ExportDestination(name: "Obsidian vault", kind: .folder)
        obsidian.folder = NSHomeDirectory() + "/Notes/Meetings"
        var slack = ExportDestination(name: "#sales-calls", kind: .slack)
        slack.trigger = .manual
        slack.rules.titleIncludes = ["Acme", "Demo"]
        slack.rules.minMinutes = 15
        try? Config.setExportDestinations([obsidian, slack])

        // One meeting for the library.
        let session = recordings.appendingPathComponent("2026.12.09-1304")
        try? FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let meta: [String: Any] = ["started": "2026-12-09T12:04:00Z", "ended": "2026-12-09T12:17:21Z", "duration_seconds": 801]
        try? JSONSerialization.data(withJSONObject: meta).write(to: session.appendingPathComponent("meta.json"))
        let lines = [
            ("them", "Thanks for making the time. Did you get a chance to look at the proposal?"),
            ("you", "I did. The scope looks right, but I'd like to move the pilot to March."),
            ("them", "March works. Should we keep all three sites, or start with one?"),
            ("you", "Let's start with Hamburg, and add the other two once it runs."),
        ]
        let segments = lines.enumerated().map { i, line in
            #"{"speaker":"\#(line.0)","start_ms":\#(i * 6000),"end_ms":\#(i * 6000 + 5000),"text":"\#(line.1)"}"#
        }.joined(separator: ",")
        let body = #"{"engine":"parakeet","model":"v3","created_at":"2026-12-09T12:18:00Z","segments":["# + segments + "]}"
        try? Data(body.utf8).write(to: session.appendingPathComponent("transcript.json"))
        try? Data("Pilot planning with Acme".utf8).write(to: session.appendingPathComponent("name.txt"))

        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let model = SessionsModel(licence: { true })
            model.appearance = dark ? .dark : .light
            var controller: SettingsWindowController!
            controller = SettingsWindowController(model: model, frameName: nil, panes: { tab in
                let page: AnyView?
                switch tab {
                case .home:
                    page = AnyView(HomePane(
                        status: .init(speech: "Parakeet v3 · 25 languages", summaries: "Apple Intelligence",
                                      plan: "Pro trial · 24 days left", destinations: 2),
                        choose: { _ in }))
                case .licence:
                    page = AnyView(LicencePane(vault: NoVault(), transport: NoPolar(), trialStarted: Date().addingTimeInterval(-6 * 86_400), runsPro: { false }))
                default: page = nil
                }
                let host = NSHostingController(rootView: SettingsSheet(tab: tab, choose: { controller.navigation.choose($0) }, page: page).environment(model))
                host.sizingOptions = []
                return host
            }, onClose: { _ in })
            for tab in SettingsSheet.Tab.allCases {
                let window = controller.prepare(tab)
                shoot(window, dir.appendingPathComponent("settings-\(tab.rawValue.lowercased())-\(look).png"))
            }
            // A narrow window: two columns fold into one.
            let window = controller.prepare(.general)
            window.setContentSize(NSSize(width: 820, height: 700))
            shoot(window, dir.appendingPathComponent("settings-general-narrow-\(look).png"))
            window.setContentSize(SettingsWindowController.defaultSize)
            // The Export editor, in the page.
            let editing = SettingsWindowController(model: model, frameName: nil, panes: { tab in
                let page: AnyView? = tab == .export
                    ? AnyView(ExportEditor(draft: slack, isNew: false, save: { _ in }, delete: { _ in }, cancel: {}))
                    : nil
                let host = NSHostingController(rootView: SettingsSheet(tab: tab, page: page).environment(model))
                host.sizingOptions = []
                return host
            }, onClose: { _ in })
            let exportWindow = editing.prepare(.export)
            shoot(exportWindow, dir.appendingPathComponent("settings-export-editor-\(look).png"))
            exportWindow.close()
            controller.window?.close()

            // The library and its toolbar, wide and narrow.
            let library = SessionsWindowController.shared
            library.model.appearance = dark ? .dark : .light
            library.show()
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            if let window = NSApp.windows.first(where: { $0 is SessionsWindow }) {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.setContentSize(NSSize(width: 1100, height: 680))
                shoot(window, dir.appendingPathComponent("library-\(look).png"))
                window.setContentSize(NSSize(width: 760, height: 680))
                shoot(window, dir.appendingPathComponent("library-narrow-\(look).png"))
                window.orderOut(nil)
            }
        }
        _ = app
    }

    /// The window, key and active so its controls draw as they do in use,
    /// drawn to a PNG at 2x whatever the display's scale; and through the
    /// window server as well.
    @MainActor
    private func shoot(_ window: NSWindow, _ path: URL) {
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        if let frame = window.contentView?.superview,
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(frame.bounds.width * 2), pixelsHigh: Int(frame.bounds.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        {
            rep.size = frame.bounds.size
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: path)
        }
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", path.deletingPathExtension().path + "-ws.png"]
        try? shot.run()
        shot.waitUntilExit()
        print(path.path)
    }
}
