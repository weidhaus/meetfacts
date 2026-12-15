import AVFoundation
import Foundation

/// An audio or video file made into a session of its own: dropped on the
/// menu-bar icon or the window, chosen under File › Import, or opened with
/// Meetfacts from Finder.
///
/// A session, not a text file beside the audio. The interview, lecture or
/// voice memo then gets everything a recorded meeting gets — speakers told
/// apart and remembered, a summary, search, a player that follows the
/// transcript, names fixed once for the whole transcript — and the exports
/// (`TranscriptExport`). The original is read and left where it was.
///
/// The folder is put together outside the recordings folder and moved in
/// whole, with its meta.json: the launch scan adopts any folder there, and one
/// half written would read as a recording killed mid-meeting.
enum MediaImport {
    /// meta.json's record of where the session came from:
    /// `{"file": "Interview.m4a", "at": "<ISO 8601>"}`. Audio cleanup counts
    /// a session's age from `at` (`AudioCleanup.sessionAge`).
    static let metaKey = "imported"

    /// What AVFoundation reads on macOS 26. Ogg and Opus are WhatsApp's and
    /// Telegram's voice notes (`VoiceNoteOggChecks`).
    static let audioExtensions: Set<String> = [
        "aac", "aif", "aifc", "aiff", "caf", "flac", "m4a", "m4b", "mp3", "ogg", "opus", "wav",
    ]
    /// Screen recordings, Zoom and Teams downloads, phone videos.
    static let videoExtensions: Set<String> = ["m4v", "mov", "mp4"]

    static func accepts(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return audioExtensions.contains(ext) || videoExtensions.contains(ext)
    }

    /// `.aac, .aif, … or .mp4`, for saying what would have been taken.
    static var acceptedList: String {
        let all = audioExtensions.union(videoExtensions).sorted().map { ".\($0)" }
        return all.dropLast().joined(separator: ", ") + " or " + (all.last ?? "")
    }

    enum ImportError: Error, CustomStringConvertible {
        case unsupported(String)
        case noAudio
        case decode(String)

        var description: String {
            switch self {
            case .unsupported(let ext):
                return ext.isEmpty
                    ? "a file with no extension can’t be imported"
                    : ".\(ext) files can’t be imported"
            case .noAudio: return "it holds no audio"
            case .decode(let why): return "its audio couldn’t be read (\(why))"
            }
        }
    }

    /// The new session's folder, and what it is called.
    struct Imported: Sendable {
        let dir: URL
        let title: String
    }

    /// Make a session in `root` from `source`. The audio becomes the
    /// session's one track, `system.caf` as AAC, the track that is told
    /// apart by speaker. Throws, and leaves nothing behind, when the file
    /// cannot be read.
    static func makeSession(from source: URL, in root: URL, now: Date = Date()) async throws -> Imported {
        let ext = source.pathExtension.lowercased()
        guard accepts(source) else { throw ImportError.unsupported(ext) }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // On the recordings volume, so the move into place is a rename.
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: root, create: true)
        defer { try? fm.removeItem(at: staging) }
        let work = staging.appendingPathComponent("session", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

        let track = work.appendingPathComponent("system.caf")
        let asset = AVURLAsset(url: source)
        try await extractAudio(from: source, asset: asset, to: track)
        let file = try AVAudioFile(forReading: track)
        guard file.holdsAudio else { throw ImportError.noAudio }
        let seconds = Double(file.length) / file.fileFormat.sampleRate

        let recorded = await recordedAt(source, asset: asset)
        let iso = ISO8601DateFormatter()
        let meta: [String: Any] = [
            "started": iso.string(from: recorded),
            "ended": iso.string(from: recorded.addingTimeInterval(seconds)),
            "duration_seconds": Int(seconds.rounded()),
            "files": ["system": "system.caf"],
            "start_offset_ms": ["system": 0],
            // AAC already: nothing for the queue to compress.
            "compressed": true,
            metaKey: ["file": source.lastPathComponent, "at": iso.string(from: now)],
        ]
        try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
            .write(to: work.appendingPathComponent("meta.json"), options: .atomic)
        let title = Self.title(for: source)
        try Data("\(title)\n".utf8).write(to: SessionStore.nameURL(in: work), options: .atomic)

        let dir = freeFolder(in: root, at: now)
        try fm.moveItem(at: work, to: dir)
        return Imported(dir: dir, title: title)
    }

