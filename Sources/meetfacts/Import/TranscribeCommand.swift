import ArgumentParser
import Foundation
import os

/// `meetfacts transcribe FILE…`: the same import as a drop on the icon, for
/// scripts — Hazel, Shortcuts' Run Shell Script, a folder action, a cron job.
/// Each file becomes a session in the library, is transcribed here and now
/// with speakers told apart, and its transcript is written as files beside
/// it (or into --out) in the formats asked for. Exits non-zero when any file
/// was not transcribed, so a script can tell.
struct TranscribeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe audio or video files into sessions, and write their transcripts as files."
    )

    @Argument(help: "Audio or video files.")
    var files: [String]

    @Option(name: .long, help: "txt, md, srt, vtt or json. Repeat for several. Default: txt.")
    var format: [String] = []

    @Option(name: .long, help: "Folder for the transcript files. Default: beside each file.")
    var out: String?

    @Flag(name: .long, help: "Leave speaker names out.")
    var noSpeakers = false

    @Flag(name: .long, help: "Leave timestamps out of text and Markdown.")
    var noTimestamps = false

    @Option(name: .long, help: "Subtitles: characters a line may hold (24–80). Default: 42.")
    var lineLength: Int?

    static func format(named name: String) -> TranscriptExport.FileFormat? {
        switch name.lowercased() {
        case "txt", "text": .text
        case "md", "markdown": .markdown
        case "srt": .srt
        case "vtt", "webvtt": .vtt
        case "json": .json
        default: nil
        }
    }

    func run() throws {
        var formats: [TranscriptExport.FileFormat] = []
        for name in format {
            guard let parsed = Self.format(named: name) else {
                throw ValidationError("unknown format “\(name)”: use txt, md, srt, vtt or json")
            }
            if !formats.contains(parsed) { formats.append(parsed) }
        }
        if formats.isEmpty { formats = [.text] }
        guard Config.transcriptionEnabled() else {
            throw ValidationError("transcription is switched off (transcription.enabled in the config)")
        }
        var options = TranscriptExport.Options()
        options.speakers = !noSpeakers
        options.timestamps = !noTimestamps
        if let lineLength { options.lineLength = lineLength }
        let sources = files.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
        let out = out.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        let root = Config.resolveRoot(cliOverride: nil)
        let failures = try Self.spinning { [formats, options] in
            await Self.transcribe(sources, root: root, formats: formats, options: options, out: out)
        }
        if failures > 0 { throw ExitCode(1) }
    }

    /// Each file into a session, all of them transcribed, then written out.
    /// Returns how many did not make it.
    static func transcribe(
        _ sources: [URL], root: URL, formats: [TranscriptExport.FileFormat], options: TranscriptExport.Options,
        out: URL?
    ) async -> Int {
        var failures = 0
        var made: [(source: URL, dir: URL)] = []
        for source in sources {
            do {
                let imported = try await MediaImport.makeSession(from: source, in: root)
                made.append((source, imported.dir))
                print("→ \(source.lastPathComponent): session \(imported.dir.lastPathComponent)")
            } catch {
                logError(Data("✗ \(source.lastPathComponent): \(error)\n".utf8))
                failures += 1
            }
        }
        guard !made.isEmpty else { return failures }

        let coordinator = TranscriptionCoordinator()
        let (statuses, continuation) = AsyncStream<TranscriptionCoordinator.Status>.makeStream()
        await coordinator.setStatusHandler { continuation.yield($0) }
        for job in made { await coordinator.enqueue(job.dir) }
        waiting: for await status in statuses {
            switch status {
            case .idle, .failed, .modelsNeeded: break waiting
            case .preparingModel: print("  loading the speech model…")
            case .transcribing(let title, _): print("  transcribing \(title)…")
            }
        }

        for job in made {
            let session = SessionStore.load(dir: job.dir)
            guard session.hasTranscript else {
                let why = session.logTail.map { ": \($0)" } ?? ""
                logError(Data("✗ \(job.source.lastPathComponent) was not transcribed\(why)\n".utf8))
                failures += 1
                continue
            }
            let folder = out ?? job.source.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let result = TranscriptExport.export([session], formats: formats, options: options, to: folder)
            for url in result.written { print("✓ \(url.path)") }
            if !result.failed.isEmpty || !result.skipped.isEmpty {
                logError(Data("✗ \(job.source.lastPathComponent): not all files could be written\n".utf8))
                failures += 1
            }
        }
        return failures
    }

    /// `runBlocking`, but with the main run loop turning while it waits:
    /// the queue hops to the main actor (naming voices, asking about a model
    /// download), and a main thread blocked on a semaphore never takes those.
    static func spinning<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
        let outcome = OSAllocatedUnfairLock<Result<T, Error>?>(initialState: nil)
        Task.detached {
            let result: Result<T, Error>
            do { result = .success(try await operation()) } catch { result = .failure(error) }
            outcome.withLock { $0 = result }
        }
        while outcome.withLock({ $0 == nil }) {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return try outcome.withLock { $0! }.get()
    }
}
