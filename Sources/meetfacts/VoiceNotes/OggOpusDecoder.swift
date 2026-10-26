import AVFoundation
import Foundation

/// Decodes an Ogg Opus voice note to 48 kHz LPCM that the speech engine can
/// read, using the system's Opus decoder on packets `OggOpus` pulled out of
/// the container. No libopus, no ffmpeg: the binary stays one file.
enum OggOpusDecoder {
    enum DecodeError: Error, CustomStringConvertible {
        case formatUnavailable
        case converterUnavailable
        case decodeFailed(String)
        case empty

        var description: String {
            switch self {
            case .formatUnavailable: return "this Mac has no Opus audio format"
            case .converterUnavailable: return "this Mac has no Opus decoder"
            case .decodeFailed(let why): return "Opus decoding failed: \(why)"
            case .empty: return "the Opus audio decoded to nothing"
            }
        }
    }

    /// Decode `source` (Ogg Opus) into an LPCM CAF at `destination`.
    /// Returns the number of frames written.
    @discardableResult
    static func decode(_ source: URL, to destination: URL) throws -> Int {
        try decode(OggOpus.parse(Data(contentsOf: source)), to: destination)
    }

    @discardableResult
    static func decode(_ stream: OggOpus.Stream, to destination: URL) throws -> Int {
        let channels = AVAudioChannelCount(stream.channels)
        let usualFrames = stream.packets.lazy.compactMap(OggOpus.samplesPerPacket).first ?? 960
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(usualFrames), mBytesPerFrame: 0,
            mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        guard
            let opus = AVAudioFormat(streamDescription: &description),
            let pcm = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels,
                interleaved: false)
        else { throw DecodeError.formatUnavailable }
        guard let converter = AVAudioConverter(from: opus, to: pcm) else {
            throw DecodeError.converterUnavailable
        }
        // The Ogg header's pre-skip is the authority on where the audio
        // starts; trimming it here means the converter must not trim too.
        converter.primeMethod = .none

        let feed = PacketFeed(packets: stream.packets, format: opus, usualFrames: usualFrames)
        let file = try AVAudioFile(
            forWriting: destination, settings: pcm.settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)

        var toSkip = stream.preSkip
        var toKeep = stream.playableFrames ?? Int.max
        var written = 0
        while toKeep > 0 {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 11_520) else {
                throw DecodeError.decodeFailed("no buffer")
            }
            var failure: NSError?
            let status = converter.convert(to: buffer, error: &failure) { count, status in
                feed.next(count, status)
            }
            if status == .error {
                throw DecodeError.decodeFailed(failure?.localizedDescription ?? "unknown error")
            }
            let decoded = Int(buffer.frameLength)
            let start = min(toSkip, decoded)
            toSkip -= start
            let count = min(decoded - start, toKeep)
            if count > 0, let kept = slice(buffer, from: start, count: count) {
                try file.write(from: kept)
                written += count
                toKeep -= count
            }
            // The feed never answers "no data yet", so running dry is the end.
            if status == .endOfStream || status == .inputRanDry { break }
            if decoded == 0, feed.exhausted { break }
        }
        guard written > 0 else { throw DecodeError.empty }
        return written
    }

    private static func slice(_ buffer: AVAudioPCMBuffer, from start: Int, count: Int)
        -> AVAudioPCMBuffer?
    {
        if start == 0, count == Int(buffer.frameLength) { return buffer }
        guard
            let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)),
            let source = buffer.floatChannelData, let target = out.floatChannelData
        else { return nil }
        for channel in 0..<Int(buffer.format.channelCount) {
            target[channel].update(from: source[channel].advanced(by: start), count: count)
        }
        out.frameLength = AVAudioFrameCount(count)
        return out
    }

    /// Hands the converter one Opus packet per call. A class so the input
    /// block can advance it; only ever touched from inside `convert`.
    private final class PacketFeed: @unchecked Sendable {
        private let packets: [Data]
        private let format: AVAudioFormat
        private let usualFrames: Int
        private var index = 0

        var exhausted: Bool { index >= packets.count }

        init(packets: [Data], format: AVAudioFormat, usualFrames: Int) {
            self.packets = packets
            self.format = format
            self.usualFrames = usualFrames
        }

        func next(
            _: AVAudioPacketCount, _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>
        ) -> AVAudioBuffer? {
            guard index < packets.count else {
                status.pointee = .endOfStream
                return nil
            }
            let packet = packets[index]
            index += 1
            let buffer = AVAudioCompressedBuffer(
                format: format, packetCapacity: 1, maximumPacketSize: packet.count)
            packet.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    buffer.data.copyMemory(from: base, byteCount: packet.count)
                }
            }
            // A packet longer or shorter than the format's usual length says
            // so itself rather than being decoded as the wrong duration.
            let frames = OggOpus.samplesPerPacket(packet) ?? usualFrames
            buffer.packetDescriptions?.pointee = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: frames == usualFrames ? 0 : UInt32(frames),
                mDataByteSize: UInt32(packet.count))
            buffer.packetCount = 1
            buffer.byteLength = UInt32(packet.count)
            status.pointee = .haveData
            return buffer
        }
    }
}
