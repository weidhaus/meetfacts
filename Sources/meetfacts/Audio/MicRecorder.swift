import AVFoundation
import Foundation

/// Records the default input device to a file via AVAudioEngine, encoding AAC
/// mono. Buffers stream straight to disk — nothing is held in memory, so
/// session length is unbounded.
///
/// With voice processing on (opt-in via `mic_voice_processing`), Apple's echo canceller subtracts
/// speaker playback from the mic so the system track doesn't bleed into the
/// mic track. VoiceProcessingIO is a duplex unit, not an input effect: it
/// needs a rendered output path and one explicit mono client format on both
/// sides, or it silently delivers zeroed buffers (rca-001). A first-second
/// liveness check catches routes where even the correct graph stays silent
/// and restarts capture raw.
final class MicRecorder: @unchecked Sendable {
    enum RecorderError: Error, CustomStringConvertible {
        case engineStartFailed(Error)
        case fileCreationFailed(Error)
        case formatUnsupported(AVAudioFormat)

        var description: String {
            switch self {
            case .engineStartFailed(let e): return "mic engine start failed: \(e)"
            case .fileCreationFailed(let e): return "mic file creation failed: \(e)"
            case .formatUnsupported(let f): return "can't downmix mic format \(f)"
            }
        }
    }

    private var engine = AVAudioEngine()
    private var url: URL?
    private(set) var isRecording = false

    /// Loudness of the latest buffer, for the menu's Sound Check.
    let level = AudioLevel()

    /// `file` and `firstBufferAt` are the only state shared between the main
    /// thread and the audio tap callback, so they live behind this lock. The
    /// tap already writes to disk and allocates, so it is not a real-time-safe
    /// path to begin with and a lock costs nothing it wasn't already paying.
    private let lock = NSLock()
    private var _file: AVAudioFile?
    private var _firstBufferAt: Date?

    private var file: AVAudioFile? {
        get { lock.lock(); defer { lock.unlock() }; return _file }
        set { lock.lock(); defer { lock.unlock() }; _file = newValue }
    }

    /// Preferred microphone, by uid, or nil to follow the system default.
    /// Resolved at each record start — see `attach`.
    var preferredDeviceUID: String?

    /// The microphone actually opened, or nil when following the system default.
    private(set) var activeDevice: AudioDevices.Device?

    /// Wall-clock time of the first captured buffer — the track's true start,
    /// used to offset-align the two tracks' transcript timestamps.
    private(set) var firstBufferAt: Date? {
        get { lock.lock(); defer { lock.unlock() }; return _firstBufferAt }
        set { lock.lock(); defer { lock.unlock() }; _firstBufferAt = newValue }
    }

    /// Stamp the first buffer's arrival exactly once, without racing a second
    /// callback that read nil at the same moment.
    private func markFirstBuffer() {
        lock.lock()
        defer { lock.unlock() }
        if _firstBufferAt == nil { _firstBufferAt = Date() }
    }

    // Liveness check state (voice-processing path only). Written from the tap
    // callback, read on main when deciding to fall back.
    private var livenessFrames = 0
    private var livenessPeak: Float = 0
    private var livenessSettled = false

    /// Start capturing the mic, encoding AAC into `url` (use a .caf extension
    /// — CAF needs no finalization pass, so a crash loses nothing written).
    ///
    /// nil writes nothing and only keeps `level` current: the Sound Check.
    /// That path is always raw — voice processing exists to keep the system
    /// track out of a recording, and with nothing recorded it would only
    /// duck the Mac's audio while the meter is open.
    func start(writingTo url: URL?) throws {
        guard !isRecording else { return }
        self.url = url
        try attach(voiceProcessing: url != nil && Config.micVoiceProcessing())
        isRecording = true
    }

    /// Stop capturing and finalize the file. Idempotent.
    func stop() {
        guard isRecording else { return }
        isRecording = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        file = nil
        level.reset()
    }

    // MARK: -

