import AVFoundation
import AppKit
import ArgumentParser
import SwiftUI

// The site's app screenshots. scripts/app-shots.mjs copies this file into a detached worktree of the app (never the
// app's own checkout), registers it as a hidden subcommand and runs it with demo settings. Offscreen only: the windows
// are made far off screen and never ordered in. The library reads invented meetings from the capture folder
// (MEETFACTS_CONFIG's recordings_dir), Pro comes from RunPro rather than the keychain, and the bundle id is a capture
// one, so no real defaults are read.
struct SiteCapture: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "site-capture", shouldDisplay: false)
    @Option var out: String

    func run() throws { MainActor.assumeIsolated { Capture(out: URL(fileURLWithPath: out)).run() } }
}

@MainActor
private final class Capture {
    let out: URL
    let root = Config.resolveRoot(cliOverride: nil)
    let model = SessionsModel(licence: { true })
    var activities: [String: SessionActivity] = [:]

    init(out: URL) { self.out = out }

    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    func run() {
        precondition(root.path.contains("site-capture"), "recordings_dir must be the capture folder, not \(root.path)")
        precondition(Bundle.main.bundleIdentifier?.hasSuffix("sitecapture") == true, "capture bundle id")
        RunPro.start(true)
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        fixtures()
        // As the running app has it: a failed transcription offers Retry.
        SessionsWindowController.shared.onRetryTranscription = { _ in }
        model.activityLookup = { [unowned self] in { self.activities[$0.lastPathComponent] ?? .idle } }
        model.reload()
        spin(1)
        model.modelsReady = true
        model.readingSize = 15
        let window = SessionsWindow(
            contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: NSSize(width: 1040, height: 760)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Meetfacts"
        window.contentView = NSHostingView(rootView: SessionsView(model: model))
        spin(1)
        select(sync)
        shoot(window, "library-transcript", "A meeting's transcript: the player with both tracks, the speakers named, and where it was paused.")
        select(sync, pane: .summary)
        shoot(window, "library-summary", "The same meeting's summary: overview, decisions, action items with their owners.", settle: 1.2)
        select(supplier)
        shoot(window, "library-interrupted", "A recording whose transcription was cut short by a crash: kept, with Retry.")
        model.paused = true
        select(budget)
        shoot(window, "library-paused", "A recording in progress while it is paused.")
        model.paused = false

        let consent = ConsentModel()
        consent.language = .en
        standalone(ConsentView(model: consent).background(Color(nsColor: .windowBackgroundColor)), "consent",
                   "The consent step (Settings › Meetings, off unless switched on): the question to read out before recording.")
        try? Config.set("consent_enabled", to: true)
        standalone(SettingsSheet(tab: .meetings).environment(model).frame(width: 560), "settings-meetings",
                   "Settings › Meetings, with the consent step switched on.")
        precondition(NSApp.windows.allSatisfy { !$0.isVisible }, "a window became visible")
    }

    // MARK: Invented meetings

    let sync = "2026.11.06-1000", design = "2026.11.05-1430", onboarding = "2026.11.05-0900"
    let roadmap = "2026.11.04-1600", oneOnOne = "2026.11.03-1100", supplier = "2026.11.06-1500", budget = "2026.11.07-0930"

    func fixtures() {
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        func dir(_ name: String, _ title: String, started: String, seconds: Int) -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            let meta = "{\"started\": \"\(started)\", \"duration_seconds\": \(seconds), \"files\": {\"mic\": \"mic.caf\", \"system\": \"system.caf\"}}"
            try? Data(meta.utf8).write(to: url.appendingPathComponent("meta.json"))
            try? Data(title.utf8).write(to: url.appendingPathComponent("name.txt"))
            return url
        }
        let lines: [(String, Int, String)] = [
            ("me", 0, "Morning. Two things today: the beta date, and who writes the release notes."),
            ("Alex", 18, "Before we start, can we stop for five minutes? I have to sign for a delivery downstairs."),
            ("me", 31, "Sure, I will pause the recording."),
            ("me", 38, "Back on. The beta first: Alex, where are we?"),
            ("Alex", 192, "It can go out on Thursday if the sign-in fix is merged by Wednesday."),
            ("Sam", 580, "It is in review now. I would rather not promise Wednesday until the tests pass."),
            ("me", 1025, "Fair. Wednesday for the fix, Thursday for the beta. Sam, can you draft the release notes?"),
            ("Sam", 1210, "Yes, by Wednesday evening, from the merged changes."),
            ("Alex", 1450, "And keep them short. Three lines a feature at most."),
        ]
        let segments = lines.map { Transcript.Segment(speaker: $0.0, start_ms: $0.1 * 1000, end_ms: $0.1 * 1000 + 9_000, text: $0.2) }
        let main = dir(sync, "Weekly product sync", started: "2026-11-06T09:00:00Z", seconds: 1500)
        try? Transcript(engine: "parakeet", model: "v3", created_at: "now", segments: segments,
                        pauses: [.init(at_ms: 36_000, wall_seconds: 360)]).write(to: main)
        let summary = MeetingSummary(
            title: "Weekly product sync",
            overview: "The beta goes out on Thursday if the sign-in fix is merged by Wednesday. Sam drafts the release notes by Wednesday evening, at most three lines a feature.",
            keyPoints: ["The sign-in fix is in review; its tests decide the date."],
            decisions: ["The beta ships on Thursday.", "Release notes stay at three lines a feature."],
            actionItems: [
                .init(task: "Merge the sign-in fix by Wednesday", owner: "Sam"),
                .init(task: "Draft the release notes", owner: "Sam"),
                .init(task: "Send the beta invite on Thursday", owner: "me"),
                .init(task: "Check the review status tomorrow", owner: "Alex", done: true),
            ],
            engine: "Apple on-device model")
        try? summary.write(to: main, title: "Weekly product sync")
        silentTracks(main, seconds: 1500)

        for (name, title, started, seconds) in [
            (design, "Design review", "2026-11-05T13:30:00Z", 2400), (onboarding, "Customer onboarding call", "2026-11-05T08:00:00Z", 1500),
            (roadmap, "Roadmap planning", "2026-11-04T15:00:00Z", 3300), (oneOnOne, "1:1 with Sam", "2026-11-03T10:00:00Z", 1200),
        ] {
            let d = dir(name, title, started: started, seconds: seconds)
            try? Transcript(engine: "parakeet", model: "v3", created_at: "now", segments: Array(segments.prefix(3)), pauses: nil).write(to: d)
        }
        let crashed = dir(supplier, "Supplier call", started: "2026-11-06T14:00:00Z", seconds: 900)
        silentTracks(crashed, seconds: 60)
        try? Data("2026-11-06T14:16:02Z transcription failed: \(TranscriptionCoordinator.interruptedReason)\n".utf8)
            .write(to: crashed.appendingPathComponent("transcribe.log"))
        _ = dir(budget, "Budget check-in", started: "2026-11-07T08:30:00Z", seconds: 600)
        activities = [budget: .recording]
    }

