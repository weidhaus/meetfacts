import AVFoundation
import CoreAudio
import Foundation

/// Records the microphone to a file, 16-bit mono. Buffers stream straight to
/// disk — nothing is held in memory, so session length is unbounded.
///
/// Raw capture, the default and every restart's, runs on an input-only HAL
/// unit (`InputUnit`), which never opens an output device; voice processing
/// on AVAudioEngine, which needs one.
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
    /// Raw capture's unit, or nil while the engine records (voice processing)
    /// or nothing does. Set where capture is built, read on the main thread.
    private var _unit: InputUnit?
    private var unit: InputUnit? {
        get { lock.lock(); defer { lock.unlock() }; return _unit }
        set { lock.lock(); defer { lock.unlock() }; _unit = newValue }
    }
    /// Where raw capture's buffers are handled, in order, off the HAL's
    /// real-time thread: the tap's thread, as `pick` and `writes` call it.
    private let processing = DispatchQueue(label: "com.meetfacts.Meetfacts.mic-buffers", qos: .userInitiated)
    /// Where the engine is rebuilt — a restart's, a resume's — one at a time,
    /// and never on the main thread: a Bluetooth headset renegotiating its
    /// microphone holds `engine.start` for up to 48 s, and on the main thread
    /// that froze the menu, Stop and the SIGTERM handler at every reconnect.
    private let engineQueue = DispatchQueue(label: "com.meetfacts.Meetfacts.mic-engine", qos: .userInitiated)
    /// A restart has the engine, on `engineQueue`, until `restarted`: the
    /// main thread touches it only through the queue meanwhile, and waits
    /// for nothing. Main thread only.
    private(set) var restarting = false
    private var url: URL?
    private(set) var isRecording = false
    /// Paused (`pause()`): still recording, with nothing captured.
    private(set) var paused = false

    /// Loudness of the latest buffer, for the menu's Sound Check.
    let level = AudioLevel()
    /// The live transcript's copy of the newest audio, while one is wanted
    /// (`RecordingSession`). Set before `start`.
    var tail: LiveAudioTail?

    /// `file` and `firstBufferAt` are the only state shared between the main
    /// thread and the audio tap callback, so they live behind this lock. The
    /// tap already writes to disk and allocates, so it is not a real-time-safe
    /// path to begin with and a lock costs nothing it wasn't already paying.
    private let lock = NSLock()
    private var _file: AVAudioFile?
    private var _firstBufferAt: Date?
    private var _firstBufferUptime: TimeInterval?
    private var _lastBufferUptime: TimeInterval?
    private var _writeError: String?
    private var _padPending = false
    /// The pending pad is a resume's: not counted in `paddedSeconds`.
    private var _padAfterPause = false
    private var _padded: TimeInterval = 0
    /// Frames handed to the track, written and padded: what a pad counts
    /// from (`padSilence`), as `AVAudioFile.length` lags behind it.
    private var _written: AVAudioFramePosition = 0

    private var file: AVAudioFile? {
        get { lock.lock(); defer { lock.unlock() }; return _file }
        set { lock.lock(); defer { lock.unlock() }; _file = newValue }
    }

    /// Stop has run: set on the main thread, read where a restart queued
    /// before it builds (`rebuild`).
    private var _stopped = false
    private var stopped: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _stopped }
        set { lock.lock(); defer { lock.unlock() }; _stopped = newValue }
    }

    /// Preferred microphone, by uid, or nil to follow the system default.
    /// Resolved at each record start — see `attach`.
    var preferredDeviceUID: String?

    /// The microphone actually opened, or nil when following the system
    /// default. Set where the engine is built, read on the main thread.
    private var _activeDevice: AudioDevices.Device?
    private(set) var activeDevice: AudioDevices.Device? {
        get { lock.lock(); defer { lock.unlock() }; return _activeDevice }
        set { lock.lock(); defer { lock.unlock() }; _activeDevice = newValue }
    }

    /// Wall-clock time of the first captured buffer — the track's true start,
    /// used to offset-align the two tracks' transcript timestamps.
    private(set) var firstBufferAt: Date? {
        get { lock.lock(); defer { lock.unlock() }; return _firstBufferAt }
        set {
            lock.lock(); defer { lock.unlock() }
            _firstBufferAt = newValue
            if newValue == nil { _firstBufferUptime = nil }
        }
    }

    /// Liveness runs on `systemUptime`, not `Date()`: it stands still while
    /// the Mac sleeps — as the system track does — and ignores clock changes.
    /// On the wall clock, an hour with the lid shut read as an hour-long mic
    /// stall: a false alarm on wake and an hour of padding the other track
    /// never got.
    static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Seconds by a clock that runs on while the Mac sleeps, as the wall
    /// clock does, and that no clock change moves (CLOCK_MONOTONIC_RAW): how
    /// long a recording, a sleep or a pause lasted. On the wall clock,
    /// setting it back an hour took an hour off a recording.
    static var continuous: TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    /// When the latest buffer arrived — or recording started, before any has.
    private var lastBufferUptime: TimeInterval? {
        get { lock.lock(); defer { lock.unlock() }; return _lastBufferUptime }
        set { lock.lock(); defer { lock.unlock() }; _lastBufferUptime = newValue }
    }

    /// The uptime the track's first buffer came at, later by every pause
    /// since (`resume(afterPause:)`): where the track's timeline starts.
    var firstBufferUptime: TimeInterval? {
        lock.lock(); defer { lock.unlock() }; return _firstBufferUptime
    }

    /// The first failed write, for the user: a full disk otherwise shows up
    /// only as one stderr line per buffer.
    private(set) var writeError: String? {
        get { lock.lock(); defer { lock.unlock() }; return _writeError }
        set { lock.lock(); defer { lock.unlock() }; if _writeError == nil { _writeError = newValue } }
    }

    /// `frames` more handed to the track.
    private func wrote(_ frames: AVAudioFramePosition) {
        lock.lock(); defer { lock.unlock() }; _written += frames
    }

    /// Stamp every buffer's arrival, and the first one's exactly once, without
    /// racing a second callback that read nil at the same moment.
    private func markBuffer() {
        lock.lock()
        defer { lock.unlock() }
        let now = Self.uptime
        if _firstBufferAt == nil {
            _firstBufferAt = Date()
            _firstBufferUptime = now
        }
        _lastBufferUptime = now
    }

    /// No buffer for this long means capture has stopped, not that the room
    /// went quiet: a live input delivers buffers of silence ~10 times a second.
    static let stallLimit: TimeInterval = 3

    /// The longest wait between attempts while a device stays dead. Doubling
    /// from `stallLimit`, so a missing headset is not reopened every 3 s all
    /// meeting, but one that comes back is picked up within half a minute.
    static let maxRetryInterval: TimeInterval = 30

    /// When capture was last rebuilt, and how many rebuilds in a row brought
    /// no audio. Main thread only, like `restart`.
    private var attachedAt: TimeInterval = 0
    private var failedRestarts = 0
    private var configObserver: NSObjectProtocol?

    /// Total silence written into gaps, for the after-meeting check. A
    /// resume's start-up is none of it: the microphone was opening, not
    /// failing, and a Bluetooth headset's took up to 48 s.
    var paddedSeconds: TimeInterval {
        lock.lock(); defer { lock.unlock() }; return _padded
    }

    /// How long the microphone has gone without a buffer right now.
    var stalledSeconds: TimeInterval {
        guard isRecording, !paused, let last = lastBufferUptime else { return 0 }
        return Self.uptime - last
    }

    /// After a restart, the first buffer pads the gap up to its own arrival,
    /// so the new engine's start-up time — up to a second, measured — becomes
    /// silence too instead of quietly shifting everything after it earlier.
    private func padIfPending(_ file: AVAudioFile) {
        lock.lock()
        let pending = _padPending, counted = !_padAfterPause
        _padPending = false
        _padAfterPause = false
        let started = _firstBufferUptime, written = _written
        lock.unlock()
        guard pending, let started else { return }
        do {
            let frames = try Self.padSilence(file, to: Self.uptime - started, written: written)
            lock.lock()
            _written += frames
            if counted { _padded += Double(frames) / file.processingFormat.sampleRate }
            lock.unlock()
        } catch {
            logError(Data("mic gap padding failed: \(error)\n".utf8))
        }
    }

    /// Called around a restart. The session closes the system tap in
    /// `willRestart` and reopens it in `didRestart`: opening an input device
    /// while a process tap runs costs CoreAudio tens of seconds and freezes
    /// the Mac's audio (RecordingSession.start), so a restart takes the order
    /// that is known to be fast — microphone first, then the tap.
    var willRestart: (() -> Void)?
    var didRestart: (() -> Void)?

    /// The system track's level, set by the session before it starts: while
    /// it carries sound, no input channel takes the track over (`ChannelPick`).
    var otherSide: AudioLevel?
    private var pick = ChannelPick()
    /// Only the tap's thread touches it, as `pick`.
    private var writes = WriteFailures()
    private var otherSideQuiet: Bool {
        guard let heard = otherSide?.lastSoundUptime else { return true }
        return Self.uptime - heard > ChannelPick.hold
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
        stopped = false
        self.url = url
        let voice = url != nil && Config.micVoiceProcessing(), uid = preferredDeviceUID
        try engineQueue.sync { try attach(voiceProcessing: voice, onto: nil, device: uid) }
        isRecording = true
        guard url != nil else { return }
        lastBufferUptime = Self.uptime
        // AVAudioEngine stops itself whenever the audio hardware changes — a
        // headset connecting, Meet taking the mic, the default input or output
        // switching — and never starts again on its own. Unhandled, a change
        // two seconds into a meeting left a 1.4 s mic track for a 72-minute call.
        // Raw capture's unit says the same through `hardwareChanged` too.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            self?.hardwareChanged("audio configuration changed", from: note.object as AnyObject?)
        }
    }

    /// On the main thread: the hardware under `source` changed, so capture
    /// is rebuilt if `source` is what records now — the HAL unit, or the
    /// engine while voice processing runs. An output device changing reaches
    /// only the engine, which runs one.
    private func hardwareChanged(_ why: String, from source: AnyObject?) {
        // Paused, the engine or unit may be a resume's, opening on another
        // thread (`resume(afterPause:)`): not read until `resumed`. Restarting,
        // it is the restart's, which answers this change too.
        guard !paused, !restarting, let source, source === (unit ?? engine) else { return }
        // A Bluetooth reconnect publishes several changes within
        // milliseconds; one rebuild answers them all, and keepAlive
        // catches anything this skips.
        guard Self.uptime - attachedAt > 0.3 else { return }
        restart(why)
    }

    /// Stop capturing and finalize the file. Idempotent.
    func stop() {
        guard isRecording else { return }
        isRecording = false
        stopped = true
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        // Restarting, the queue has the engine, and lets it go once the
        // restart is done: a stop, a quit or a SIGTERM never waits for one.
        // Paused, the engine is already let go; its stand-in has no input to stop.
        if restarting {
            engineQueue.async { [self] in
                letGo()
                file = nil
            }
        } else if !paused {
            halt()
        }
        paused = false
        file = nil
        level.reset()
    }

    /// Stop the engine or unit and release it, so nothing of it holds the input open.
    private func letGo() {
        halt()
        engine = AVAudioEngine()
    }

    /// Stop whichever captures: raw capture's unit, released, or the engine.
    private func halt() {
        if let unit {
            unit.stop()
            self.unit = nil
            // The buffers it captured before it stopped land in the track
            // now, not after the caller has moved on.
            processing.sync {}
        } else {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
    }

    /// Seconds the microphone has gone without delivering audio — since
    /// recording started, if it never has. Called once a second while
    /// recording; it also restarts capture once that passes the retry
    /// interval, which catches any stop the configuration-change notification
    /// did not announce.
    func keepAlive(now: TimeInterval = MicRecorder.uptime) -> TimeInterval {
        guard isRecording, !paused, url != nil, let last = lastBufferUptime else { return 0 }
        guard !restarting else { return now - last }
        if last > attachedAt { failedRestarts = 0 }
        if now - max(last, attachedAt) > Self.retryInterval(afterFailures: failedRestarts) {
            failedRestarts += 1
            restart("the microphone delivered nothing for \(Int(now - last))s")
        }
        return now - last
    }

    /// 3, 6, 12, 24, then every 30 s.
    static func retryInterval(afterFailures failures: Int) -> TimeInterval {
        min(stallLimit * pow(2, Double(min(failures, 8))), maxRetryInterval)
    }

    /// Use another microphone from now on, mid-recording included.
    func switchDevice(to uid: String?) {
        guard uid != preferredDeviceUID else { return }
        preferredDeviceUID = uid
        restart("microphone changed in the menu")
    }

    /// Stop capturing but keep the track: the engine is let go, so the
    /// microphone indicator goes off. `resume(afterPause:)` carries on.
    func pause() {
        guard isRecording, !paused else { return }
        paused = true
        // Released, not only stopped, so nothing of it holds the input open;
        // once a restart running now is done with it, as `stop` does.
        if restarting {
            engineQueue.async { [self] in letGo() }
        } else {
            letGo()
        }
        // Paused before the first buffer: the track starts here, so its
        // offset to the other track is not counted from after the pause.
        lock.lock()
        if _firstBufferAt == nil, url != nil {
            _firstBufferAt = Date()
            _firstBufferUptime = Self.uptime
        }
        lock.unlock()
    }

    /// Capture again, onto the same track, after a pause `gap` seconds of
    /// uptime long. The pause is left out of the track, not padded: its
    /// timeline starts `gap` later, so the only silence padded in is the
    /// engine's start-up (`padIfPending`), and what is said next lines up
    /// with the system track, which does the same. The microphone is chosen
    /// again (`attach`), the system default if it has gone, as at a start.
    /// Raw, as a restart is: the voice-processing check deletes the track.
    ///
    /// Off the main thread (`RecordingSession.reopen`): a Bluetooth headset
    /// the pause let go of negotiates its microphone again in `engine.start`,
    /// measured at up to 48 s. Still `paused` until `resumed`, so nothing on
    /// the main thread restarts or reads the engine meanwhile.
    func resume(afterPause gap: TimeInterval) {
        guard isRecording, paused else { return }
        lock.lock()
        _firstBufferUptime = _firstBufferUptime.map { $0 + gap }
        _padPending = true
        _padAfterPause = true
        lock.unlock()
        // After whatever a restart or a pause still has the engine for.
        engineQueue.sync {
            do {
                try attach(voiceProcessing: false, onto: file, device: preferredDeviceUID)
            } catch {
                // keepAlive tries again, as after a failed restart.
                logError(Data("mic resume failed: \(error) — retrying\n".utf8))
            }
        }
    }

    /// On the main thread, once `resume(afterPause:)` has returned: watched
    /// again from now, as after a start, so the time the microphone took to
    /// open is not taken for a stall.
    func resumed() {
        guard isRecording, paused else { return }
        paused = false
        let now = Self.uptime
        lastBufferUptime = now
        attachedAt = now
        failedRestarts = 0
    }

    /// Rebuild capture onto the same track: decided on the main thread,
    /// built on `engineQueue`, so the menu, Stop and SIGTERM never wait for
    /// a headset to renegotiate (`restarted` follows). `discarding`: the
    /// voice-processing route delivered a full second of digital silence,
    /// and the silent start of the track goes, so its timestamps start at
    /// real audio.
    ///
    /// Always raw: the voice-processing liveness check deletes the track when
    /// it hears zeros, which on a restart would throw away the whole meeting.
    private func restart(_ why: String, discarding: Bool = false) {
        // Paused, nothing reopens: a device picked meanwhile is used at resume.
        // Restarting, the one running answers it; a device picked meanwhile is
        // taken once it is done (`restarted`).
        guard isRecording, !paused, url != nil, !restarting else { return }
        logError(Data(
            "\(Health.stamp()) warning: \(why) — restarting mic capture\n".utf8))
        restarting = true
        willRestart?()
        // Silence for the time nothing was captured, so what is said after the
        // restart still lines up with the system track; see `padIfPending`.
        // Counted, a resume's start-up and all: the microphone failed.
        lock.lock()
        _padPending = !discarding
        _padAfterPause = false
        lock.unlock()
        let uid = preferredDeviceUID
        engineQueue.async { [self] in
            halt()
            let track = file
            do {
                switch Self.rebuild(discarding: discarding, stopped: stopped, hasTrack: track != nil) {
                case .nothing:
                    break
                case .newTrack:
                    file = nil
                    firstBufferAt = nil
                    if let url { try? FileManager.default.removeItem(at: url) }
                    try attach(voiceProcessing: false, onto: nil, device: uid)
                case .sameTrack:
                    try attach(voiceProcessing: false, onto: track, device: uid)
                }
            } catch {
                logError(Data((discarding
                    ? "mic raw fallback failed: \(error) — session continues without mic track\n"
                    : "mic restart failed: \(error) — retrying\n").utf8))
                if discarding { file = nil }
            }
            DispatchQueue.main.async { self.restarted(asking: uid) }
        }
    }

    enum Rebuild: Equatable { case nothing, newTrack, sameTrack }

    /// What a restart builds once `engineQueue` runs it: never anything
    /// after a Stop that came first, whose track is finished. The
    /// voice-processing fallback (`discarding`) deleted it then, opened a
    /// new one and held the microphone until Stop let the engine go. Never
    /// a new file but for that fallback: with no track there is nothing to
    /// carry on, and one made now would replace the recording.
    static func rebuild(discarding: Bool, stopped: Bool, hasTrack: Bool) -> Rebuild {
        if stopped { return .nothing }
        if discarding { return .newTrack }
        return hasTrack ? .sameTrack : .nothing
    }

    /// Back on the main thread once a restart has its engine: watched from
    /// now, so the time it took is not taken for a stall; the system tap
    /// again; and a microphone picked meanwhile is taken now.
    private func restarted(asking uid: String?) {
        restarting = false
        attachedAt = Self.uptime
        guard isRecording, !paused else { return }
        didRestart?()
        if uid != preferredDeviceUID { restart("microphone changed in the menu") }
    }

    /// Write zeros until `file`, `written` frames long, holds `seconds` of
    /// audio, returning how many frames that took. `written` is the frames
    /// handed to it, never `file.length`: AVAudioFile counts only what it has
    /// converted, a few hundred frames short for a 4800-frame tap buffer, so
    /// every pad against it overshot — 59 ms after one pause, and a stereo
    /// track 16 ms more every few. Chunked: a gap can be an hour long, and
    /// one buffer that size would be gigabytes. Every channel buffer is
    /// zeroed, so it serves the stereo system track too.
    @discardableResult
    static func padSilence(
        _ file: AVAudioFile, to seconds: TimeInterval, written: AVAudioFramePosition
    ) throws -> AVAudioFramePosition {
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate)
        guard let zeros = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return 0 }
        zeros.frameLength = chunk
        for buffer in UnsafeMutableAudioBufferListPointer(zeros.mutableAudioBufferList) {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        let missing = AVAudioFramePosition(seconds * format.sampleRate) - written
        var left = missing
        while left > 0 {
            zeros.frameLength = AVAudioFrameCount(min(left, AVAudioFramePosition(chunk)))
            try file.write(from: zeros)
            left -= AVAudioFramePosition(zeros.frameLength)
        }
        return max(missing, 0)
    }

    /// Downmix one tapped buffer to the track's format, resampling when a
    /// restart landed on a device at another rate. The input-block form,
    /// because the one-shot `convert(to:from:)` cannot change sample rate.
    static func convert(
        _ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter
    ) throws -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
        else { return nil }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        if status == .error { throw error ?? RecorderError.formatUnsupported(converter.inputFormat) }
        return out
    }

    /// The one-channel format a multichannel input is cut down to before the
    /// converter (`downmix`), or nil to hand the converter the input as it
    /// is: a mono input, a non-float one, and an interleaved one, whose one
    /// data pointer holds every channel and cannot be read a channel at a time.
    static func mixFormat(for input: AVAudioFormat) -> AVAudioFormat? {
        guard input.channelCount > 1, input.commonFormat == .pcmFormatFloat32, !input.isInterleaved else { return nil }
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, channels: 1, interleaved: false)
    }

    /// The channel of `buffer` that `pick` keeps, as a buffer of `format`.
    /// Never a mix: see `ChannelPick`. Non-interleaved float only (`mixFormat`).
    static func downmix(
        _ buffer: AVAudioPCMBuffer, to format: AVAudioFormat, pick: inout ChannelPick, otherSideQuiet: Bool = true
    ) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        guard !buffer.format.isInterleaved, let data = buffer.floatChannelData,
            let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
            let target = out.floatChannelData?[0]
        else { return nil }
        let power = (0..<Int(buffer.format.channelCount)).map { channel -> Float in
            let samples = UnsafeBufferPointer(start: data[channel], count: frames)
            return samples.reduce(0) { $0 + $1 * $1 } / Float(max(frames, 1))
        }
        let kept = pick.take(
            power: power, seconds: Double(frames) / buffer.format.sampleRate, otherSideQuiet: otherSideQuiet)
        target.update(from: data[kept], count: frames)
        out.frameLength = buffer.frameLength
        return out
    }

    /// Which one input channel the mic track takes. Never a mix of several:
    /// creator interfaces (Rodecaster, Vocaster, a Scarlett's loopback) hand
    /// the computer's own audio back as extra inputs, and any share of those
    /// puts the other side of the call into "You".
    ///
    /// Channel 1 first. Another takes over only once it has been at least
    /// 6 dB louder for a second on end, so a cough or a knock never moves the
    /// track, and a channel 1 sending digital silence gives way to the voice
    /// on input 2. While the other side is heard (`otherSideQuiet` false) the
    /// lead does not count — a loopback input is loud exactly when they talk,
    /// a second microphone when you do — unless the kept channel is digital
    /// silence, which is never your voice.
    struct ChannelPick: Equatable {
        /// 6 dB, as a ratio of power.
        static let lead: Float = 3.981
        static let hold: TimeInterval = 1

        private(set) var channel = 0
        private var rival = 0
        private var ahead: TimeInterval = 0

        /// Take one buffer, `seconds` long, as each channel's mean square
        /// `power`, and say which channel to keep for it.
        mutating func take(power: [Float], seconds: TimeInterval, otherSideQuiet: Bool = true) -> Int {
            guard !power.isEmpty else { return 0 }
            // Fewer channels than before: a restart onto another device.
            if channel >= power.count { self = ChannelPick() }
            let kept = power[channel]
            guard let best = power.indices.filter({ $0 != channel }).max(by: { power[$0] < power[$1] }),
                power[best] > 0, power[best] >= Self.lead * kept, otherSideQuiet || kept == 0
            else {
                ahead = 0
                return channel
            }
            ahead = best == rival ? ahead + seconds : seconds
            rival = best
            if ahead >= Self.hold {
                channel = best
                ahead = 0
            }
            return channel
        }
    }

    // MARK: -

    /// Open the microphone — `uid`, or the system default — create the track
    /// unless there is one to carry on, and start capture. At start, and
    /// again raw at each restart and resume; on `engineQueue`.
    ///
    /// Raw capture runs on `InputUnit`, which opens no output device; voice
    /// processing on AVAudioEngine, whose duplex unit needs one.
    private func attach(voiceProcessing: Bool, onto track: AVAudioFile?, device uid: String?) throws {
        // Timed per step. "mic 48043ms" narrowed a stall to this function;
        // which line owns it decides whether the fix is the input device, the
        // output device AVAudioEngine insists on running, or the graph itself.
        var steps = Steps()
        defer { steps.log() }
        if voiceProcessing, try attachVoice(onto: track, device: uid, steps: &steps) { return }
        try attachRaw(onto: track, device: uid, steps: &steps)
    }

    /// Each step's time since the last, logged as one line.
    private struct Steps {
        private let began = Date()
        private var marks: [(String, TimeInterval)] = []

        mutating func mark(_ what: String) { marks.append((what, Date().timeIntervalSince(began))) }

        func log() {
            var last: TimeInterval = 0
            let breakdown = marks.map { name, at -> String in
                defer { last = at }
                return String(format: "%@ %.0fms", name, (at - last) * 1000)
            }.joined(separator: " · ")
            logError(Data("  mic: \(breakdown)\n".utf8))
        }
    }

    /// The microphone `uid` names, or nil for the system default. Resolved
    /// at each attach rather than held as a device object: a Bluetooth
    /// headset chosen last week may be off today, and a meeting must never
    /// fail to record because of it.
    private static func chosen(_ uid: String?) -> AudioDevices.Device? {
        guard let uid else { return nil }
        if let device = AudioDevices.find(uid) { return device }
        logError(Data("mic: configured microphone is not connected (\(uid)) — using the system default\n".utf8))
        return nil
    }

    /// The track's format: the one it has, or mono at the input's rate. One
    /// explicit mono client format — with voice processing the Voice I/O
    /// boundary format on both sides of the duplex unit, never the inherited
    /// multichannel route format (a 9-channel device yielded digital
    /// silence). Raw capture takes one channel to the same shape; speech
    /// models want one anyway. A restart converts to the track's existing
    /// format, whatever rate the new device runs at.
    private static func trackFormat(_ track: AVAudioFile?, input: AVAudioFormat) throws -> AVAudioFormat {
        guard let format = track?.processingFormat ?? AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, channels: 1, interleaved: false)
        else { throw RecorderError.formatUnsupported(input) }
        return format
    }

    /// Create the track file in `monoFormat`, unless there is a `track` to
    /// carry on: reopening the URL for writing would truncate everything
    /// recorded so far.
    ///
    /// 16-bit LPCM, not AAC. AAC in CAF stores packet boundaries in a `pakt`
    /// chunk written only on close, so a recording interrupted mid-meeting is
    /// undecodable — verified: CoreAudio and ffmpeg both refuse one. LPCM has
    /// a fixed frame size, so any prefix of the file reads back fine.
    /// Compressed on clean stop; see Transcode.swift.
    private func openTrack(_ track: AVAudioFile?, monoFormat: AVAudioFormat) throws {
        guard track == nil else { return }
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
        lock.lock()
        _written = 0
        lock.unlock()
    }

    /// Raw capture on the HAL unit: no output device, so a headset that
    /// changes profile for another app's call or dictation (HoldFn's
    /// Bluetooth mic, issue #76) no longer stops the recording's microphone.
    private func attachRaw(onto track: AVAudioFile?, device uid: String?, steps: inout Steps) throws {
        let opened = try openUnit(uid)
        steps.mark("open device")
        var started = false
        defer {
            if !started {
                opened.stop()
                if track == nil { file = nil }
            }
        }
        let monoFormat = try Self.trackFormat(track, input: opened.format)
        try openTrack(track, monoFormat: monoFormat)
        steps.mark("open file")
        let handle = try rawHandler(inputFormat: opened.format, monoFormat: monoFormat)
        do {
            try opened.start(followingDefault: activeDevice == nil, queue: processing, deliver: handle) {
                [weak self] source, why in
                self?.hardwareChanged(why, from: source)
            }
        } catch {
            throw RecorderError.engineStartFailed(error)
        }
        started = true
        unit = opened
        steps.mark("start")
        logError(Data("mic: raw input=\(opened.format) tap=\(monoFormat)\n".utf8))
    }

    /// The HAL unit on microphone `uid`, or on the system default when `uid`
    /// is nil, not connected or will not open.
    private func openUnit(_ uid: String?) throws -> InputUnit {
        if let device = Self.chosen(uid) {
            do {
                let opened = try InputUnit(device: device.id)
                activeDevice = device
                return opened
            } catch {
                logError(Data("mic: could not select \(device.name) (\(error)) — using the system default\n".utf8))
            }
        }
        activeDevice = nil
        guard let fallback = AudioDevices.defaultInput() else {
            throw RecorderError.engineStartFailed(NSError(
                domain: NSOSStatusErrorDomain, code: Int(kAudioHardwareBadDeviceError),
                userInfo: [NSLocalizedFailureReasonErrorKey: "no input device"]))
        }
        do {
            return try InputUnit(device: fallback.id)
        } catch {
            throw RecorderError.engineStartFailed(error)
        }
    }

    /// Voice processing on AVAudioEngine; false when it is unavailable, and
    /// raw capture goes instead.
    private func attachVoice(onto track: AVAudioFile?, device uid: String?, steps: inout Steps) throws -> Bool {
        engine = AVAudioEngine()
        let input = engine.inputNode
        steps.mark("engine+input")
        if let device = Self.chosen(uid) {
            do {
                try input.auAudioUnit.setDeviceID(device.id)
                activeDevice = device
            } catch {
                logError(Data("mic: could not select \(device.name) (\(error)) — using the system default\n".utf8))
                activeDevice = nil
            }
        } else {
            activeDevice = nil
        }
        do {
            try input.setVoiceProcessingEnabled(true)
            // The live voice unit makes macOS treat the session like a
            // call and duck all other audio — meetings played through the
            // speakers would get quieter the moment recording starts.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                .init(enableAdvancedDucking: false, duckingLevel: .min)
        } catch {
            logError(Data("warning: mic voice processing unavailable (\(error)) — recording raw mic\n".utf8))
            engine = AVAudioEngine()
            return false
        }
        steps.mark("select device")
        let monoFormat = try Self.trackFormat(track, input: input.outputFormat(forBus: 0))
        try openTrack(track, monoFormat: monoFormat)
        steps.mark("open file")

        // Complete the duplex graph: VoiceProcessingIO must render to an
        // output device or the input side never produces audio. The mixer
        // has no sources — nothing is monitored or played — its connection
        // exists solely to give the unit a formatted output path.
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: monoFormat)
        livenessFrames = 0
        livenessPeak = 0
        livenessSettled = false
        installVoiceTap(on: input, format: monoFormat)
        steps.mark("install tap")
        engine.prepare()
        steps.mark("prepare")
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            if track == nil { file = nil }
            throw RecorderError.engineStartFailed(error)
        }
        // AVAudioEngine starts its output unit on the default output device,
        // so this can wait on a Bluetooth headset to negotiate a profile.
        steps.mark("engine.start")
        logError(Data(("mic: voiceProcessing=\(input.isVoiceProcessingEnabled) "
            + "input=\(input.outputFormat(forBus: 0)) tap=\(monoFormat)\n").utf8))
        return true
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
            self.tail?.push(buffer)
            self.markBuffer()
            self.padIfPending(file)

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
                        DispatchQueue.main.async {
                            self.restart("voice processing delivered silence", discarding: true)
                        }
                        return
                    }
                }
            }

            do {
                try file.write(from: buffer)
                self.wrote(AVAudioFramePosition(buffer.frameLength))
                self.writes.note(nil, track: "mic")
            } catch {
                self.writeError = error.localizedDescription
                self.writes.note(error, track: "mic")
            }
        }
    }

    /// Raw path: take each buffer at the device's native format, keep one
    /// channel — resampled too, after a restart onto a device at another rate.
    /// Called in order on `processing`.
    ///
    /// The channel is chosen (`ChannelPick`), not left to the converter:
    /// AVAudioConverter keeps channel 1 whatever is on it, so a USB interface
    /// with the mic on input 2, or an aggregate device, recorded silence and
    /// raised "no signal". Its `downmix` halves a stereo voice and still
    /// drops a 4-channel one.
    private func rawHandler(
        inputFormat: AVAudioFormat,
        monoFormat: AVAudioFormat
    ) throws -> @Sendable (AVAudioPCMBuffer) -> Void {
        // Cut to one channel at the device's rate, so the converter only resamples.
        let mixFormat = Self.mixFormat(for: inputFormat)
        guard let made = AVAudioConverter(from: mixFormat ?? inputFormat, to: monoFormat) else {
            throw RecorderError.formatUnsupported(inputFormat)
        }
        // Only `processing` touches it from here on.
        nonisolated(unsafe) let converter = made
        // Channel 1 again: a restart may be onto a device laid out otherwise.
        // Only the tap's thread touches it from here on.
        pick = ChannelPick()
        return { [weak self] buffer in
            guard let self else { return }
            // No file is the Sound Check: convert and measure, write nothing.
            let file = self.file
            if file != nil { self.markBuffer() }
            do {
                let quiet = self.otherSideQuiet
                let source = mixFormat.map { Self.downmix(buffer, to: $0, pick: &self.pick, otherSideQuiet: quiet) } ?? buffer
                guard let source, let mono = try Self.convert(source, with: converter) else { return }
                self.level.push(mono)
                guard let file else { return }
                self.tail?.push(mono)
                self.padIfPending(file)
                try file.write(from: mono)
                self.wrote(AVAudioFramePosition(mono.frameLength))
                self.writes.note(nil, track: "mic")
            } catch {
                self.writeError = error.localizedDescription
                self.writes.note(error, track: "mic")
            }
        }
    }
}

/// A track's failing writes, logged once a run of them: a full disk wrote a
/// line per buffer, about a hundred a second, into the log.
struct WriteFailures {
    private var streak = 0

    /// One write's outcome. Logs, and returns, a line at the first failure
    /// of a run and at the success that ends it; nil otherwise.
    @discardableResult
    mutating func note(_ error: Error?, track: String) -> String? {
        let line: String?
        if let error {
            streak += 1
            line = streak == 1 ? "\(track) track write failed: \(error) — not logged again until a write works\n" : nil
        } else {
            line = streak > 0 ? "\(track) track writes work again, after \(streak) failed\n" : nil
            streak = 0
        }
        if let line { logError(Data(line.utf8)) }
        return line
    }
}
