import FluidAudio
import Foundation

/// Cohere Transcribe 2.0 Nano without its models: which engine a configured
/// name runs, who writes the live transcript beside it, and how its word
/// timings become segments. Loading and refusing the models themselves is in
/// `LocalModelChecks` and `ModelFetchChecks`.
enum CohereChecks {
    static func run(_ c: Checks) {
        print("\nCohere 2 Nano")
        engines(c)
        live(c)
        segments(c)
        quietCut(c)
    }

    private static func engines(_ c: Checks) {
        c.expect(["parakeet", "parakeet-v2", "cohere-nano", "omlx", "whisper"].map(LocalModel.speech(forConfigured:)),
                 [.parakeetV3, .parakeetV2, .cohereNano, nil, nil],
                 "each local engine name has its model; oMLX and unknown names have none")
        let store = LocalModelStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("unused"))
        c.expect([LocalModel.parakeetV3, .parakeetV2, .cohereNano].map { "\($0.engine(store: store).name) \($0.engine(store: store).model)" },
                 ["parakeet parakeet-tdt-0.6b-v3-coreml", "parakeet parakeet-tdt-0.6b-v2-coreml",
                  "cohere-nano cohere-transcribe-2.0-nano-coreml/f16"],
                 "each speech model runs in its own engine, recorded as such in the transcript")
    }

    private static func live(_ c: Checks) {
        c.expect(LocalModel.cohereNano.live { $0 == .parakeetV3 }, .parakeetV3,
                 "live: Nano's live transcript comes from Parakeet v3 when it is installed")
        c.expect(LocalModel.cohereNano.live { _ in false }, nil,
                 "live: without Parakeet v3, Nano records with no live transcript")
        c.expect(LocalModel.cohereNano.live { $0 == .parakeetV2 }, nil,
                 "live: Parakeet v2 does not stand in for v3 beside Nano")
        c.expect([LocalModel.parakeetV3, .parakeetV2].map { $0.live { _ in false } }, [.parakeetV3, .parakeetV2],
                 "live: Parakeet writes its own, and says so when it is missing")
    }

    private static func segments(_ c: Checks) {
        let timings = [
            WordTiming(word: "Hallo", startTime: 0, endTime: 0.5),
            WordTiming(word: "zusammen", startTime: 0.75, endTime: 1.5),
            WordTiming(word: "Let's", startTime: 1.75, endTime: 2),
            WordTiming(word: "start", startTime: 2.25, endTime: 2.5),
        ]
        let made = CohereEngine.segments(timings, text: " Hallo zusammen. Let's start", from: 600, to: 1200)
        c.expect(made.map(\.text), ["Hallo zusammen.", "Let's start"],
                 "segments: words are grouped by sentence, with the text's punctuation")
        c.expect(made.map { [$0.start, $0.end] }, [[600, 601.5], [601.75, 602.5]],
                 "segments: a section's words are timed on the track's clock")
        c.expect(made.first?.words.map(\.start), [600, 600.75], "segments: and so is each word")
        c.expect(CohereEngine.segments([], text: " ", from: 0, to: 600), [], "segments: nothing said, nothing kept")

        func words(_ text: String, _ timed: [(String, Double, Double)], from: Double = 0, to: Double = 60) -> [String] {
            CohereEngine.words(timed.map { WordTiming(word: $0.0, startTime: $0.1, endTime: $0.2) },
                               text: text, from: from, to: to).map { "\($0.text) \($0.start)-\($0.end)" }
        }
        c.expect(words("we meet on Monday", [("we", 0, 0.5), ("meet", 0.5, 1), ("Monday", 2, 2.5)]),
                 ["we 0.0-0.5", "meet 0.5-1.0", "on 1.0-2.0", "Monday 2.0-2.5"],
                 "words: an untimed word is kept, between its timed neighbours")
        c.expect(words("one two three four five six", [("one", 0, 1), ("six", 9, 10)]),
                 ["one 0.0-1.0", "two 1.0-3.0", "three 3.0-5.0", "four 5.0-7.0", "five 7.0-9.0", "six 9.0-10.0"],
                 "words: a window left untimed is spread over its gap, in order")
        c.expect(words("So, it works. Okay", [("it", 2, 2.5), ("works.", 2.5, 4)], from: 600, to: 610),
                 ["So, 600.0-602.0", "it 602.0-602.5", "works. 602.5-604.0", "Okay 604.0-610.0"],
                 "words: untimed at the start and end of a section, it reaches to the section's edges")
        c.expect(words("今日は会議です。", [("今日", 0, 0.5), ("会議", 1, 1.5), ("です", 1.5, 2)]),
                 ["今日 0.0-0.5", "は 0.5-1.0", "会議 1.0-1.5", "です。 1.5-2.0"],
                 "words: text without spaces, timed per piece, keeps its untimed pieces and punctuation")
        c.expect(words("then the end", [("the", 1, 2), ("gone", 2, 3)]),
                 ["then 0.0-1.0", "the 1.0-2.0", "end 2.0-60.0"],
                 "words: a timed word is not found inside another, and one not in the text adds nothing")
        c.expect(words(" Ja. ", [], from: 600, to: 900), ["Ja. 600.0-900.0"],
                 "words: a section that came back untimed is kept, over the section")
    }

    private static func quietCut(_ c: Checks) {
        let rate = CohereAsrConfig.sampleRate
        var samples = (0..<(12 * rate)).map { $0.isMultiple(of: 2) ? Float(0.5) : -0.5 }
        // Silent at 1 s, before the search; nearly silent at 7 s, inside it.
        for i in rate..<(rate + rate / 10) { samples[i] = 0 }
        for i in (7 * rate)..<(7 * rate + rate / 10) { samples[i] = 0.01 }
        c.expect(CohereEngine.quietCut(in: samples, search: 10 * rate), 7 * rate + rate / 20,
                 "a section ends in the middle of the quietest 100 ms of its last ten seconds")
        c.expect(CohereEngine.quietCut(in: [0.5, 0.5], search: 10 * rate), 2, "a section too short to search keeps all of it")
    }
}
