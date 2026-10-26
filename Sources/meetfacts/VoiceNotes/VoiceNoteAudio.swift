import AVFoundation
import Foundation

/// Gets a dropped note into a form the speech engine reads.
enum VoiceNoteAudio {
    enum AudioError: Error, CustomStringConvertible {
        case unreadable(String)

        var description: String {
            switch self {
            case .unreadable(let why): return "the audio could not be read (\(why))"
            }
        }
    }

    static func transcribe(_ note: URL, with engine: TranscriptionEngine) async throws
        -> [TranscriptSegment]
    {
        let audio = try readable(note)
        defer {
            if audio != note { try? FileManager.default.removeItem(at: audio) }
        }
        return try await engine.transcribe(audio)
    }

    /// The note itself when the system can open it (.m4a, .mp3, .wav), or a
    /// decoded copy in the temporary folder when it is Ogg Opus, which the
    /// system reads the codec of but not the container.
    static func readable(_ note: URL) throws -> URL {
        let opened: Error?
        do {
            let file = try AVAudioFile(forReading: note)
            if file.length > 0 { return note }
            opened = nil
        } catch {
            opened = error
        }

        let handle = try FileHandle(forReadingFrom: note)
        let magic = try handle.read(upToCount: 4) ?? Data()
        try? handle.close()
        guard OggOpus.isOgg(magic) else {
            throw AudioError.unreadable(opened.map { "\($0.localizedDescription)" } ?? "it is empty")
        }

        let decoded = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-voice-note-\(UUID().uuidString).caf")
        do {
            try OggOpusDecoder.decode(note, to: decoded)
        } catch {
            try? FileManager.default.removeItem(at: decoded)
            throw error
        }
        return decoded
    }
}
