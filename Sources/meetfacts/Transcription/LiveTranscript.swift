import AVFoundation
import Foundation
import Observation

/// Which side of the call a live line came from: the microphone is "me", the
/// call is "them", as in the finished transcript.
enum LiveTrack: String, CaseIterable, Sendable {
    case me, them

    var label: String { self == .me ? "Me" : "Them" }
}

/// The newest stretch of one track at 16 kHz mono, fed from the recorder's
/// own audio callback (`MicRecorder.tail`, `SystemAudioRecorder.tail`) and
/// read by the live transcriber. Only the end of the track is kept: the
/// recording itself goes to its file as before.
final class LiveAudioTail: @unchecked Sendable {
    static let rate = 16_000
    nonisolated(unsafe) private static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false)

    private let lock = NSLock()
    private let capacity: Int
    private var samples: [Float] = []
    /// Every sample ever appended, so a reader can tell new audio from old.
    private var total = 0
    /// Touched only from the track's one callback at a time (`push`).
    private var converter: AVAudioConverter?

    init(seconds: Int = 30) { capacity = seconds * Self.rate }

    /// A tapped buffer, in whatever format the device gave: resampled to
    /// 16 kHz mono. A buffer that will not convert is skipped; the recording
    /// never depends on this.
    func push(_ buffer: AVAudioPCMBuffer) {
        guard let target = Self.format else { return }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter, let out = try? MicRecorder.convert(buffer, with: converter),
            let data = out.floatChannelData?[0]
        else { return }
        append(Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength))))
    }

    func append(_ new: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        samples.append(contentsOf: new)
        total += new.count
        // Trimmed in one go once it is twice as long as kept, not per buffer.
        if samples.count > 2 * capacity { samples.removeFirst(samples.count - capacity) }
    }

    /// The newest `count` samples (fewer at the start), and how many samples
    /// the track holds up to their end.
    func latest(_ count: Int) -> (samples: [Float], end: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (Array(samples.suffix(count)), total)
    }
}

/// One side's live words: those that will not change any more, and the
/// guess at the newest few seconds, which may. Times are seconds into the
/// track. Pure, so the stitching is checked without a model (selftest).
///
/// These two calls are the whole interface a transcriber needs. Re-reading
/// a window (`WindowedLiveTranscriber`) goes through `take`; a streaming
/// model that says itself which words are final would call `commit` and
/// `hypothesize` directly.
struct LiveStitcher: Equatable {
    /// A word is final once it ends this far before the newest audio: it has
    /// then been heard with that much after it, which is what settles it.
    static let settle: TimeInterval = 4

    private(set) var committed: [TranscriptSegment] = []
    private(set) var hypothesis: [TranscriptSegment] = []

    /// Where the final words end. A word re-read in a later pass lands within
    /// a frame or two of where it was; one whose middle is before this was
    /// already said.
    private var committedUntil: TimeInterval { committed.last?.end ?? 0 }

    mutating func commit(_ words: [TranscriptSegment]) {
        committed += words.filter { ($0.start + $0.end) / 2 > committedUntil }
        hypothesis = hypothesis.filter { ($0.start + $0.end) / 2 > committedUntil }
    }

    mutating func hypothesize(_ words: [TranscriptSegment]) {
        hypothesis = words.filter { ($0.start + $0.end) / 2 > committedUntil }
    }

    /// One pass over the window `windowStart...windowEnd`, its words timed
    /// from the window's start: what has settled is final, the rest a guess.
    mutating func take(_ words: [TranscriptSegment], windowStart: TimeInterval, windowEnd: TimeInterval) {
        let placed = words.map {
            TranscriptSegment(start: $0.start + windowStart, end: $0.end + windowStart, text: $0.text)
        }
        let cut = windowEnd - Self.settle
        commit(placed.filter { $0.end <= cut })
        hypothesize(placed.filter { $0.end > cut })
    }

    /// Nobody is talking on this side any more: the guess is as good as it
    /// gets, and the window would move past it before anyone spoke again.
    mutating func settleAll() {
        commit(hypothesis)
    }
}

