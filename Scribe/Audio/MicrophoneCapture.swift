import AVFoundation
import CoreAudio
import os

private let log = Logger(subsystem: "local.scribe", category: "mic")

/// Records the macOS default input device.
///
/// Threads: the engine calls the tap block on its own thread, which converts
/// to 16 kHz mono and hands samples to `queue`, where the sink runs.
/// `stop()` returns immediately and never waits on transcription.
final class MicrophoneCapture: AudioCapture, @unchecked Sendable {
    let sink: ChunkSink

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "local.scribe.mic", qos: .userInitiated)

    init(sink: ChunkSink) {
        self.sink = sink
    }

    func start() throws -> String {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInputDevice }

        let resampler = try Resampler(from: format)
        let deviceName = AudioDevices.defaultInputName() ?? "unknown microphone"
        log.info("Microphone: \(deviceName, privacy: .public), \(format.sampleRate) Hz, \(format.channelCount) ch")

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [queue, sink] buffer, _ in
            let samples = resampler.convert(buffer)
            guard !samples.isEmpty else { return }
            queue.async { sink.process(samples) }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        return deviceName
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        queue.async { [sink] in sink.finish() }
    }
}

enum AudioDevices {
    /// Name of the macOS default input device, e.g. "MacBook Pro Microphone".
    static func defaultInputName() -> String? {
        guard let device = defaultDevice(kAudioHardwarePropertyDefaultInputDevice) else { return nil }
        return stringProperty(kAudioObjectPropertyName, of: device)
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
            == noErr, deviceID != kAudioObjectUnknown
        else { return nil }
        return deviceID
    }

    static func stringProperty(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, let value else {
            return nil
        }
        return value.takeRetainedValue() as String
    }
}
