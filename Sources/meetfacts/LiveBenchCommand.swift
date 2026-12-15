import AVFoundation
import ArgumentParser
import Foundation

/// Hidden debug command: play an audio file into the live transcript in real
/// time, on both sides at once as in a call, and say what it cost. Used to
/// measure and tune `WindowedLiveTranscriber` with the installed model.
struct LiveBench: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "live-bench",
        abstract: "Run the live transcript over an audio file and print its CPU and memory (debug).",
        shouldDisplay: false
    )

    @Argument(help: "Audio file (anything AVAudioFile reads).")
    var path: String

    @Option(name: .long, help: "Seconds to run, at most the file's length.")
    var seconds: Double = 60

    func run() throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        let format = file.processingFormat
        let tails: [LiveTrack: LiveAudioTail] = [.me: LiveAudioTail(), .them: LiveAudioTail()]
        let length = min(seconds, Double(file.length) / format.sampleRate)
        let chunk = AVAudioFrameCount(format.sampleRate / 10)

        let before = Self.usage()
        let began = Date()
        let turns: [LiveTurn] = MainActor.assumeIsolated {
            let live = LiveTranscript()
            live.begin(URL(fileURLWithPath: "/tmp/live-bench"))
            let transcriber = WindowedLiveTranscriber()
            transcriber.start(tails: tails, into: live)
            // Real time: a tenth of a second of the file every tenth of a
            // second, from the main run loop, which also runs the main actor.
            var fed = 0.0
            while Date().timeIntervalSince(began) < length {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                while fed < Date().timeIntervalSince(began), fed < length,
                    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                    (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0 {
                    tails.values.forEach { $0.push(buffer) }
                    fed += 0.1
                }
            }
            transcriber.stop()
            if case .unavailable(let why) = live.state { print("unavailable: \(why)") }
            return live.turns
        }
        let after = Self.usage()
        let wall = Date().timeIntervalSince(began)
        let cpu = after.cpu - before.cpu
        for turn in turns { print("\(turn.track.label): \(turn.text) \(turn.pending)") }
        print(String(
            format: "ran %.0f s · CPU %.1f s (%.0f%% of one core) · max RSS %.0f MB",
            wall, cpu, 100 * cpu / wall, after.maxRSS / 1_048_576))
    }

    private static func usage() -> (cpu: Double, maxRSS: Double) {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return (s(u.ru_utime) + s(u.ru_stime), Double(u.ru_maxrss))
    }
}