    func silentTracks(_ dir: URL, seconds: Int) {
        for name in ["mic.caf", "system.caf"] {
            let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
            guard let file = try? AVAudioFile(forWriting: dir.appendingPathComponent(name), settings: format.settings),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(8000 * seconds))
            else { continue }
            buffer.frameLength = buffer.frameCapacity
            try? file.write(from: buffer)
        }
    }

    // MARK: Rendering

    func select(_ id: String, pane: Pane = .transcript) {
        model.selection = [id]
        model.pane = pane
        spin(0.6)
    }

    /// Sidebar materials blend with what is behind the window, and there is nothing behind one that
    /// is never on screen: drawn within the window instead, as the window's own colours.
    func flatten(_ view: NSView) {
        if let effect = view as? NSVisualEffectView { effect.blendingMode = .withinWindow; effect.state = .active }
        view.subviews.forEach(flatten)
    }

    func png(_ view: NSView, _ name: String, _ about: String, crop: CGRect? = nil) {
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        let file = "\(name)@2x.png"
        var image = rep.cgImage!
        if let crop { image = image.cropping(to: CGRect(x: crop.minX * 2, y: crop.minY * 2, width: crop.width * 2, height: crop.height * 2))! }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(file))
        print("SHOT\t\(file)\t\(image.width)x\(image.height)\t\(about)")
    }

    /// The window's reading side: the sidebar and toolbar are glass, which has nothing behind it to sample when the
    /// window is never on screen, so they are cut off rather than drawn wrong.
    func shoot(_ window: NSWindow, _ name: String, _ about: String, settle: Double = 0.8) {
        for (mode, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: look)
            spin(settle)
            let frame = window.contentView?.superview ?? window.contentView!
            flatten(frame)
            spin(0.2)
            png(frame, "\(name)-\(mode)", about, crop: CGRect(x: 270, y: 52, width: frame.bounds.width - 272, height: frame.bounds.height - 54))
        }
    }

    func standalone(_ view: some View, _ name: String, _ about: String) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        for (mode, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: look)
            host.appearance = NSAppearance(named: look)
            spin(0.6)
            let size = host.fittingSize
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            spin(0.3)
            png(host, "\(name)-\(mode)", about)
        }
    }
}
