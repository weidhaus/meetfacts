import AVFoundation
import Foundation

enum VoiceNoteOggChecks {
    /// Nothing in Meetfacts reads Ogg: AVAudioFile does, since some macOS
    /// release (first seen on 26.7.1; which release added it is not known).
    /// A Mac that cannot is told here, rather than by every .opus note
    /// landing in Done/failed.
    static func systemReadsOgg(_ c: Checks) throws {
        print("\nOgg Opus, read by the system")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-ogg-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        for ext in ["opus", "ogg"] {
            let note = dir.appendingPathComponent("WhatsApp Audio 2026-10-26 at 13.16.42.\(ext)")
            try VoiceNoteChecks.tone.write(to: note)
            guard
                let file = try? AVAudioFile(forReading: note),
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                (try? file.read(into: buffer)) != nil,
                let channel = buffer.floatChannelData?[0]
            else {
                c.expect("unreadable", "readable", ".\(ext): AVAudioFile opens Ogg Opus")
                continue
            }
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            c.expect(abs(seconds - 1) < 0.05, true, ".\(ext): one second of audio (\(String(format: "%.3f", seconds)) s)")
            // 440 Hz crosses zero 880 times a second; count the middle half.
            let rate = Int(file.processingFormat.sampleRate)
            guard Int(buffer.frameLength) >= rate * 3 / 4 else { continue }
            let middle = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))[rate / 4..<rate * 3 / 4]
            var crossings = 0
            for (a, b) in zip(middle, middle.dropFirst()) where (a < 0) != (b < 0) {
                crossings += 1
            }
            c.expect(abs(crossings - 440) <= 20, true, ".\(ext): decodes to the 440 Hz tone (\(crossings) zero crossings)")
        }
    }
}
