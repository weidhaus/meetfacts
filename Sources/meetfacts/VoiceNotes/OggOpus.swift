import Foundation

/// Opus packets out of an Ogg file (RFC 7845), so a WhatsApp voice note can
/// be decoded by the system's own Opus decoder.
///
/// Needed because a voice note is Opus in an Ogg container, and the system
/// audio file APIs read Opus but not Ogg. Only the demuxing lives here; the
/// decoding is `OggOpusDecoder`. Pure Foundation, so it is checked on its own.
enum OggOpus {
    enum ParseError: Error, CustomStringConvertible, Equatable {
        case notOgg
        case notOpus
        case unsupportedLayout(channels: Int, mappingFamily: Int)
        case noAudio

        var description: String {
            switch self {
            case .notOgg: return "not an Ogg file"
            case .notOpus: return "an Ogg file, but not Opus audio"
            case .unsupportedLayout(let channels, let family):
                return "Opus with \(channels) channels (mapping family \(family)) — only mono and stereo are read"
            case .noAudio: return "an Opus file with no audio in it"
            }
        }
    }

    struct Stream: Equatable {
        let channels: Int
        /// Samples at 48 kHz the decoder emits before the real start.
        let preSkip: Int
        /// The last granule position the stream recorded: where it ends,
        /// at 48 kHz, pre-skip included. Nil when no page carried one.
        let endGranule: Int64?
        let packets: [Data]

        /// How many 48 kHz frames are meant to be heard, when the stream says.
        var playableFrames: Int? {
            endGranule.map { max(0, Int($0) - preSkip) }
        }
    }

    static func isOgg(_ data: Data) -> Bool {
        data.prefix(4) == Data("OggS".utf8)
    }

    /// The first logical stream's packets. A file cut off mid-page keeps every
    /// packet before the cut: half a voice note is still worth reading.
    static func parse(_ data: Data) throws -> Stream {
        let bytes = [UInt8](data)
        guard isOgg(data) else { throw ParseError.notOgg }

        var packets: [Data] = []
        var pending: [UInt8] = []
        var serial: UInt32?
        var endGranule: Int64?
        var pos = 0

        var truncated = false
        while pos + 27 <= bytes.count, bytes[pos..<pos + 4].elementsEqual("OggS".utf8) {
            let segmentCount = Int(bytes[pos + 26])
            let lacingStart = pos + 27
            guard lacingStart + segmentCount <= bytes.count else { break }
            let lacing = bytes[lacingStart..<lacingStart + segmentCount]
            let bodyStart = lacingStart + segmentCount
            let bodyLength = lacing.reduce(0) { $0 + Int($1) }
            truncated = bodyStart + bodyLength > bytes.count

            let pageSerial = littleEndian(bytes, at: pos + 14, count: 4)
            if serial == nil { serial = UInt32(pageSerial) }
            if UInt32(pageSerial) == serial {
                let granule = Int64(bitPattern: littleEndian(bytes, at: pos + 6, count: 8))
                // -1: no packet finishes on this page.
                if granule != -1 { endGranule = granule }
                var cursor = bodyStart
                for length in lacing {
                    guard cursor + Int(length) <= bytes.count else { break }
                    pending += bytes[cursor..<cursor + Int(length)]
                    cursor += Int(length)
                    // A lacing value under 255 ends the packet; 255 means it
                    // carries on, possibly onto the next page.
                    if length < 255 {
                        if !pending.isEmpty { packets.append(Data(pending)) }
                        pending = []
                    }
                }
            }
            if truncated { break }
            pos = bodyStart + bodyLength
        }
        // A cut-off page's end position counts packets that are not there,
        // and the page before it ends too early: decode whatever survived.
        if truncated { endGranule = nil }

        guard let head = packets.first, head.count >= 19, head.prefix(8) == Data("OpusHead".utf8)
        else { throw ParseError.notOpus }
        let headBytes = [UInt8](head)
        let channels = Int(headBytes[9])
        let preSkip = Int(littleEndian(headBytes, at: 10, count: 2))
        let family = Int(headBytes[18])
        guard family == 0, channels == 1 || channels == 2 else {
            throw ParseError.unsupportedLayout(channels: channels, mappingFamily: family)
        }

        var audio = packets.dropFirst()
        if let tags = audio.first, tags.prefix(8) == Data("OpusTags".utf8) {
            audio = audio.dropFirst()
        }
        guard !audio.isEmpty else { throw ParseError.noAudio }
        return Stream(
            channels: channels, preSkip: preSkip, endGranule: endGranule, packets: Array(audio))
    }

    /// How many 48 kHz samples one Opus packet decodes to, from its TOC byte
    /// (RFC 6716 §3.1). Nil for a packet too short to say.
    static func samplesPerPacket(_ packet: Data) -> Int? {
        guard let toc = packet.first else { return nil }
        let config = Int(toc >> 3)
        let frameSize: Int
        switch config {
        case 0..<12: frameSize = [480, 960, 1920, 2880][config & 3]  // SILK: 10–60 ms
        case 12..<16: frameSize = [480, 960][config & 1]  // hybrid: 10–20 ms
        default: frameSize = [120, 240, 480, 960][config & 3]  // CELT: 2.5–20 ms
        }
        switch toc & 3 {
        case 0: return frameSize
        case 1, 2: return frameSize * 2
        default:
            guard packet.count >= 2 else { return nil }
            return frameSize * Int(packet[packet.startIndex + 1] & 0x3F)
        }
    }

    private static func littleEndian(_ bytes: [UInt8], at offset: Int, count: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in (0..<count).reversed() {
            value = value << 8 | UInt64(bytes[offset + index])
        }
        return value
    }
}
