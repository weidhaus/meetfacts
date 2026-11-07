import AVFoundation
import FluidAudio
import Foundation

enum CheckStatus {
    case ok
    case warn(String)
    case fail(String)
}

struct Check {
    let name: String
    let status: CheckStatus
    let remediation: String?
    /// The Settings pane that fixes this, when one does. The menu bar turns
    /// it into a clickable item, so a failing check is recoverable without
    /// the terminal.
    var settingsURL: String?
}

enum DoctorReport {
    static func run(recordingsRoot: URL) -> [Check] {
        [
            checkMicrophone(),
            checkSystemAudio(),
            checkRecordingsRoot(recordingsRoot),
            checkSettings(),
            checkVoiceProfiles(),
            checkTranscription(),
            checkDiarization(),
        ]
    }

    /// A settings file Meetfacts can't read: everything runs on defaults —
    /// recordings land in ~/Recordings, consent asks — and nothing can be
    /// changed until it is mended. It is never written over (`Config.set`).
    static func checkSettings() -> Check {
        guard Config.isUnreadable() else { return Check(name: "settings file", status: .ok, remediation: nil) }
        let file = (Config.path.path as NSString).abbreviatingWithTildeInPath
        let copy = SetAside.kept(Config.path, "broken").last.map { " A copy is kept as \($0.lastPathComponent)." } ?? ""
        return Check(
            name: "settings file",
            status: .fail("Meetfacts can’t read \(file), so it is using its defaults and won’t save any change."),
            remediation: "fix the file, or move it away to start again from the defaults.\(copy)",
            settingsURL: Config.path.deletingLastPathComponent().absoluteString)
    }

    /// Voice profiles that can't be read: nobody is recognised. The next
    /// voice named starts the file again and keeps this one beside it.
    static func checkVoiceProfiles(_ url: URL = SpeakerRegistry.url) -> Check {
        let name = "voice profile file"
        let file = (url.path as NSString).abbreviatingWithTildeInPath
        if SpeakerRegistry.unreadable(url) {
            return Check(
                name: name,
                status: .fail("Meetfacts can’t read the voices it knows, in \(file), so it recognises nobody."),
                remediation: "fix the file, or name a voice again: that keeps this file beside the new one.",
                settingsURL: url.deletingLastPathComponent().absoluteString)
        }
        if let kept = SetAside.kept(url, "corrupt").last {
            return Check(
                name: name, status: .warn("voices that couldn’t be read are kept in \(kept.lastPathComponent)"),
                remediation: "delete it once you no longer need it")
        }
        return Check(name: name, status: .ok, remediation: nil)
    }

    static func checkMicrophone() -> Check {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return Check(name: "microphone", status: .ok, remediation: nil)
        case .notDetermined:
            return Check(
                name: "microphone",
                status: .warn("not yet requested — will prompt on first recording"),
                remediation: "start a recording once; macOS will prompt"
            )
        case .denied, .restricted:
            return Check(
                name: "microphone",
                status: .fail("denied"),
                remediation: "System Settings → Privacy & Security → Microphone → enable for meetfacts (or your terminal)",
                settingsURL:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            )
        @unknown default:
            return Check(name: "microphone", status: .fail("unknown state"), remediation: nil)
        }
    }

    /// There is no public API to query the system-audio-capture TCC state
    /// without side effects, so all we can do is describe the flow.
    static func checkSystemAudio() -> Check {
        Check(
            name: "system audio",
            status: .warn("state unknowable until first use — will prompt on first recording"),
            remediation: "if recordings come out silent: System Settings → Privacy & Security → Screen & System Audio Recording",
            settingsURL:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
    }

    static func checkRecordingsRoot(_ root: URL) -> Check {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return Check(
                name: "recordings folder",
                status: .fail("can't create \(root.path)"),
                remediation: "check permissions on the parent directory"
            )
        }
        guard FileManager.default.isWritableFile(atPath: root.path) else {
            return Check(
                name: "recordings folder",
                status: .fail("\(root.path) is not writable"),
                remediation: "check permissions on the directory"
            )
        }
        return Check(name: "recordings folder", status: .ok, remediation: nil)
    }

    /// Never discover a missing model after an important meeting: report
    /// whether the speech model has been installed. Meetfacts downloads it
    /// only when asked, so "missing" here stays missing until somebody acts.
    static func checkTranscription(store: LocalModelStore = .standard) -> Check {
        guard Config.transcriptionEnabled() else {
            return Check(
                name: "transcription",
                status: .warn("disabled in config"),
                remediation: nil
            )
        }
        let version = ParakeetEngine.version(forConfigured: Config.transcriptionEngine()) ?? .v3
        return modelCheck("transcription", ParakeetEngine.localModel(for: version), in: store)
    }

    /// The same for the speaker-diarization models.
    static func checkDiarization(store: LocalModelStore = .standard) -> Check {
        guard Config.transcriptionEnabled(), Config.diarizationEnabled() else {
            return Check(name: "diarization", status: .warn("disabled in config"), remediation: nil)
        }
        return modelCheck("diarization", .diarization, in: store)
    }

    static func modelCheck(_ name: String, _ model: LocalModel, in store: LocalModelStore) -> Check {
        do {
            try store.ready(model)
            return Check(name: name, status: .ok, remediation: nil)
        } catch LocalModelProblem.notInstalled {
            return Check(
                name: name,
                status: .warn("\(model.title) not installed (\(model.approximateSize))"),
                remediation: "Settings › Models in Meetfacts, or `meetfacts models download`"
            )
        } catch {
            return Check(
                name: name,
                status: .warn("\(model.title) damaged"),
                remediation: "\(error)"
            )
        }
    }


    /// Whose permissions these checks actually describe.
    ///
    /// TCC grants attach to the process that asked. Run from a terminal, these
    /// report the terminal's grants; run under launchd, meetfacts's own. Reporting
    /// "ok" for the wrong identity is how a daemon ends up blocked while
    /// doctor says everything is fine.
    static func identityNote() -> String {
        if let app = Responsible.appName() {
            return "checking permissions for \(app) — the background meetfacts agent has its own, which may differ"
        }
        return "checking permissions for meetfacts itself"
    }

    static func print(_ checks: [Check]) {
        Swift.print(identityNote())
        Swift.print("")
        for c in checks {
            let (mark, label): (String, String) = {
                switch c.status {
                case .ok: return ("✓", "ok")
                case .warn(let msg): return ("!", msg)
                case .fail(let msg): return ("✗", msg)
                }
            }()
            Swift.print("\(mark) \(c.name): \(label)")
            if let r = c.remediation {
                Swift.print("    → \(r)")
            }
        }
    }

    /// True if no checks are in a hard-fail state. Warnings don't block.
    static func allOK(_ checks: [Check]) -> Bool {
        checks.allSatisfy {
            if case .fail = $0.status { return false }
            return true
        }
    }
}
