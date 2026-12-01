import AVFoundation
import AudioToolbox
import CoreAudio
import os

private let log = Logger(subsystem: "local.scribe", category: "mic")

/// Records the macOS default input device, and follows it when it changes
/// mid-recording (e.g. AirPods connect).
///
/// Threads: engine setup and teardown run on `control`. The engine calls
/// the tap block on its own thread, which converts to 16 kHz mono and hands
/// samples to `queue`, where the sink runs. `stop()` returns immediately
/// and never waits on transcription.
final class MicrophoneCapture: AudioCapture, @unchecked Sendable {
    let sink: ChunkSink

    private let queue = DispatchQueue(label: "local.scribe.mic", qos: .userInitiated)
    private let control = DispatchQueue(label: "local.scribe.mic.control", qos: .userInitiated)
    private let onDeviceChange: @Sendable (String) -> Void

    // Owned by `control`.
    private var engine: AVAudioEngine?
    private var device: AudioDeviceID?
    private var stopped = false
    private var configObserver: NSObjectProtocol?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?

    init(sink: ChunkSink, onDeviceChange: @escaping @Sendable (String) -> Void = { _ in }) {
        self.sink = sink
        self.onDeviceChange = onDeviceChange
    }

    func start() throws -> String {
        try control.sync {
            let name = try startEngine()
            watchForDeviceChanges()
            return name
        }
    }

    func stop() {
        control.async { [self] in
            stopped = true
            unwatchDeviceChanges()
            stopEngine()
            queue.async { [sink] in sink.finish() }
        }
    }

    /// Builds a fresh engine on the current default input device. A new
    /// engine each time, because a reused one can keep a stale format.
    private func startEngine() throws -> String {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let device = AudioDevices.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        if var device, let unit = input.audioUnit {
            let status = AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr { log.warning("Couldn't select input device \(device): \(status)") }
        }

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInputDevice }
        let resampler = try Resampler(from: format)
        let name = device.flatMap { AudioDevices.stringProperty(kAudioObjectPropertyName, of: $0) } ?? "unknown microphone"
        log.info("Microphone: \(name, privacy: .public), \(format.sampleRate) Hz, \(format.channelCount) ch")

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
        self.engine = engine
        self.device = device
        return name
    }

    private func stopEngine() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    /// Restarts on the new default device. Called on `control`.
    private func handleDeviceChange(_ reason: String) {
        guard !stopped else { return }
        let current = AudioDevices.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        guard current != device || engine?.isRunning != true else { return }
        log.info("Input changed (\(reason, privacy: .public)); restarting the microphone")
        stopEngine()
        do {
            onDeviceChange(try startEngine())
        } catch {
            log.error("Couldn't restart the microphone: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func watchForDeviceChanges() {
        var address = Self.defaultInputAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleDeviceChange("default input changed")
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, control, listener)
            == noErr
        {
            defaultDeviceListener = listener
        }
        // The engine also stops itself when its device goes away.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            control.async { self.handleDeviceChange("engine configuration changed") }
        }
    }

    private func unwatchDeviceChanges() {
        if let defaultDeviceListener {
            var address = Self.defaultInputAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, control, defaultDeviceListener)
            self.defaultDeviceListener = nil
        }
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
    }

    private static var defaultInputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }
}

enum AudioDevices {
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
