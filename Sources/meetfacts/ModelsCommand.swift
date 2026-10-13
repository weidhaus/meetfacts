import ArgumentParser
import Foundation

/// `meetfacts models` — the only way a speech or speaker model gets into
/// Meetfacts. Nothing here downloads: `import` copies a folder the person
/// already has, and the rest report on, re-check or exercise that copy.
struct ModelsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "models",
        abstract: "Install and check the speech and speaker models. Meetfacts never downloads them.",
        subcommands: [Status.self, Guide.self, Import.self, Verify.self, Check.self],
        defaultSubcommand: Status.self
    )

    /// The models this configuration would actually load.
    static func wanted() -> [LocalModel] {
        let version = ParakeetEngine.version(forConfigured: Config.transcriptionEngine()) ?? .v3
        let speech = ParakeetEngine.localModel(for: version)
        return Config.diarizationEnabled() ? [speech, .diarization] : [speech]
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show which models are installed.")

        func run() throws {
            let store = LocalModelStore.standard
            let wanted = ModelsCommand.wanted()
            print("models folder: \(store.root.path)")
            print()
            for model in LocalModel.allCases {
                let (installed, line) = store.summary(of: model)
                let used = wanted.contains(model)
                if installed {
                    print("✓ \(model.rawValue): \(line)")
                } else if used {
                    print("✗ \(model.rawValue): \(line)")
                } else {
                    print("- \(model.rawValue): not installed, and not needed by the current config")
                }
            }
            print()
            print("Meetfacts does not download models. `meetfacts models guide` has the steps.")
        }
    }

    struct Guide: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the steps for downloading and importing the models yourself.")

        func run() throws {
            print(LocalModelGuide.text)
        }
    }

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "import",
            abstract: "Copy a model folder you downloaded into Meetfacts, after checking it.")

        @Argument(help: "The folder the model files are in.")
        var folder: String

        @Option(name: .customLong("as"), help: "Which model this is: parakeet-v3, parakeet-v2 or diarization. Worked out from the folder when omitted.")
        var model: String?

        @Flag(name: .long, help: "Accept files that are not the revision this version recognises. They are recorded as unpinned.")
        var allowUnpinned = false

        func run() throws {
            var wanted: LocalModel?
            if let model {
                guard let named = LocalModel(rawValue: model) else {
                    throw ValidationError(
                        "--as takes one of: \(LocalModel.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                wanted = named
            }
            let source = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
            let store = LocalModelStore.standard
            print("checking and copying — the speech model takes a minute…")
            do {
                let receipt = try store.importModel(from: source, as: wanted, allowUnpinned: allowUnpinned)
                let model = LocalModel(rawValue: receipt.model)
                print("✓ imported \(model?.repository ?? receipt.model)")
                if let revision = receipt.revision {
                    print("  every file matches revision \(revision)")
                } else {
                    print("! these files match no revision this version of Meetfacts recognises.")
                    print("  They were imported because you passed --allow-unpinned.")
                }
                print("  installed in \(store.root.path)")
                print()
                print("Next: `meetfacts models check` transcribes a spoken test sentence with the")
                print("network off. Recordings waiting for a transcript are picked up the next time")
                print("Meetfacts starts.")
            } catch {
                FileHandle.standardError.write(Data("✗ not imported: \(error)\n".utf8))
                throw ExitCode(1)
            }
        }
    }

    struct Verify: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Re-hash the installed models and compare them with what was imported.")

        func run() throws {
            let store = LocalModelStore.standard
            var failed = false
            for model in ModelsCommand.wanted() {
                do {
                    let receipt = try store.verify(model)
                    print("✓ \(model.rawValue): \(receipt.files.count) files unchanged since import")
                } catch {
                    failed = true
                    print("✗ \(model.rawValue): \(error)")
                }
            }
            if failed { throw ExitCode(1) }
        }
    }

    struct Check: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Load the installed models and run them over a synthetic clip. Works with the network off.")

        @Option(name: .long, help: "An audio file to use instead of the spoken test sentence.")
        var audio: String?

        static let sentence = "Meetfacts transcribes this sentence on this Mac, without the network."

        func run() throws {
            let clip: URL
            if let audio {
                clip = URL(fileURLWithPath: (audio as NSString).expandingTildeInPath)
            } else {
                clip = try Self.spoken()
            }
            defer { if audio == nil { try? FileManager.default.removeItem(at: clip) } }

            let wanted = ModelsCommand.wanted()
            guard let speech = wanted.first else { return }
            print("model fetches forbidden: \(ModelFetch.isForbidden)")

            let version = ParakeetEngine.version(forConfigured: Config.transcriptionEngine()) ?? .v3
            let text: String
            do {
                text = try runBlocking { () async throws -> String in
                    let engine = ParakeetEngine(version: version)
                    try await engine.prepare()
                    let segments = try await engine.transcribe(clip)
                    await engine.release()
                    return segments.map(\.text).joined(separator: " ")
                }
            } catch {
                FileHandle.standardError.write(Data("✗ \(speech.rawValue): \(error)\n".utf8))
                throw ExitCode(1)
            }
            print("✓ \(speech.rawValue) loaded from disk and transcribed the clip:")
            print("    \(text.isEmpty ? "(no speech recognised)" : text)")

            guard wanted.contains(.diarization) else { return }
            do {
                let speakers = try runBlocking { () async throws -> Int in
                    let result = try await SpeakerDiarizer().diarize(clip)
                    return Set(result.turns.map(\.speakerId)).count
                }
                print("✓ diarization loaded from disk and found \(speakers) speaker(s) in the clip")
            } catch {
                FileHandle.standardError.write(Data("✗ diarization: \(error)\n".utf8))
                throw ExitCode(1)
            }
        }

        /// The test sentence in the macOS system voice — synthetic speech,
        /// so the check never needs a recording of anybody.
        static func spoken() throws -> URL {
            let clip = FileManager.default.temporaryDirectory
                .appendingPathComponent("meetfacts-models-check-\(UUID().uuidString).aiff")
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-o", clip.path, sentence]
            try say.run()
            say.waitUntilExit()
            guard say.terminationStatus == 0, FileManager.default.fileExists(atPath: clip.path) else {
                throw ValidationError("could not synthesise a test clip with /usr/bin/say — pass --audio <file>")
            }
            return clip
        }
    }
}
