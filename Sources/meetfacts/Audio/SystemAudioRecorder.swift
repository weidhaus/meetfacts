import AVFoundation
import CoreAudio
import Foundation

/// Records all system audio output to a file via a Core Audio process tap
/// (macOS 14.2+). No virtual device, no kernel extension — the tap mixes every
/// process's output to stereo and hands us buffers through a private aggregate
/// device. First use triggers the one-time "System Audio Recording" TCC prompt
/// and lights the purple recording indicator while active.
final class SystemAudioRecorder {
    enum RecorderError: Error, CustomStringConvertible {
        case tapCreationFailed(OSStatus)
        case tapFormatUnreadable(OSStatus)
        case aggregateCreationFailed(OSStatus)
        case ioProcCreationFailed(OSStatus)
        case deviceStartFailed(OSStatus)
        case fileCreationFailed(Error)

        var description: String {
            switch self {
            case .tapCreationFailed(let s):
                return "process tap creation failed (OSStatus \(s)) — check System Settings › Privacy & Security › Screen & System Audio Recording"
            case .tapFormatUnreadable(let s): return "couldn't read tap stream format (OSStatus \(s))"
            case .aggregateCreationFailed(let s): return "aggregate device creation failed (OSStatus \(s))"
            case .ioProcCreationFailed(let s): return "IO proc creation failed (OSStatus \(s))"
            case .deviceStartFailed(let s): return "device start failed (OSStatus \(s))"
            case .fileCreationFailed(let e): return "output file creation failed: \(e)"
            }
        }
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "com.meetfacts.Meetfacts.system-tap")
    private(set) var isRecording = false
    /// Paused (`pause()`): still recording, with the tap closed.
    private(set) var paused = false

    /// Loudness of the latest buffer, for the menu's Sound Check.
    let level = AudioLevel()
    /// The live transcript's copy of the newest audio (`MicRecorder.tail`).
    var tail: LiveAudioTail?

    /// `file` and `firstBufferAt` cross between the main thread (start/stop/
    /// cleanup) and the IO proc block running on `queue`, so they live behind
    /// this lock — cleanup() niling the file mid-write is otherwise a race.
    private let lock = NSLock()
    private var _file: AVAudioFile?
    private var _firstBufferAt: Date?
    private var _firstBufferUptime: TimeInterval?
    private var _lastBufferUptime: TimeInterval?
    private var _writeError: String?
    /// Frames handed to the track, as `MicRecorder`'s: what a pad counts from.
    private var _written: AVAudioFramePosition = 0
    /// Only the IO proc's queue touches it.
    private var writes = WriteFailures()

    private var file: AVAudioFile? {
        get { lock.lock(); defer { lock.unlock() }; return _file }
        set { lock.lock(); defer { lock.unlock() }; _file = newValue }
    }

    /// Wall-clock time of the first captured buffer — the track's true start,
    /// used to offset-align the two tracks' transcript timestamps.
    private(set) var firstBufferAt: Date? {
        get { lock.lock(); defer { lock.unlock() }; return _firstBufferAt }
        set { lock.lock(); defer { lock.unlock() }; _firstBufferAt = newValue }
    }

    /// Uptime of the first and latest buffers; see `MicRecorder.uptime`.
    /// The first is later by every pause since (`resume(afterPause:)`).
    var firstBufferUptime: TimeInterval? {
        lock.lock(); defer { lock.unlock() }; return _firstBufferUptime
    }

    private var lastBufferUptime: TimeInterval? {
        get { lock.lock(); defer { lock.unlock() }; return _lastBufferUptime }
        set { lock.lock(); defer { lock.unlock() }; _lastBufferUptime = newValue }
    }

    /// The first failed write, for the user.
    private(set) var writeError: String? {
        get { lock.lock(); defer { lock.unlock() }; return _writeError }
        set { lock.lock(); defer { lock.unlock() }; if _writeError == nil { _writeError = newValue } }
    }

    private func wrote(_ frames: AVAudioFramePosition) {
        lock.lock(); defer { lock.unlock() }; _written += frames
    }

    private func markBuffer() {
        lock.lock()
        defer { lock.unlock() }
        let now = MicRecorder.uptime
        if _firstBufferAt == nil {
            _firstBufferAt = Date()
            _firstBufferUptime = now
        }
        _lastBufferUptime = now
    }

