import AppIntents
import Foundation

/// Start Recording and Stop Recording for Shortcuts, Siri, Spotlight, Voice
/// Control and a keyboard shortcut given to either in Shortcuts. They press
/// the menu's button (`AppController.toggle`), consent step included, and
/// only in the running app; nothing else starts a recording.
///
/// Meetfacts not running, with the LaunchAgent installed: the copy macOS
/// launches for the intent hands over to the agent and exits before
/// `perform` (`Updater.shouldHandOff`), so the intent fails and only the
/// agent starts, a couple of seconds later. Running it again then works.
struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description = IntentDescription(
        "Starts recording in Meetfacts, after the consent question when that is switched on.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try RecordingIntents.press(start: true)
        return .result()
    }
}

struct StopRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description = IntentDescription("Stops and saves the recording Meetfacts is making.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try RecordingIntents.press(start: false)
        return .result()
    }
}

/// Pause and Resume, as the menu's: one recording throughout, and nothing
/// captured while paused. Each fails, saying why, unless there is a
/// recording to pause, or a paused one to resume (`RecordingIntents.refusal`).
struct PauseRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Recording"
    static let description = IntentDescription(
        "Pauses the recording Meetfacts is making. Nothing is recorded until it resumes, and it stays one recording.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try RecordingIntents.setPaused(true)
        return .result()
    }
}

struct ResumeRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Recording"
    static let description = IntentDescription("Resumes the paused recording without starting a new one.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try RecordingIntents.setPaused(false)
        return .result()
    }
}

struct RecordingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: ["Start recording with \(.applicationName)", "Start a \(.applicationName) recording"],
            shortTitle: "Start Recording", systemImageName: "record.circle")
        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: ["Stop recording with \(.applicationName)", "Stop the \(.applicationName) recording"],
            shortTitle: "Stop Recording", systemImageName: "stop.circle")
        AppShortcut(
            intent: PauseRecordingIntent(),
            phrases: ["Pause recording with \(.applicationName)", "Pause the \(.applicationName) recording"],
            shortTitle: "Pause Recording", systemImageName: "pause.circle")
        AppShortcut(
            intent: ResumeRecordingIntent(),
            phrases: ["Resume recording with \(.applicationName)", "Resume the \(.applicationName) recording"],
            shortTitle: "Resume Recording", systemImageName: "play.circle")
    }
}

enum RecordingIntents {
    struct NotRunning: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource { "Meetfacts isn’t running." }
    }

    struct Refused: Error, CustomLocalizedStringResourceConvertible {
        let why: String
        var localizedStringResource: LocalizedStringResource { .init(stringLiteral: why) }
    }

    /// Whether Start (`start`) or Stop presses the button: Start only while
    /// nothing records or starts, so it never stops one; Stop only then, and
    /// during a start the press is kept until the recording runs
    /// (`AppController.toggling`).
    nonisolated static func presses(start: Bool, recordingOrStarting: Bool) -> Bool {
        start != recordingOrStarting
    }

    /// The window's Start/Stop Recording, which the daemon wires to the menu's.
    @MainActor
    static func press(start: Bool) throws {
        let window = SessionsWindowController.shared
        guard let toggle = window.onToggleRecording, let isRecording = window.isRecording else { throw NotRunning() }
        if presses(start: start, recordingOrStarting: isRecording()) { toggle() }
    }

    /// The window's Pause or Resume Recording. Where it would do nothing, it
    /// fails instead, saying why: a shortcut that reported success then had
    /// paused nothing.
    @MainActor
    static func setPaused(_ paused: Bool) throws {
        let window = SessionsWindowController.shared
        guard let set = window.onSetPaused, let phase = window.phase else { throw NotRunning() }
        if let why = refusal(pausing: paused, in: phase()) { throw Refused(why: why) }
        set(paused)
    }

    /// Why Pause (`pausing`) or Resume does nothing in `phase`; nil when it
    /// acts (`AppController.Phase.acts(pausing:)`).
    nonisolated static func refusal(pausing: Bool, in phase: AppController.Phase) -> String? {
        switch (pausing, phase) {
        case (true, .recording), (false, .paused): return nil
        case (_, .idle): return "Nothing is recording."
        case (_, .starting): return "Recording is still starting."
        case (_, .resuming): return "Recording is resuming."
        case (true, .paused): return "Recording is already paused."
        case (false, .recording): return "Recording isn’t paused."
        }
    }
}

