import AVFoundation
import Foundation

/// Compress a finished track from LPCM to AAC, in place.
///
/// Recording writes LPCM because it is the only format that survives the
/// process dying mid-meeting — AAC in CAF keeps its packet table in a chunk
/// written on close, and without it the audio is unreadable. LPCM costs about
/// 50x the disk, so once a session has stopped cleanly and its meta.json is
/// safely on disk, the tracks are compressed and the originals removed.
///
/// Best-effort by design: a failure here leaves the LPCM in place, which is
/// larger but perfectly usable. Losing the recording to a failed compression
/// would defeat the point of recording durably in the first place.
enum Transcode {
    enum TranscodeError: Error { case empty, bufferAllocationFailed, unreadableResult(String) }

    /// Rewrite `url` as AAC. Returns false and leaves the original untouched
    /// if anything goes wrong.
    @discardableResult
    static func toAAC(_ url: URL) -> Bool {
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).aac.tmp")

        do {
            // `encode` owns both file handles and closes them by returning:
            // AVAudioFile finalises on dealloc, and the AAC packet table must
            // be on disk *before* the file is moved into place. Doing the swap
            // while the writer is still open would reproduce exactly the bug
            // this whole change exists to fix.
            try encode(from: url, to: temp)
            // AVAudioFile writes the AAC packet table as it closes and says
            // nothing when that write fails: on a disk filling up, `encode`
            // returned normally and left a file nothing can read — a
            // 10-minute track with 2.5 MB free. So the copy is read back
            // before it may take the place of the only one.
            try verify(temp, against: url)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            return true
        } catch {
            try? FileManager.default.removeItem(at: temp)
            FileHandle.standardError.write(Data(
                "  compression failed for \(url.lastPathComponent): \(error) — keeping LPCM\n"
                    .utf8))
            return false
        }
    }

    /// Throws unless `encoded` opens as AAC at the source's rate, is as
    /// long as the source to within 2048 frames (the encoder's priming and
    /// padding), and its last frames decode — where a short write shows.
    static func verify(_ encoded: URL, against source: URL) throws {
        let original = try AVAudioFile(forReading: source)
        let file = try AVAudioFile(forReading: encoded)
        guard file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC, file.holdsAudio,
            file.fileFormat.sampleRate == original.fileFormat.sampleRate,
            abs(file.length - original.length) <= 2048
        else {
            throw TranscodeError.unreadableResult(
                "\(file.length) frames at \(file.fileFormat.sampleRate) Hz for \(original.length) "
                    + "at \(original.fileFormat.sampleRate) Hz")
        }
        let tail = AVAudioFrameCount(min(file.length, 4096))
        file.framePosition = file.length - AVAudioFramePosition(tail)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: tail)
        else { throw TranscodeError.bufferAllocationFailed }
        try file.read(into: buffer)
        guard buffer.frameLength > 0 else { throw TranscodeError.unreadableResult("its end does not decode") }
    }

    /// Internal so the selftest can show `verify` catching what this lets through.
    static func encode(from url: URL, to temp: URL) throws {
        let source = try AVAudioFile(forReading: url)
        guard source.holdsAudio else { throw TranscodeError.empty }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: source.fileFormat.sampleRate,
            AVNumberOfChannelsKey: source.fileFormat.channelCount,
        ]
        let out = try AVAudioFile(
            forWriting: temp, settings: settings,
            commonFormat: source.processingFormat.commonFormat,
            interleaved: source.processingFormat.isInterleaved)

        let chunk: AVAudioFrameCount = 16384
        while source.framePosition < source.length {
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: source.processingFormat, frameCapacity: chunk)
            else { throw TranscodeError.bufferAllocationFailed }
            try source.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try out.write(from: buffer)
        }
    }
}

extension AVAudioFile {
    /// Frames, at a sample rate audio is recorded at. A header that says
    /// 0 Hz, NaN or 1e-12 Hz opens without complaint, and every length in
    /// seconds, resampling ratio or frame count worked out from it is then
    /// infinite, NaN or past `Int.max` — which traps the moment it becomes
    /// an `Int`. 1 kHz to 768 kHz covers every rate anything records at.
    var holdsAudio: Bool {
        length > 0 && (1_000...768_000).contains(processingFormat.sampleRate)
    }
}