    /// When the tap was last reopened, and how many reopenings in a row
    /// brought no audio. Main thread only.
    private var reopenedAt: TimeInterval = 0
    private var failedReopens = 0

    /// Start capturing system audio, encoding AAC into `url` (use a .caf
    /// extension — CAF needs no finalization pass, so a crash mid-meeting
    /// loses nothing already written).
    /// Which of the Mac's audio to capture.
    ///
    /// A global tap records notification chimes, music, and whatever is playing
    /// in another tab, all of which lands in the transcript. Scoping the tap is
    /// the fix.
    enum Scope: Equatable {
        /// Everything the Mac plays.
        case everything
        /// Only these apps, by bundle id.
        case only([String])
        /// Everything except these apps.
        case excluding([String])
    }

    /// Set before `start()`. Bundle ids are resolved to live audio processes at
    /// record start, never earlier — Electron apps retire and respawn helper
    /// processes constantly, so ids captured sooner would be stale.
    var scope: Scope = .everything

    /// nil writes nothing and only keeps `level` current: the Sound Check.
    func start(writingTo url: URL?) throws {
        guard !isRecording else { return }
        try open(creatingFileAt: url)
        isRecording = true
        lastBufferUptime = MicRecorder.uptime
    }

    /// Close the tap but keep the track, so the microphone can be reopened
    /// with no tap running; `resume()` reopens it onto the same file.
    func suspend() {
        guard isRecording, tapID != kAudioObjectUnknown else { return }
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
        }
        let track = file
        cleanup()
        file = track
    }

    func resume() {
        guard isRecording, !paused, tapID == kAudioObjectUnknown else { return }
        reopenedAt = MicRecorder.uptime
        do {
            try open(creatingFileAt: nil)
        } catch {
            logError(Data("system tap reopen failed: \(error) — retrying\n".utf8))
        }
    }

    /// Seconds the tap has gone without delivering a buffer; past the retry
    /// interval it reopens the tap. Opening a tap opens no input device, so
    /// unlike the microphone this is always the fast path. Once a second.
    func keepAlive(now: TimeInterval = MicRecorder.uptime) -> TimeInterval {
        guard isRecording, !paused, file != nil, let last = lastBufferUptime else { return 0 }
        if last > reopenedAt { failedReopens = 0 }
        if now - max(last, reopenedAt) > MicRecorder.retryInterval(afterFailures: failedReopens) {
            failedReopens += 1
            logError(Data(
                "\(Health.stamp()) warning: system audio delivered nothing for \(Int(now - last))s — reopening the tap\n"
                    .utf8))
            suspend()
            resume()
        }
        return now - last
    }

    /// Close the tap for a pause, so the recording indicator goes off, and
    /// keep the track for `resume(afterPause:)`.
    func pause() {
        guard isRecording, !paused else { return }
        suspend()
        paused = true
        // As `MicRecorder.pause`: a track paused before its first buffer starts here.
        lock.lock()
        if _firstBufferAt == nil, _file != nil {
            _firstBufferAt = Date()
            _firstBufferUptime = MicRecorder.uptime
        }
        lock.unlock()
    }

    /// Reopen after a pause `gap` seconds of uptime long, with the pause left
    /// out of the track: off the main thread, and `paused` until `resumed`,
    /// as `MicRecorder.resume(afterPause:)`.
    func resume(afterPause gap: TimeInterval) {
        guard isRecording, paused else { return }
        lock.lock()
        _firstBufferUptime = _firstBufferUptime.map { $0 + gap }
        lock.unlock()
        do {
            try open(creatingFileAt: nil)
        } catch {
            // keepAlive reopens it, as after a failed reopening.
            logError(Data("system tap resume failed: \(error) — retrying\n".utf8))
        }
    }

    /// On the main thread, once `resume(afterPause:)` has returned.
    func resumed() {
        guard isRecording, paused else { return }
        paused = false
        let now = MicRecorder.uptime
        lastBufferUptime = now
        reopenedAt = now
    }

    /// Tap, aggregate device and IO proc. A resume keeps writing the track it
    /// has, after silence for the time it was closed.
    private func open(creatingFileAt url: URL?) throws {
        let description = try tapDescription()
        description.name = "meetfacts system tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &newTapID)
        guard status == noErr else { throw RecorderError.tapCreationFailed(status) }
        tapID = newTapID

        let track = file
        do {
            let format = try tapStreamFormat()
            try createAggregateDevice(tapUUID: description.uuid)
            if let track {
                lock.lock()
                let started = _firstBufferUptime, written = _written
                lock.unlock()
                if let started {
                    let frames = try MicRecorder.padSilence(track, to: MicRecorder.uptime - started, written: written)
                    wrote(frames)
                }
            } else {
                file = try url.map { try makeFile(url: $0, format: format) }
            }
            try installIOProc(format: format)
        } catch {
            cleanup()
            file = track
            throw error
        }
    }

    /// Build the tap for the configured scope, resolving bundle ids now.
    private func tapDescription() throws -> CATapDescription {
        switch scope {
        case .everything:
            return CATapDescription(stereoGlobalTapButExcludeProcesses: [])

        case .excluding(let bundleIDs):
            let ids = AudioProcesses.objectIDs(forBundleIDs: bundleIDs)
            if ids.isEmpty, !bundleIDs.isEmpty {
                // Nothing to exclude is a normal state — the app simply is not
                // playing anything — so this records everything, as asked.
                logError(Data(
                    "  none of the excluded apps are playing audio; recording everything\n"
                        .utf8))
            }
            return CATapDescription(stereoGlobalTapButExcludeProcesses: ids)

        case .only(let bundleIDs):
            let ids = AudioProcesses.objectIDs(forBundleIDs: bundleIDs)
            guard !ids.isEmpty else {
                // A tap scoped to nothing records silence for the whole
                // meeting. Recording too much beats recording nothing.
                logError(Data(
                    "  none of \(bundleIDs.joined(separator: ", ")) are playing audio yet — recording everything instead. Start playback first to scope the tap.\n"
                        .utf8))
                return CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            }
            return CATapDescription(stereoMixdownOfProcesses: ids)
        }
    }

    /// Stop capturing and finalize the file. Idempotent.
    func stop() {
        guard isRecording else { return }
        isRecording = false
        paused = false
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
        }
        cleanup()
        level.reset()
    }

    // MARK: -

    private func tapStreamFormat() throws -> AVAudioFormat {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            throw RecorderError.tapFormatUnreadable(status)
        }
        return format
    }

    private func createAggregateDevice(tapUUID: UUID) throws {
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "meetfacts-tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [] as [[String: Any]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]
        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &newAggregateID)
        guard status == noErr else { throw RecorderError.aggregateCreationFailed(status) }
        aggregateID = newAggregateID
    }

    private func makeFile(url: URL, format: AVAudioFormat) throws -> AVAudioFile {
        // 16-bit LPCM — see MicRecorder for why AAC cannot be written live.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            return try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
        } catch {
            throw RecorderError.fileCreationFailed(error)
        }
    }

    private func installIOProc(format: AVAudioFormat) throws {
        // A reopened tap can come back in another format (the output device
        // changed rate); the track keeps the one it was created with.
        let converter = file.flatMap {
            $0.processingFormat == format ? nil : AVAudioConverter(from: format, to: $0.processingFormat)
        }
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) {
            [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            let file = self.file
            if file != nil { self.markBuffer() }
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                bufferListNoCopy: inInputData,
                deallocator: nil
            ) else { return }
            self.level.push(buffer)
            // No file is the Sound Check: measured above, written nowhere.
            guard let file else { return }
            self.tail?.push(buffer)
            do {
                if let converter {
                    guard let converted = try MicRecorder.convert(buffer, with: converter) else { return }
                    try file.write(from: converted)
                    self.wrote(AVAudioFramePosition(converted.frameLength))
                } else {
                    try file.write(from: buffer)
                    self.wrote(AVAudioFramePosition(buffer.frameLength))
                }
                self.writes.note(nil, track: "system")
            } catch {
                self.writeError = error.localizedDescription
                self.writes.note(error, track: "system")
            }
        }
        guard status == noErr, let procID else { throw RecorderError.ioProcCreationFailed(status) }

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw RecorderError.deviceStartFailed(status) }
    }

    private func cleanup() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        file = nil
    }
}