/// One person's run of words in the live panel.
struct LiveTurn: Identifiable, Equatable {
    let id: Int
    let track: LiveTrack
    let start: TimeInterval
    var text: String
    /// The words that may still change, shown after `text`.
    var pending: String
}

/// The live transcript of the recording running now, as the session's page
/// shows it. A draft: after Stop the recording is transcribed in full, with
/// speakers, exactly as without it.
@MainActor @Observable
final class LiveTranscript {
    static let shared = LiveTranscript()

    enum State: Equatable {
        case off
        /// The speech model is loading.
        case starting
        case live
        /// Why there is none, in a sentence.
        case unavailable(String)
    }

    private(set) var dir: URL?
    private(set) var state: State = .off
    private(set) var turns: [LiveTurn] = []
    private var sides: [LiveTrack: LiveStitcher] = [:]

    func begin(_ dir: URL) {
        self.dir = dir.standardizedFileURL
        state = .starting
        sides = [:]
        turns = []
    }

    func end() {
        dir = nil
        state = .off
        sides = [:]
        turns = []
    }

    func shows(_ dir: URL) -> Bool { self.dir == dir.standardizedFileURL && state != .off }

    func ready() { if state == .starting { state = .live } }

    func unavailable(_ why: String) { if state != .off { state = .unavailable(why) } }

    func take(_ track: LiveTrack, _ words: [TranscriptSegment], windowStart: TimeInterval, windowEnd: TimeInterval) {
        guard state != .off else { return }
        sides[track, default: LiveStitcher()].take(words, windowStart: windowStart, windowEnd: windowEnd)
        turns = Self.turns(sides)
    }

    func settle(_ track: LiveTrack) {
        guard state != .off, let side = sides[track], !side.hypothesis.isEmpty else { return }
        sides[track]?.settleAll()
        turns = Self.turns(sides)
    }

    /// A new turn when the other side speaks, or after this long a silence.
    nonisolated static let turnGap: TimeInterval = 2

    /// Both sides' words in the order they were said, run together into
    /// turns. Pure.
    nonisolated static func turns(_ sides: [LiveTrack: LiveStitcher]) -> [LiveTurn] {
        var words: [(track: LiveTrack, word: TranscriptSegment, pending: Bool)] = []
        for (track, side) in sides {
            words += side.committed.map { (track, $0, false) }
            words += side.hypothesis.map { (track, $0, true) }
        }
        // Stable for equal starts: the sides are read in their own order.
        words.sort { ($0.word.start, $0.track == .me ? 0 : 1) < ($1.word.start, $1.track == .me ? 0 : 1) }
        var out: [LiveTurn] = []
        var lastEnd: TimeInterval = 0
        for (track, word, pending) in words {
            if let last = out.last, last.track == track, word.start - lastEnd < turnGap {
                if pending {
                    out[out.count - 1].pending += (last.pending.isEmpty ? "" : " ") + word.text
                } else {
                    // A side's final words all come before its guesses.
                    out[out.count - 1].text += (last.text.isEmpty ? "" : " ") + word.text
                }
            } else {
                out.append(LiveTurn(
                    id: out.count, track: track, start: word.start,
                    text: pending ? "" : word.text, pending: pending ? word.text : ""))
            }
            lastEnd = word.end
        }
        return out
    }

    /// Whether this recording gets a live transcript: switched on, the
    /// recording is transcribed on this Mac, and a model can write it
    /// (`LocalModel.live`). A speech server (oMLX) would be sent the newest
    /// seconds of the call every second; that is not done.
    nonisolated static func wanted() -> Bool {
        Config.liveTranscriptEnabled() && Config.transcriptionEnabled() && model() != nil
    }

    /// The Parakeet model that writes it, for the configured engine.
    nonisolated static func model() -> LocalModel? {
        LocalModel.speech(forConfigured: Config.transcriptionEngine())?
            .live { (try? LocalModelStore.standard.ready($0)) != nil }
    }
}