    /// Build the engine graph, create the AAC file, and start capture. Called
    /// once at start, and a second time (voiceProcessing: false) if the
    /// liveness check trips.
    private func attach(voiceProcessing: Bool) throws {
        // Timed per step. "mic 48043ms" narrowed the stall to this function;
        // which line owns it decides whether the fix is the input device, the
        // output device AVAudioEngine insists on running, or the graph itself.
        let began = Date()
        var marks: [(String, TimeInterval)] = []
        func mark(_ what: String) { marks.append((what, Date().timeIntervalSince(began))) }
        defer {
            var last: TimeInterval = 0
            let breakdown = marks.map { name, at -> String in
                defer { last = at }
                return String(format: "%@ %.0fms", name, (at - last) * 1000)
            }.joined(separator: " · ")
            FileHandle.standardError.write(Data("  mic: \(breakdown)\n".utf8))
        }

        engine = AVAudioEngine()
        let input = engine.inputNode
        mark("engine+input")

        // Resolved here, at record start, rather than held as a device object:
        // a Bluetooth headset chosen last week may be off today, and a meeting
        // must never fail to record because of it.
        if let uid = preferredDeviceUID {
            if let device = AudioDevices.find(uid) {
                do {
                    try input.auAudioUnit.setDeviceID(device.id)
                    activeDevice = device
                } catch {
                    FileHandle.standardError.write(Data(
                        "mic: could not select \(device.name) (\(error)) — using the system default\n"
                            .utf8))
                    activeDevice = nil
                }
            } else {
                FileHandle.standardError.write(Data(
                    "mic: configured microphone is not connected (\(uid)) — using the system default\n"
                        .utf8))
                activeDevice = nil
            }
        } else {
            activeDevice = nil
        }

        var voice = voiceProcessing
        if voice {
            do {
                try input.setVoiceProcessingEnabled(true)
                // The live voice unit makes macOS treat the session like a
                // call and duck all other audio — meetings played through the
                // speakers would get quieter the moment recording starts.
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    .init(enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                FileHandle.standardError.write(Data(
                    "warning: mic voice processing unavailable (\(error)) — recording raw mic\n".utf8
                ))
                voice = false
            }
        }
        mark("select device")
        let inputFormat = input.outputFormat(forBus: 0)
        mark("input format")

        // One explicit mono client format. With voice processing this is the
        // Voice I/O boundary format on both sides of the duplex unit — never
        // accept the inherited multichannel route format (a 9-channel device
        // yielded digital silence). Raw capture downmixes to the same shape;
        // speech models want one channel anyway.
        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputFormat.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw RecorderError.formatUnsupported(inputFormat)
        }

        // 16-bit LPCM, not AAC. AAC in CAF stores packet boundaries in a
        // `pakt` chunk written only on close, so a recording interrupted
        // mid-meeting is undecodable — verified: CoreAudio and ffmpeg both
        // refuse one. LPCM has a fixed frame size, so any prefix of the file
        // reads back fine. Compressed on clean stop; see Transcode.swift.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: monoFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            file = try url.map {
                try AVAudioFile(
                    forWriting: $0,
                    settings: settings,
                    commonFormat: monoFormat.commonFormat,
                    interleaved: monoFormat.isInterleaved
                )
            }
        } catch {
            throw RecorderError.fileCreationFailed(error)
        }
        mark("open file")

        if voice {
            // Complete the duplex graph: VoiceProcessingIO must render to an
            // output device or the input side never produces audio. The mixer
            // has no sources — nothing is monitored or played — its connection
            // exists solely to give the unit a formatted output path.
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: monoFormat)
            livenessFrames = 0
            livenessPeak = 0
            livenessSettled = false
            installVoiceTap(on: input, format: monoFormat)
        } else {
            try installRawTap(on: input, inputFormat: inputFormat, monoFormat: monoFormat)
        }

        mark("install tap")
        engine.prepare()
        mark("prepare")
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            file = nil
            throw RecorderError.engineStartFailed(error)
        }
        // The one that matters: AVAudioEngine starts its output unit on the
        // default output device even when nothing is connected to it, so a
        // recorder that plays nothing can still end up waiting on a Bluetooth
        // headset to negotiate a profile.
        mark("engine.start")

        let report = "mic: voiceProcessing=\(input.isVoiceProcessingEnabled) "
            + "input=\(input.outputFormat(forBus: 0)) tap=\(monoFormat)\n"
        FileHandle.standardError.write(Data(report.utf8))
    }

    /// Voice-processing path: the unit converts to the mono client format
    /// itself, so tapped buffers write straight to the file. Tracks signal
    /// peak over the first second — an unsupported route (device pair, macOS
    /// AUVPAggregate defects) delivers callbacks full of digital zeros, and
    /// the only recovery is restarting raw.
    private func installVoiceTap(on input: AVAudioInputNode, format: AVAudioFormat) {
        let checkFrames = Int(format.sampleRate)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.level.push(buffer)
            guard let file = self.file else { return }
            self.markFirstBuffer()

            if !self.livenessSettled {
                let frames = Int(buffer.frameLength)
                if let data = buffer.floatChannelData?[0] {
                    for i in 0..<frames {
                        self.livenessPeak = max(self.livenessPeak, abs(data[i]))
                    }
                }
                self.livenessFrames += frames
                if self.livenessFrames >= checkFrames {
                    self.livenessSettled = true
                    if self.livenessPeak == 0 {
                        DispatchQueue.main.async { self.fallBackToRaw() }
                        return
                    }
                }
            }

            do {
                try file.write(from: buffer)
            } catch {
                FileHandle.standardError.write(Data("mic track write failed: \(error)\n".utf8))
            }
        }
    }

    /// Raw path: tap at the device's native format and downmix to mono. Same
    /// sample rate on both sides, so the one-shot convert applies.
    private func installRawTap(
        on input: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        monoFormat: AVAudioFormat
    ) throws {
        guard let converter = AVAudioConverter(from: inputFormat, to: monoFormat) else {
            throw RecorderError.formatUnsupported(inputFormat)
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            // No file is the Sound Check: convert and measure, write nothing.
            let file = self.file
            if file != nil { self.markFirstBuffer() }
            guard let mono = AVAudioPCMBuffer(
                pcmFormat: monoFormat,
                frameCapacity: buffer.frameCapacity
            ) else { return }
            do {
                try converter.convert(to: mono, from: buffer)
                self.level.push(mono)
                try file?.write(from: mono)
            } catch {
                FileHandle.standardError.write(Data("mic track write failed: \(error)\n".utf8))
            }
        }
    }

    /// The voice-processing route delivered a full second of digital silence:
    /// tear the engine down and restart raw, discarding the silent prefix so
    /// the track's timestamps start at real audio.
    private func fallBackToRaw() {
        guard isRecording else { return }
        FileHandle.standardError.write(Data(
            "warning: voice processing delivered silence — restarting mic raw\n".utf8
        ))
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        file = nil
        firstBufferAt = nil
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
        do {
            try attach(voiceProcessing: false)
        } catch {
            FileHandle.standardError.write(Data(
                "mic raw fallback failed: \(error) — session continues without mic track\n".utf8
            ))
            file = nil
        }
    }
}
