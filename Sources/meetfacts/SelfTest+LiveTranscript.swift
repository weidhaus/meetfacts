import AppKit
import SwiftUI

/// The live transcript without a model: which words become final, how the
/// two sides read as turns, and the transcriber's pacing.
enum LiveTranscriptChecks {
    static func run(_ c: Checks) throws {
        print("\nLive transcript")
        stitching(c)
        turns(c)
        pacing(c)
        tail(c)
        try render(c)
    }

    /// The panel drawn offscreen in both appearances, as it fills during a
    /// call. With MEETFACTS_PREVIEW_DIR set, written there as PNGs.
    private static func render(_ c: Checks) throws {
        let previews = ProcessInfo.processInfo.environment["MEETFACTS_PREVIEW_DIR"].map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let previews { try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true) }
        let shots: [(String, Data?)] = MainActor.assumeIsolated {
            let empty = LiveTranscript(), call = LiveTranscript()
            empty.begin(URL(fileURLWithPath: "/tmp/a"))
            call.begin(URL(fileURLWithPath: "/tmp/b"))
            call.ready()
            let said: [(LiveTrack, TimeInterval, String)] = [
                (.them, 0.4, "Thanks for making the time. Did you get a chance to look at the proposal we sent on Friday?"),
                (.me, 6.2, "I did, yes. The scope looks right to me, but I'd like to move the pilot to March."),
                (.them, 12.0, "March works. Should we keep the same three sites or start with just one?"),
                (.me, 17.5, "Let's start with Hamburg only, and add the other two once"),
            ]
            for (track, start, text) in said {
                let words = text.split(separator: " ").enumerated().map { i, word in
                    TranscriptSegment(start: Double(i) * 0.3, end: Double(i) * 0.3 + 0.25, text: String(word))
                }
                // The newest turn still half a guess, as a moment after it was said.
                call.take(track, words, windowStart: start, windowEnd: start + (start > 17 ? 6 : 60))
            }
            var out: [(String, Data?)] = []
            for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                out.append(("live-\(look)", shot(call, appearance)))
                out.append(("live-starting-\(look)", shot(empty, appearance)))
            }
            return out
        }
        for (name, png) in shots { c.expect(png != nil, true, "\(name): draws") }
        guard let previews else { return }
        for (name, png) in shots { try png?.write(to: previews.appendingPathComponent("\(name).png")) }
        print("  (written to \(previews.path))")
    }

    @MainActor
    private static func shot(_ live: LiveTranscript, _ appearance: NSAppearance.Name) -> Data? {
        let host = NSHostingView(rootView: LiveTranscriptView(live: live).background(Studio.canvas))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 460)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    private static func w(_ start: TimeInterval, _ end: TimeInterval, _ text: String) -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: text)
    }

    private static func stitching(_ c: Checks) {
        var side = LiveStitcher()
        // Window 0–6 s: everything ending by 2 s is final, the rest a guess.
        side.take([w(0.5, 1.0, "hello"), w(1.2, 1.8, "there"), w(3, 3.5, "how")], windowStart: 0, windowEnd: 6)
        c.expect(side.committed.map(\.text), ["hello", "there"], "live: words heard long enough are final")
        c.expect(side.hypothesis.map(\.text), ["how"], "live: the newest words are a guess")

        // Next pass over 1–7 s re-reads "there" a frame later and corrects the guess.
        side.take([w(0.25, 0.85, "there"), w(1.0, 1.5, "now"), w(2.6, 3.0, "are")], windowStart: 1, windowEnd: 7)
        c.expect(side.committed.map(\.text), ["hello", "there", "now"], "live: a word read again is not said twice")
        c.expect(side.hypothesis.map(\.text), ["are"], "live: the corrected guess replaces the old one")
        c.expect(side.committed.last?.start, 2.0, "live: words are timed into the track, not the window")

        side.settleAll()
        c.expect([side.committed.map(\.text).last, side.hypothesis.first?.text], ["are", nil],
            "live: silence makes the guess final")
    }

    private static func turns(_ c: Checks) {
        var me = LiveStitcher(), them = LiveStitcher()
        me.commit([w(0, 0.5, "Hi"), w(0.6, 1, "Anna.")])
        them.commit([w(1.5, 2, "Hello!")])
        me.commit([w(2.5, 3, "So,")])
        me.hypothesize([w(3.1, 3.5, "the")])
        me.commit([])
        let shown = LiveTranscript.turns([.me: me, .them: them])
        c.expect(shown.map { "\($0.track.label): \($0.text)|\($0.pending)" },
            ["Me: Hi Anna.|", "Them: Hello!|", "Me: So,|the"], "live: the sides alternate in the order said")

        var long = LiveStitcher()
        long.commit([w(0, 1, "one"), w(4, 5, "two")])
        c.expect(LiveTranscript.turns([.me: long]).count, 2, "live: a long silence starts a new turn")
        c.expect(LiveTranscript.turns([:]).isEmpty, true, "live: nothing said, no turns")
    }

    private static func pacing(_ c: Checks) {
        c.expect([0, 1, 4, 9].map { WindowedLiveTranscriber.pause(afterFailures: $0) },
            [.milliseconds(600), .milliseconds(1200), .milliseconds(9600), .milliseconds(10_000)],
            "live: failures back off to ten seconds")
        c.expect(WindowedLiveTranscriber.heard(ArraySlice(repeating: Float(0.0001), count: 8000)), false,
            "live: room hiss is not talk")
        c.expect(WindowedLiveTranscriber.heard(ArraySlice(repeating: Float(0.05), count: 8000)), true,
            "live: talk is heard")
    }

    private static func tail(_ c: Checks) {
        let tail = LiveAudioTail(seconds: 1)
        for _ in 0..<5 { tail.append([Float](repeating: 0.1, count: 10_000)) }
        let (samples, end) = tail.latest(WindowedLiveTranscriber.window)
        c.expect([samples.count <= 2 * LiveAudioTail.rate, end == 50_000], [true, true],
            "live: the tail keeps only the newest audio, and counts all of it")
        c.expect(tail.latest(100).samples.count, 100, "live: a pass gets the newest window")
    }
}
