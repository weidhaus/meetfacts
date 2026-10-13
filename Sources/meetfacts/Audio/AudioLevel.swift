import AVFoundation

/// The newest buffer's loudness (RMS, 0…~1), written by a recorder's audio
/// callback and read by the menu's Sound Check. Only the latest value
/// matters, so it is one number behind a lock rather than a queue.
final class AudioLevel: @unchecked Sendable {
    private let lock = NSLock()
    private var rms: Float = 0

    var value: Float {
        lock.lock()
        defer { lock.unlock() }
        return rms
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
        for i in 0..<count { sum += data[i] * data[i] }
        set((sum / Float(count)).squareRoot())
    }

    func reset() { set(0) }

    private func set(_ value: Float) {
        lock.lock()
        rms = value
        lock.unlock()
    }
}
