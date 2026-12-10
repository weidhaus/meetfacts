import ArgumentParser
import Foundation

/// Inspect and name the diarized speakers of a session. Naming a speaker
/// rewrites that session's transcript AND saves the voice profile to
/// ~/.config/meetfacts/speakers.json, so future meetings label that person
/// automatically.
struct Speakers: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List, name, or re-detect the speakers of a session.",
        subcommands: [List.self, Name.self, Merge.self, Redo.self]
    )

    static func resolveSession(_ explicit: String?) throws -> URL {
        let fm = FileManager.default
        if let explicit {
            let url = URL(
                fileURLWithPath: (explicit as NSString).expandingTildeInPath, isDirectory: true)
            guard fm.fileExists(atPath: url.appendingPathComponent("transcript.json").path) else {
                logError(Data("no transcript.json in \(url.path)\n".utf8))
                throw ExitCode(1)
            }
            return url
        }
        let root = Config.resolveRoot(cliOverride: nil)
        let latest = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { fm.fileExists(atPath: $0.appendingPathComponent("transcript.json").path) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first
        guard let latest else {
            logError(Data("no transcribed sessions under \(root.path)\n".utf8))
            throw ExitCode(1)
        }
        return latest
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show detected speakers with sample lines.")

        @Option(name: .long, help: "Session directory (default: most recent).")
        var session: String?

        func run() throws {
            let dir = try Speakers.resolveSession(session)
            guard let speakers = SessionSpeakers.read(from: dir) else {
                print(
                    "no speaker data in \(dir.lastPathComponent) — session predates diarization, or it is disabled"
                )
                throw ExitCode(1)
            }
            let transcript = try Transcript.read(from: dir)
            print("session: \(dir.lastPathComponent)")
            for entry in speakers.speakers {
                print("• \(entry.label)")
                for seg in transcript.segments.filter({ $0.speaker == entry.label }).prefix(2) {
                    print("    \"\(seg.text.prefix(90))\"")
                }
            }
            print("\nname one with: meetfacts speakers name \"<label>\" \"<Real Name>\"")
        }
    }

    struct Merge: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Fold one speaker into another, when diarization split one person.")

        @Argument(help: "The label to fold away (\"them 3\" — or just 3).")
        var from: String

        @Argument(help: "The speaker it is really.")
        var into: String

        @Option(name: .long, help: "Session directory (default: most recent).")
        var session: String?

        func run() throws {
            let dir = try Speakers.resolveSession(session)
            do {
                try SpeakerNaming.merge(from, into: into, in: dir)
            } catch let error as SpeakerNaming.NamingError {
                logError(Data("\(error)\n".utf8))
                throw ExitCode(1)
            }
            print("✓ \(SpeakerNaming.canonical(from)) → \(into) in \(dir.lastPathComponent)")
        }
    }

    /// Re-run diarization with a known remote-speaker count and relabel the
    /// transcript in place. The automatic estimate is deliberately
    /// conservative on compressed call audio — when you know how many people
    /// were on the other side, this splits them.
    struct Redo: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Re-diarize with a known speaker count and relabel the transcript.")

        @Option(name: .long, help: "How many people were on the other side (not counting you).")
        var speakers: Int

        @Option(name: .long, help: "Session directory (default: most recent).")
        var session: String?

        func run() throws {
            let dir = try Speakers.resolveSession(session)

            guard let systemTrack = try SessionMeta.read(from: dir)
                .tracks.first(where: { $0.speaker == "them" })
            else {
                logError(Data("no system track in \(dir.path)\n".utf8))
                throw ExitCode(1)
            }
            let offset = TimeInterval(systemTrack.offsetMs) / 1000
            let audio = dir.appendingPathComponent(systemTrack.file)

            logError(
                Data("re-diarizing \(systemTrack.file) with \(speakers) speaker(s)…\n".utf8))
            let count = speakers
            let result = try runBlocking {
                try await SpeakerDiarizer(numSpeakers: count).diarize(audio)
            }

            // Locked from the read to the writes: the app naming a speaker
            // here meanwhile is not written over (meetfacts#75).
            let labeler = try SpeakerStoreLock.with { try relabel(dir, result: result, offset: offset) }
            print("✓ relabeled \(dir.lastPathComponent) — \(labeler.labelSummary)")
            print("  name them with: meetfacts speakers name \"<label>\" \"<Real Name>\"")
        }

        private func relabel(_ dir: URL, result: SpeakerDiarizer.Result, offset: TimeInterval) throws -> SpeakerLabeler {
            let labeler = SpeakerLabeler(result: result, registry: SpeakerRegistry())
            var transcript = try Transcript.read(from: dir)
            let mic = transcript.mic ?? "me"
            for i in transcript.segments.indices where transcript.segments[i].speaker != mic {
                let seg = transcript.segments[i]
                let start = TimeInterval(seg.start_ms) / 1000 - offset
                let end = TimeInterval(seg.end_ms) / 1000 - offset
                transcript.segments[i].speaker = labeler.label(start: start, end: end) ?? "them"
            }
            try transcript.write(to: dir)
            try labeler.writeSidecar(to: dir)
            return labeler
        }
    }

    struct Name: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Name a speaker; updates the transcript and remembers the voice.")

        @Argument(help: "Current label (\"them 2\" — or just 2).")
        var label: String

        @Argument(help: "The person's name.")
        var name: String

        @Option(name: .long, help: "Session directory (default: most recent).")
        var session: String?

        func run() throws {
            let dir = try Speakers.resolveSession(session)
            let result: SpeakerNaming.Renamed
            do {
                result = try SpeakerNaming.rename(label, to: name, in: dir)
            } catch let error as SpeakerNaming.NamingError {
                logError(Data("\(error)\n".utf8))
                throw ExitCode(1)
            }

            print("✓ \(result.previous) → \(name) in \(dir.lastPathComponent)")
            guard result.voiceLearned else { return }
            print("✓ voice saved — future meetings will label \(name) automatically")
        }
    }
}