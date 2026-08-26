import ArgumentParser
import Foundation

/// Hidden debug command: diarize an audio file directly and print per-cluster
/// stats. Used for calibrating the clustering threshold against known
/// recordings without going through a full session.
struct Diarize: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Diarize an audio file and print speaker stats (debug).",
        shouldDisplay: false
    )

    @Argument(help: "Audio file (anything AVAudioFile reads).")
    var path: String

    @Option(name: .long, help: "Clustering distance threshold (default: meeting-calibrated).")
    var threshold: Double?

    @Option(name: .long, help: "Force an exact speaker count.")
    var numSpeakers: Int?

    func run() throws {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let diarizer = SpeakerDiarizer(
            threshold: threshold ?? SpeakerDiarizer.meetingThreshold,
            numSpeakers: numSpeakers)

        final class Box: @unchecked Sendable {
            var outcome: Result<SpeakerDiarizer.Result, Error>?
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.outcome = .success(try await diarizer.diarize(url))
            } catch {
                box.outcome = .failure(error)
            }
            sem.signal()
        }
        sem.wait()

        let result = try box.outcome!.get()
        var seconds: [String: TimeInterval] = [:]
        var turnCount: [String: Int] = [:]
        for turn in result.turns {
            seconds[turn.speakerId, default: 0] += turn.end - turn.start
            turnCount[turn.speakerId, default: 0] += 1
        }
        print("speakers: \(seconds.count)")
        for (id, secs) in seconds.sorted(by: { $0.value > $1.value }) {
            print(String(format: "  %@ · %5.1fs of speech · %d turns", id, secs, turnCount[id] ?? 0))
        }
    }
}