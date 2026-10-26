import AVFoundation
import Foundation

/// The system's Opus decoder on the fixture tones in VoiceNoteChecks: the
/// part of the voice-note path that only a Mac can check.
enum VoiceNoteDecodeChecks {
    static func decode(_ c: Checks) throws {
        print("\nOgg Opus decoding")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-opus-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        for (name, fixture) in [("20 ms", VoiceNoteChecks.tone20ms), ("60 ms", VoiceNoteChecks.tone60ms)] {
            let source = dir.appendingPathComponent("tone \(name).opus")
            try fixture.write(to: source)

            let decoded = dir.appendingPathComponent("tone \(name).caf")
            let written: Int
            do {
                written = try OggOpusDecoder.decode(source, to: decoded)
            } catch {
                c.expect("\(error)", "decoded", "\(name) packets decode")
                continue
            }
            c.expect(written, 48_000, "\(name): one second of audio, pre-skip trimmed")

            let file = try AVAudioFile(forReading: decoded)
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
            else { continue }
            try file.read(into: buffer)
            let samples = UnsafeBufferPointer(
                start: buffer.floatChannelData?[0], count: Int(buffer.frameLength))

            // The middle half second, clear of the encoder's ramp-in.
            let middle = samples[12_000..<36_000]
            let rms = (middle.reduce(0) { $0 + Double($1 * $1) } / Double(middle.count)).squareRoot()
            c.expect(rms > 0.03, true, "\(name): decodes to sound, not silence (rms \(String(format: "%.3f", rms)))")
            var crossings = 0
            for (a, b) in zip(middle, middle.dropFirst()) where (a < 0) != (b < 0) {
                crossings += 1
            }
            // 440 Hz crosses zero 880 times a second: 440 in half a second.
            c.expect(abs(crossings - 440) <= 20, true, "\(name): and it is the 440 Hz tone (\(crossings) zero crossings)")
        }

        // What the inbox does with a dropped .opus: open it directly if the
        // system ever learns Ogg, decode it otherwise. Either is fine; which
        // one ran is printed so a change of behaviour is noticed.
        let note = dir.appendingPathComponent("WhatsApp Audio 2026-10-26 at 13.16.42.opus")
        try VoiceNoteChecks.tone20ms.write(to: note)
        let readable = try VoiceNoteAudio.readable(note)
        print("  (.opus read \(readable == note ? "directly by the system" : "through OggOpusDecoder"))")
        c.expect(
            (try? AVAudioFile(forReading: readable).length).map { $0 > 0 }, true,
            "a dropped .opus becomes audio the engine can open")
        if readable != note { try? fm.removeItem(at: readable) }
    }
}
