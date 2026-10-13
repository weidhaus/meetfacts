import AVFoundation
import Foundation

/// The menu's Sound Check while nothing is recording: the same two recorders
/// a session uses, on the same microphone and system-audio scope, opened
/// with no file so they only measure.
///
/// Opening devices can stall for seconds (see `AppController.startSession`),
/// so it happens on a queue of its own, never on the main thread the menu
/// runs on. The queue is serial, so a stop always lands after the start it
/// follows, and `waitUntilClosed` lets a recording start only once the
/// meter's devices are shut.
final class SoundCheck: @unchecked Sendable {
    struct Opened: Sendable {
        /// The microphone's name, or why it did not open.
        var mic: Result<String, Failure>
        var system: Result<Void, Failure>
    }

    struct Failure: Error {
        let text: String
    }

    private let queue = DispatchQueue(label: "com.meetfacts.Meetfacts.sound-check")
    // Created once and touched only on `queue`, except for their `level`s,
    // which are thread-safe.
    private let mic = MicRecorder()
    private let system = SystemAudioRecorder()

    var micLevel: Float { mic.level.value }
    var systemLevel: Float { system.level.value }

    func start(micUID: String?, scope: SystemAudioRecorder.Scope,
               opened: @escaping @Sendable (Opened) -> Void) {
        queue.async { [self] in
            var result = Opened(mic: .failure(Failure(text: "")), system: .success(()))
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .denied, .restricted:
                // Opening it anyway shows a flat bar, which reads as a dead mic.
                result.mic = .failure(Failure(text: "Microphone not granted"))
            default:
                mic.preferredDeviceUID = micUID
                do {
                    try mic.start(writingTo: nil)
                    result.mic = .success(
                        mic.activeDevice?.name ?? AudioDevices.defaultInput()?.name ?? "system default")
                } catch {
                    result.mic = .failure(Failure(text: "could not open the microphone"))
                }
            }
            // Microphone first, then the tap — the order RecordingSession.start
            // explains, and the stall it avoids is just as real here.
            system.scope = scope
            do {
                try system.start(writingTo: nil)
            } catch {
                result.system = .failure(Failure(text: "could not open system audio"))
            }
            opened(result)
        }
    }

    func stop() {
        queue.async { [self] in
            mic.stop()
            system.stop()
        }
    }

    /// Block until every queued start and stop has run.
    func waitUntilClosed() {
        queue.sync {}
    }
}
