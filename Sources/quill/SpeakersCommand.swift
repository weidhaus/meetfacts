import ArgumentParser
import Foundation

/// Inspect and name the diarized speakers of a session. Naming a speaker
/// rewrites that session's transcript AND saves the voice profile to
/// ~/.config/quill/speakers.json, so future meetings label that person
/// automatically.
struct Speakers: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List, name, or re-detect the speakers of a session.",
        subcommands: [List.self, Name.self, Redo.self]
    )

    static func resolveSession(_ explicit: String?) throws -> URL {
        let fm = FileManager.default
        if let explicit {
            let url = URL(
                fileURLWithPath: (explicit as NSString).expandingTildeInPath, isDirectory: true)
            guard fm.fileExists(atPath: url.appendingPathComponent("transcript.json").path) else {
                FileHandle.standardError.write(Data("no transcript.json in \(url.path)\n".utf8))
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
            FileHandle.standardError.write(Data("no transcribed sessions under \(root.path)\n".utf8))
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
            print("\nname one with: quill speakers name \"<label>\" \"<Real Name>\"")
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

            // Minimal meta read: the system track's filename and start offset.
            let metaURL = dir.appendingPathComponent("meta.json")
            guard
                let data = try? Data(contentsOf: metaURL),
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let files = json["files"] as? [String: String],
                let systemFile = files["system"]
            else {
                FileHandle.standardError.write(Data("no system track in \(dir.path)\n".utf8))
                throw ExitCode(1)
            }
            let offsets = json["start_offset_ms"] as? [String: Int] ?? [:]
            let offset = TimeInterval(offsets["system"] ?? 0) / 1000
            let audio = dir.appendingPathComponent(systemFile)

            FileHandle.standardError.write(Data("re-diarizing \(systemFile) with \(speakers) speaker(s)…\n".utf8))
            final class Box: @unchecked Sendable {
                var outcome: Result<SpeakerDiarizer.Result, Error>?
            }
            let box = Box()
            let sem = DispatchSemaphore(value: 0)
            let count = speakers
            Task.detached {
                do {
                    let diarizer = SpeakerDiarizer(numSpeakers: count)
                    box.outcome = .success(try await diarizer.diarize(audio))
                } catch {
                    box.outcome = .failure(error)
                }
                sem.signal()
            }
            sem.wait()
            let result = try box.outcome!.get()

            let labeler = SpeakerLabeler(result: result, registry: SpeakerRegistry())
            var transcript = try Transcript.read(from: dir)
            for i in transcript.segments.indices where transcript.segments[i].speaker != "me" {
                let seg = transcript.segments[i]
                let start = TimeInterval(seg.start_ms) / 1000 - offset
                let end = TimeInterval(seg.end_ms) / 1000 - offset
                transcript.segments[i].speaker = labeler.label(start: start, end: end) ?? "them"
            }
            try transcript.write(to: dir)
            try labeler.writeSidecar(to: dir)

            print("✓ relabeled \(dir.lastPathComponent) — \(labeler.labelSummary)")
            print("  name them with: quill speakers name \"<label>\" \"<Real Name>\"")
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
            guard var speakers = SessionSpeakers.read(from: dir) else {
                FileHandle.standardError.write(
                    Data("no speaker data for \(dir.lastPathComponent)\n".utf8))
                throw ExitCode(1)
            }

            let trimmed = label.trimmingCharacters(in: .whitespaces)
            let wanted = Int(trimmed).map { "them \($0)" } ?? trimmed
            guard
                let index = speakers.speakers.firstIndex(where: {
                    $0.label.lowercased() == wanted.lowercased()
                })
            else {
                let known = speakers.speakers.map(\.label).joined(separator: ", ")
                FileHandle.standardError.write(
                    Data("no speaker \"\(wanted)\" — session has: \(known)\n".utf8))
                throw ExitCode(1)
            }

            var registry = SpeakerRegistry()
            try registry.learn(name: name, embedding: speakers.speakers[index].embedding)

            let old = speakers.speakers[index].label
            var transcript = try Transcript.read(from: dir)
            for i in transcript.segments.indices where transcript.segments[i].speaker == old {
                transcript.segments[i].speaker = name
            }
            try transcript.write(to: dir)
            speakers.speakers[index].label = name
            try speakers.write(to: dir)

            print("✓ \(old) → \(name) in \(dir.lastPathComponent)")
            print("✓ voice saved — future meetings will label \(name) automatically")
        }
    }
}