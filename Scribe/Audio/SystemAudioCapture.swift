import AVFoundation
import CoreAudio
import os

private let log = Logger(subsystem: "local.scribe", category: "system-audio")

/// Records everything the Mac plays (except Scribe itself) through a Core
/// Audio process tap (macOS 14.2+).
///
/// Recipe: a global stereo tap → a private aggregate device containing only
/// that tap → an IO block on the aggregate. The IO block runs on `queue`,
/// converts to 16 kHz mono, and feeds the sink there.
///
/// The first start asks for permission ("System Audio Recording Only").
/// Without it the tap delivers silence rather than an error.
final class SystemAudioCapture: AudioCapture, @unchecked Sendable {
    let sink: ChunkSink

    private let queue = DispatchQueue(label: "local.scribe.system-audio", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    init(sink: ChunkSink) {
        self.sink = sink
    }

    func start() throws -> String {
        do {
            return try setUp()
        } catch {
            tearDown()
            throw error
        }
    }

    func stop() {
        tearDown()
        queue.async { [sink] in sink.finish() }
    }

    private func setUp() throws -> String {
        // 1. A global stereo tap, excluding our own process.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcessObject().map { [$0] } ?? [])
        description.uuid = UUID()
        description.name = "Scribe System Audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tapID), "creating the audio tap")

        // The tap's stream format, which the IO block's input buffers use.
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format), "reading the tap format")
        guard let tapFormat = AVAudioFormat(streamDescription: &format) else {
            throw CaptureError.unsupportedFormat("tap: \(format)")
        }

        // 2. A private aggregate device holding only the tap. A fresh UID
        // each time, so a stale device from a crash can never collide.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Scribe System Audio",
            kAudioAggregateDeviceUIDKey: "local.scribe.system-audio.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(
            AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "creating the aggregate device")

        // Read the real rate rather than assuming 48 kHz.
        let deviceRate = Self.nominalSampleRate(of: aggregateID)
        log.info(
            "System audio tap: \(tapFormat.sampleRate) Hz, \(tapFormat.channelCount) ch; aggregate nominal rate \(deviceRate ?? 0) Hz")
        if let deviceRate, abs(deviceRate - tapFormat.sampleRate) > 1 {
            log.warning("Tap and aggregate sample rates differ; using the tap's")
        }

        // 3. The IO block: convert and hand to the sink, all on `queue`.
        let resampler = try Resampler(from: tapFormat)
        let sink = sink
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) { _, input, _, _, _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: tapFormat, bufferListNoCopy: input, deallocator: nil)
                else { return }
                sink.process(resampler.convert(buffer))
            },
            "creating the IO callback")

        try check(AudioDeviceStart(aggregateID, ioProcID), "starting the aggregate device")
        let output = AudioDevices.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
            .flatMap { AudioDevices.stringProperty(kAudioObjectPropertyName, of: $0) }
        return output.map { "system audio (\($0))" } ?? "system audio"
    }

    /// Stops IO and releases the aggregate and the tap, in that order.
    /// Safe to call after a partial setup.
    private func tearDown() {
        if aggregateID != kAudioObjectUnknown, let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else {
            log.error("\(step, privacy: .public) failed: \(status)")
            throw CaptureError.coreAudio(step, status)
        }
    }

    /// Scribe's own Core Audio process object, so the tap can exclude it.
    private static func ownProcessObject() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func nominalSampleRate(of device: AudioObjectID) -> Double? {
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr ? rate : nil
    }
}
