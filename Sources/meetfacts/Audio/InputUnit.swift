import AVFoundation
import CoreAudio
import Foundation

/// One microphone through Core Audio's input-only HAL unit
/// (`kAudioUnitSubType_HALOutput` with output off, Apple TN2091), bound to
/// one device: the raw mic track's capture.
///
/// AVAudioEngine, which this replaced for raw capture, starts an output unit
/// on the default output device even when nothing plays, and stops itself at
/// any change there. HoldFn opening a Bluetooth headset's microphone moves
/// the headset to its call profile and back, so the output's rate changed
/// twice per dictated take, and each time the recording's mic and system tap
/// were torn down and reopened (issue #76). This unit never opens an output.
/// HoldFn captures the same way (its `AudioCapture`).
///
/// It never follows the hardware by itself: `start`'s `changed` says when the
/// device, its rate or channels, or the default input it stands in for
/// change, and the owner rebuilds.
final class InputUnit: @unchecked Sendable {
    /// Float32, non-interleaved, every channel the device has, at its rate:
    /// on input the HAL unit converts the sample format but never resamples.
    let format: AVAudioFormat
    let device: AudioDeviceID
    private let unit: AudioUnit
    private var context: Context?
    private var listeners: [Listener] = []
    private let listenerQueue = DispatchQueue(label: "com.meetfacts.Meetfacts.mic-listeners")
    private let lock = NSLock()
    private var stopped = false

    /// Create the unit on `device` and read its format. Nothing is captured
    /// until `start`. Throws an `NSOSStatusErrorDomain` error naming the step.
    init(device: AudioDeviceID) throws {
        let unit = try HAL.newInputUnit()
        do {
            try HAL.set(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device, "bind the device")
            let hardware = try HAL.streamFormat(unit)
            guard hardware.mSampleRate > 0, hardware.mChannelsPerFrame > 0 else {
                throw HAL.failure("read a usable device format", -1)
            }
            format = try HAL.setClientFormat(unit, sampleRate: hardware.mSampleRate, channels: hardware.mChannelsPerFrame)
        } catch {
            HAL.dispose(unit)
            throw error
        }
        self.unit = unit
        self.device = device
    }

    deinit { stop() }

    /// Capture: each I/O cycle's buffer goes to `deliver` on `queue`, off the
    /// HAL's real-time thread. `changed` is called on the main queue with a
    /// reason when the hardware under the unit changes; `followingDefault`
    /// counts a new default input as one.
    func start(
        followingDefault: Bool, queue: DispatchQueue,
        deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        changed: @escaping @Sendable (InputUnit, String) -> Void
    ) throws {
        let context = Context(unit: unit, format: format, queue: queue, deliver: deliver)
        self.context = context
        try HAL.start(unit, context: context)
        listen(followingDefault: followingDefault, changed: changed)
    }

    /// Stop capturing and release the device. Idempotent.
    func stop() {
        lock.lock()
        let first = !stopped
        stopped = true
        lock.unlock()
        guard first else { return }
        for var listener in listeners {
            _ = AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, listenerQueue, listener.block)
        }
        listeners.removeAll()
        HAL.dispose(unit)
    }

    private struct Listener {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private func listen(followingDefault: Bool, changed: @escaping @Sendable (InputUnit, String) -> Void) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let global = kAudioObjectPropertyScopeGlobal
        var wanted: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope, String)] = [
            // The HAL forgets every listener when it restarts; the rebuild
            // this asks for registers them again.
            (system, kAudioHardwarePropertyServiceRestarted, global, "the audio service restarted"),
            (device, kAudioDevicePropertyDeviceIsAlive, global, "the microphone went away"),
            (device, kAudioDevicePropertyNominalSampleRate, global, "the microphone's sample rate changed"),
            (device, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput,
             "the microphone's channels changed"),
        ]
        if followingDefault {
            wanted.append((system, kAudioHardwarePropertyDefaultInputDevice, global, "the default input changed"))
        }
        for (object, selector, scope, reason) in wanted {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                DispatchQueue.main.async { changed(self, reason) }
            }
            guard AudioObjectAddPropertyListenerBlock(object, &address, listenerQueue, block) == noErr else { continue }
            listeners.append(Listener(object: object, address: address, block: block))
        }
    }

    /// What the I/O callback needs, reachable from a C function pointer.
    fileprivate final class Context: @unchecked Sendable {
        let unit: AudioUnit
        let format: AVAudioFormat
        let queue: DispatchQueue
        let deliver: @Sendable (AVAudioPCMBuffer) -> Void

        init(unit: AudioUnit, format: AVAudioFormat, queue: DispatchQueue,
             deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
            self.unit = unit
            self.format = format
            self.queue = queue
            self.deliver = deliver
        }
    }
}