    /// The file's name, without its extension: what people call the file is
    /// what they will look for.
    static func title(for source: URL) -> String {
        let base = source.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? source.lastPathComponent : base
    }

    /// `yyyy.MM.dd-HHmm` for now, suffixed when taken, as a recording's is
    /// (`RecordingSession`): the folder says when it came into Meetfacts,
    /// meta.json when it was recorded.
    static func freeFolder(in root: URL, at now: Date) -> URL {
        let format = DateFormatter()
        format.dateFormat = "yyyy.MM.dd-HHmm"
        format.locale = Locale(identifier: "en_US_POSIX")
        let base = format.string(from: now)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }

    /// When it was recorded: a date in the file's name (phones and screen
    /// recordings write one), else the creation date the file carries
    /// inside it, else the file's own creation date.
    static func recordedAt(_ source: URL, asset: AVURLAsset) async -> Date {
        if let named = VoiceNotes.timestamp(inName: source.lastPathComponent) { return named.date }
        if let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue) {
            return date
        }
        let values = try? source.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate ?? Date()
    }

    // MARK: - Audio

    /// The track's format: AAC, mono, 48 kHz, as the speech model and the
    /// speaker model read it whatever the source was (5.1 film sound,
    /// 96 kHz studio WAV), at a size like a recorded meeting's.
    static let trackRate = 48_000.0

    /// AVFoundation's reader first: it reads video, every channel layout and
    /// every rate, and mixes down to one channel. What it cannot open (Ogg,
    /// on some systems) goes through `AVAudioFile` as recordings do.
    static func extractAudio(from source: URL, asset: AVURLAsset, to track: URL) async throws {
        do {
            try await decode(asset, to: track)
        } catch let first {
            try? FileManager.default.removeItem(at: track)
            do {
                try Transcode.encode(from: source, to: track)
            } catch {
                try? FileManager.default.removeItem(at: track)
                if case ImportError.noAudio = first { throw first }
                throw ImportError.decode("\(first)")
            }
            logError(Data("import · \(source.lastPathComponent) read as audio file after the reader refused it\n".utf8))
        }
    }

    private static func decode(_ asset: AVURLAsset, to track: URL) async throws {
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first else { throw ImportError.noAudio }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: [audio],
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: trackRate,
                AVNumberOfChannelsKey: 1,
            ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ImportError.decode("no reader for its audio") }
        reader.add(output)
        try write(reader, output, to: track)
    }

    /// Everything `output` gives, into `track`. A function of its own so the
    /// file is closed — its packet table written — when it returns.
    private static func write(_ reader: AVAssetReader, _ output: AVAssetReaderOutput, to track: URL) throws {
        guard reader.startReading() else { throw reader.error ?? ImportError.decode("the reader didn’t start") }
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: trackRate, channels: 1, interleaved: false)
        else { throw ImportError.decode("no 48 kHz mono format") }
        let out = try AVAudioFile(
            forWriting: track,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: trackRate, AVNumberOfChannelsKey: 1],
            commonFormat: .pcmFormatFloat32, interleaved: false)
        var frames = 0
        while let sample = output.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            else { continue }
            buffer.frameLength = AVAudioFrameCount(count)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList)
            guard status == noErr else {
                reader.cancelReading()
                throw ImportError.decode("OSStatus \(status)")
            }
            try out.write(from: buffer)
            frames += count
        }
        if reader.status == .failed { throw reader.error ?? ImportError.decode("the reader failed") }
        guard frames > 0 else { throw ImportError.noAudio }
    }
}
