import ArgumentParser
import Foundation

/// `meetfacts models` — Settings › Models, in Terminal. `download` fetches a
/// model's pinned revision when asked to, `import` copies a folder the
/// person downloaded themselves, and the rest report on, re-check or
/// exercise the copy. Nothing downloads unless `download` is run.
struct ModelsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "models",
        abstract: "Install and check the speech and speaker models. Nothing downloads unless you ask.",
        subcommands: [Status.self, Guide.self, Download.self, Import.self, Verify.self, Check.self],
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
            print("Settings › Models in Meetfacts, or `meetfacts models guide`, to install them.")
        }
    }

    struct Guide: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the steps for downloading and importing the models yourself.")

        func run() throws {
            print(LocalModelGuide.text)
        }
    }

    struct Download: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Download a model's pinned revision from Hugging Face, check it and install it.")

        @Argument(help: "parakeet-v3, parakeet-v2 or diarization. The models the config uses when omitted.")
        var model: String?

        func run() throws {
            var models = ModelsCommand.wanted()
            if let model {
                guard let named = LocalModel(rawValue: model) else {
                    throw ValidationError(
                        "takes one of: \(LocalModel.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                models = [named]
            }
            let store = LocalModelStore.standard
            for model in models {
                if LocalModelDownload().reuse(model, into: store) != nil {
                    print("✓ installed \(model.rawValue) from the copy already on this Mac "
                        + "(\(LocalModelDownload.fluidAudio.path)): every file matches the pinned revision, nothing downloaded")
                    continue
                }
                let size = ByteCountFormatter.string(
                    fromByteCount: LocalModelDownload.size(of: model), countStyle: .file)
                print("downloading \(model.repository) at \(model.pin.revision.prefix(12)) (\(size))…")
                do {
                    _ = try runBlocking { try await LocalModelDownload(nearby: nil).install(model, into: store) }
                    print("✓ installed \(model.rawValue): every file matches the pinned revision")
                } catch {
                    FileHandle.standardError.write(Data("✗ \(model.rawValue): \(error)\n".utf8))
                    throw ExitCode(1)
                }
            }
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

            print("model fetches forbidden: \(ModelFetch.isForbidden)")
            do {
                for line in try runBlocking({ try await Self.exercise(clip) }) {
                    print(line)
                }
            } catch {
                FileHandle.standardError.write(Data("✗ \(error)\n".utf8))
                throw ExitCode(1)
            }
        }

        /// Load the models the config uses and run them over `clip`: one
        /// line per model saying what it did, or the first failure, thrown.
        /// Settings › Models runs the same thing.
        static func exercise(_ clip: URL) async throws -> [String] {
            let wanted = ModelsCommand.wanted()
            let version = ParakeetEngine.version(forConfigured: Config.transcriptionEngine()) ?? .v3
            let engine = ParakeetEngine(version: version)
            try await engine.prepare()
            let segments = try await engine.transcribe(clip)
            await engine.release()
            let text = segments.map(\.text).joined(separator: " ")
            var lines = [
                "✓ \(ParakeetEngine.localModel(for: version).rawValue) loaded from disk and transcribed the clip:",
                "    \(text.isEmpty ? "(no speech recognised)" : text)",
            ]
            guard wanted.contains(.diarization) else { return lines }
            let result = try await SpeakerDiarizer().diarize(clip)
            lines.append(
                "✓ diarization loaded from disk and found \(Set(result.turns.map(\.speakerId)).count) speaker(s) in the clip")
            return lines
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