/// Metadata.appintents, without which Shortcuts, Siri and Spotlight never see
/// the intents above. Xcode writes it after linking, with
/// appintentsmetadataprocessor, from the constant values the compiler
/// extracts; `swift build` extracts those too (Swift Build, beside the
/// objects) but never runs the processor, so the bundle step does. Only in
/// the checkout the binary was built in, with Xcode's processor at hand, as
/// for Assets.car (`AppIcon.bundle`); otherwise it says why and the app has
/// no intents. Never fails the bundle.
enum IntentsMetadata {
    static func write(into resources: URL, binary: String, minimumSystem: String) {
        let fm = FileManager.default
        guard let objects = objects(beside: binary),
              let names = try? fm.contentsOfDirectory(atPath: objects.path)
        else { return note("no Swift Build objects beside \(binary)") }
        let values = names.filter { $0.hasSuffix(".swiftconstvalues") }.map { objects.appendingPathComponent($0).path }
        let sources = objects.appendingPathComponent("meetfacts.SwiftFileList")
        guard !values.isEmpty, fm.fileExists(atPath: sources.path) else {
            return note("no .swiftconstvalues or meetfacts.SwiftFileList in \(objects.path)")
        }
        guard let tool = xcrun(["--find", "appintentsmetadataprocessor"]),
              let sdk = xcrun(["--sdk", "macosx", "--show-sdk-path"]),
              let build = xcrun(["xcodebuild", "-version"])?.split(separator: "\n")
                .first(where: { $0.hasPrefix("Build version ") })?.dropFirst("Build version ".count)
        else { return note("Xcode's appintentsmetadataprocessor is not installed") }
        let list = fm.temporaryDirectory.appendingPathComponent("meetfacts-constvalues-\(UUID().uuidString).txt")
        defer { try? fm.removeItem(at: list) }
        guard (try? values.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)) != nil
        else { return note("cannot write \(list.path)") }
        let ran = Install().run(tool, [
            "--output", resources.path,
            // …/XcodeDefault.xctoolchain/usr/bin/appintentsmetadataprocessor
            "--toolchain-dir", URL(fileURLWithPath: tool).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().path,
            "--module-name", "meetfacts",
            "--sdk-root", sdk,
            "--xcode-version", String(build),
            "--platform-family", "macOS",
            "--deployment-target", minimumSystem,
            "--target-triple", "arm64-apple-macos\(minimumSystem)",
            "--source-file-list", sources.path,
            "--swift-const-vals-list", list.path,
            "--no-app-shortcuts-localization",
            "--force",
        ])
        let actions = resources.appendingPathComponent("Metadata.appintents/extract.actionsdata")
        guard ran.status == 0, fm.fileExists(atPath: actions.path) else {
            try? fm.removeItem(at: resources.appendingPathComponent("Metadata.appintents"))
            return note("appintentsmetadataprocessor exited \(ran.status): \(ran.stderr.suffix(400))")
        }
    }

    /// .build/out/Products/<Configuration>/meetfacts → .build/out/Intermediates.noindex/
    /// meetfacts.build/<Configuration>/meetfacts-p.build/Objects-normal/arm64, Swift Build's layout.
    static func objects(beside binary: String) -> URL? {
        let products = URL(fileURLWithPath: binary).resolvingSymlinksInPath().deletingLastPathComponent()
        let out = products.deletingLastPathComponent().deletingLastPathComponent()
        guard products.deletingLastPathComponent().lastPathComponent == "Products" else { return nil }
        return out.appendingPathComponent(
            "Intermediates.noindex/meetfacts.build/\(products.lastPathComponent)/meetfacts-p.build/Objects-normal/arm64",
            isDirectory: true)
    }

    /// What xcrun prints, trimmed, or nil when it fails.
    private static func xcrun(_ arguments: [String]) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        return task.terminationStatus == 0 ? out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    private static func note(_ why: String) {
        FileHandle.standardError.write(Data("! no Metadata.appintents, so no Shortcuts or Siri actions: \(why)\n".utf8))
    }
}