/// What turns a recording's audio into the live transcript while it records.
///
/// Today: `WindowedLiveTranscriber`, which re-reads the newest seconds of
/// each track with the same on-device model as the final transcript.
///
/// The seam for a streaming model (FluidAudio 0.18.8 ships
/// `StreamingNemotronMultilingualAsrManager`, 25 European languages, and
/// streaming `SortformerDiarizer`, up to 4 speakers; their models are not
/// downloaded by Meetfacts): a second implementation that feeds each tail's
/// new samples to `process(samples:)` as they come and hands its final and
/// partial words to `LiveStitcher.commit`/`hypothesize` through
/// `LiveTranscript`. Nothing else here changes.
@MainActor
protocol LiveTranscriber: AnyObject {
    func start(tails: [LiveTrack: LiveAudioTail], into live: LiveTranscript)
    /// Cancels any pass in flight, so the final transcription never waits
    /// behind one, and lets the model go.
    func stop()
}

/// Option A: about once a second, transcribe each track's newest
/// `window` again with Parakeet, the model that writes the final
/// transcript, at utility priority, and never over silence (as HoldFn's
/// `StreamingPreview`). Each pass refines what the last one guessed.
///
/// A model of its own, loaded when the recording starts and let go when it
/// stops: the transcription queue loads and frees its own after the
/// recording, and they never wait on each other.
@MainActor
final class WindowedLiveTranscriber: LiveTranscriber {
    /// Twelve seconds, as HoldFn: long enough that each word is heard with
    /// context on both sides before `LiveStitcher.settle` makes it final.
    nonisolated static let window = 12 * LiveAudioTail.rate
    private var task: Task<Void, Never>?

    /// Between rounds: 0.6 s, twice as long after each failed round, up to
    /// ten seconds. Pure.
    nonisolated static func pause(afterFailures failures: Int) -> Duration {
        .milliseconds(min(600 << min(failures, 5), 10_000))
    }

    /// Whether `samples` hold anyone talking, by the level the recorder's
    /// own meter calls sound (`AudioLevel.soundFloor`). Pure.
    nonisolated static func heard(_ samples: ArraySlice<Float>) -> Bool {
        guard !samples.isEmpty else { return false }
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        return power.squareRoot() >= AudioLevel.soundFloor
    }

    func start(tails: [LiveTrack: LiveAudioTail], into live: LiveTranscript) {
        stop()
        let version = ParakeetEngine.version(for: LiveTranscript.model() ?? .parakeetV3)
        task = Task.detached(priority: .utility) {
            let engine = ParakeetEngine(version: version)
            do {
                try await engine.prepare()
            } catch {
                logError(Data("live transcript unavailable: \(error)\n".utf8))
                await live.unavailable(
                    "The live transcript needs the speech model, in Settings › Models. "
                        + "The recording is transcribed after you stop, as always.")
                return
            }
            await live.ready()
            await Self.loop(engine, tails: tails, live: live)
            await engine.release()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private nonisolated static func loop(
        _ engine: ParakeetEngine, tails: [LiveTrack: LiveAudioTail], live: LiveTranscript
    ) async {
        let minTake = LiveAudioTail.rate      // a second before the first pass
        let minNew = LiveAudioTail.rate / 2   // half a second new between passes
        var read: [LiveTrack: Int] = [:]
        var idle: [LiveTrack: Int] = [:]
        var failures = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: pause(afterFailures: failures))
            for track in LiveTrack.allCases {
                guard !Task.isCancelled, let tail = tails[track] else { continue }
                let (samples, end) = tail.latest(window)
                let last = read[track] ?? 0
                guard end >= minTake, end - last >= minNew else {
                    // A paused recording, or a track that stopped: settle
                    // after a couple of rounds with nothing new.
                    idle[track, default: 0] += 1
                    if idle[track] == 3 { await live.settle(track) }
                    continue
                }
                idle[track] = 0
                read[track] = end
                guard heard(samples.suffix(end - last)) else {
                    await live.settle(track)
                    continue
                }
                do {
                    let words = try await engine.words(in: samples)
                    failures = 0
                    let rate = Double(LiveAudioTail.rate)
                    await live.take(
                        track, words, windowStart: Double(end - samples.count) / rate, windowEnd: Double(end) / rate)
                } catch is CancellationError {
                    return
                } catch {
                    failures += 1
                    logError(Data("live transcript pass failed: \(error)\n".utf8))
                }
            }
        }
    }
}