/// The HAL's I/O thread: render the input into a fresh buffer and hand it to
/// the owner's queue. A failed render delivers nothing, and the recorder's
/// keepAlive takes the gap for a stall. One allocation and one dispatch per
/// cycle, as in HoldFn.
private func inputProc(
    refCon: UnsafeMutableRawPointer,
    flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    timeStamp: UnsafePointer<AudioTimeStamp>,
    bus: UInt32,
    frames: UInt32,
    data: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    let context = Unmanaged<InputUnit.Context>.fromOpaque(refCon).takeUnretainedValue()
    guard let buffer = AVAudioPCMBuffer(pcmFormat: context.format, frameCapacity: frames) else { return noErr }
    buffer.frameLength = frames
    let status = AudioUnitRender(context.unit, flags, timeStamp, bus, frames, buffer.mutableAudioBufferList)
    guard status == noErr else { return status }
    nonisolated(unsafe) let rendered = buffer
    let deliver = context.deliver
    context.queue.async { deliver(rendered) }
    return noErr
}

/// The few HAL calls the input unit needs, each turning an OSStatus into an
/// error that says which step failed.
private enum HAL {
    static func failure(_ step: String, _ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedFailureReasonErrorKey: step])
    }

    static func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw failure(step, status) }
    }

    static func set<T: BitwiseCopyable>(
        _ unit: AudioUnit, _ property: AudioUnitPropertyID, _ scope: AudioUnitScope,
        _ element: AudioUnitElement, _ value: T, _ step: String
    ) throws {
        var value = value
        try check(AudioUnitSetProperty(unit, property, scope, element, &value, UInt32(MemoryLayout<T>.size)), step)
    }

    /// Input on element 1, output off on element 0, both before a device is bound.
    static func newInputUnit() throws -> AudioUnit {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw failure("find the HAL input unit", -1)
        }
        var created: AudioUnit?
        try check(AudioComponentInstanceNew(component, &created), "create the HAL input unit")
        guard let unit = created else { throw failure("create the HAL input unit", -1) }
        do {
            try set(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1), "enable input")
            try set(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0), "disable output")
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
        return unit
    }

    /// The device side of the input element: its rate and channel count.
    static func streamFormat(_ unit: AudioUnit) throws -> AudioStreamBasicDescription {
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(
            AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &asbd, &size),
            "read the device format")
        return asbd
    }

    /// Every channel, not one: `MicRecorder.ChannelPick` chooses which to
    /// keep, and asking the unit for one channel would keep only the first.
    static func setClientFormat(_ unit: AudioUnit, sampleRate: Double, channels: UInt32) throws -> AVAudioFormat {
        let layout = channels > 1
            ? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels) : nil
        guard let format = layout.map({
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: $0)
        }) ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
        else { throw failure("make the client format", -1) }
        try set(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                format.streamDescription.pointee, "set the client format")
        return format
    }

    static func start(_ unit: AudioUnit, context: InputUnit.Context) throws {
        let callback = AURenderCallbackStruct(
            inputProc: inputProc, inputProcRefCon: Unmanaged.passUnretained(context).toOpaque())
        try set(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, callback,
                "install the input callback")
        try check(AudioUnitInitialize(unit), "initialize the input unit")
        try check(AudioOutputUnitStart(unit), "start the input unit")
    }

    static func dispose(_ unit: AudioUnit) {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}
