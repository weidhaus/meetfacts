import AVFoundation

/// The newest buffer's loudness (RMS, 0…~1), written by a recorder's audio
/// callback and read by the menu's Sound Check. Only the latest value
/// matters, so it is one number behind a lock rather than a queue.
final class AudioLevel: @unchecked Sendable {
    private let lock = NSLock()
    private var rms: Float = 0
    private var heard = false
    private var lastSignal: TimeInterval?
    private var zeros: TimeInterval = 0

    /// When the last sample that was not exactly zero arrived (system uptime,
    /// so sleep does not count), or nil if none has. `heardSignal` turns true
    /// once and stays true, which cannot see a mic that worked for a minute
    /// and then sent zeros for the rest of the meeting; this can.
    var lastSignalUptime: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return lastSignal
    }

    /// Seconds of buffers that held nothing but exact zeros since the last reset.
    var zeroSeconds: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return zeros
    }

    var value: Float {
        lock.lock()
        defer { lock.unlock() }
        return rms
    }

    /// Whether any buffer since the last reset held a sample that was not
    /// exactly zero. A working microphone always has a noise floor; a muted
    /// headset, a disconnected dongle or a capture macOS has not allowed
    /// delivers digital zeros, and a meeting recorded that way has no "me".
    var heardSignal: Bool {
        lock.lock()
        defer { lock.unlock() }
        return heard
    }

    /// Float formats only, which is what both recorders tap; anything else
    /// is left unmeasured rather than misread. For an interleaved buffer the
    /// one data pointer holds every channel, so all of it is counted.
    func push(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
            * (buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1)
        guard count > 0 else { return }
        var sum: Float = 0
        var nonZero = false
        for i in 0..<count {
            sum += data[i] * data[i]
            if data[i] != 0 { nonZero = true }
        }
        set(
            (sum / Float(count)).squareRoot(), heard: nonZero,
            seconds: Double(buffer.frameLength) / buffer.format.sampleRate)
    }

    func reset() {
        lock.lock()
        rms = 0
        heard = false
        lastSignal = nil
        zeros = 0
        lock.unlock()
    }

    private func set(_ value: Float, heard nonZero: Bool, seconds: TimeInterval) {
        lock.lock()
        rms = value
        if nonZero {
            heard = true
            lastSignal = MicRecorder.uptime
        } else {
            zeros += seconds
        }
        lock.unlock()
    }
}
