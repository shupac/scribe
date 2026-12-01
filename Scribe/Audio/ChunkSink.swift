import AVFoundation
import os

private let log = Logger(subsystem: "local.scribe", category: "capture")

/// One capture source: starts and stops its device and feeds a `ChunkSink`.
protocol AudioCapture: AnyObject, Sendable {
    var sink: ChunkSink { get }
    /// Starts capture and returns a description of the device in use.
    func start() throws -> String
    /// Ends capture and returns at once. The sink then flushes its last
    /// chunk and reports to the funnel.
    func stop()
}

/// Merges the audio events of several sources into one stream, which
/// finishes once every source has finished.
final class ChunkFunnel: Sendable {
    let events: AsyncStream<AudioEvent>
    private let continuation: AsyncStream<AudioEvent>.Continuation
    private let remaining: OSAllocatedUnfairLock<Int>

    init(producers: Int) {
        (events, continuation) = AsyncStream.makeStream(of: AudioEvent.self, bufferingPolicy: .unbounded)
        remaining = OSAllocatedUnfairLock(initialState: producers)
        if producers == 0 { continuation.finish() }
    }

    func yield(_ event: AudioEvent) {
        continuation.yield(event)
    }

    func producerFinished() {
        let left = remaining.withLock { count in
            count -= 1
            return count
        }
        if left == 0 { continuation.finish() }
    }
}

/// Echo suppression: system audio marks when it was last audible; the mic
/// is muted while that was within `window`. Needed when playing through
/// speakers, which the mic picks up again.
final class EchoGate: Sendable {
    static let window: Duration = .milliseconds(300)
    private let lastActive = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    func markActive() {
        lastActive.withLock { $0 = .now }
    }

    var isActive: Bool {
        lastActive.withLock { last in last.map { ContinuousClock.now - $0 < Self.window } ?? false }
    }
}

/// Turns one source's 16 kHz mono buffers into audio events, with level
/// metering, stats, and echo suppression.
///
/// Not thread-safe: each capture calls it from a single serial queue.
final class ChunkSink: @unchecked Sendable {
    let side: Side
    let meter = LevelMeter()

    private var chunker: Chunker
    private var stats = CaptureStats()
    private var finished = false
    private let echo: EchoGate?
    private let funnel: ChunkFunnel
    private let onFinish: @Sendable (Side, CaptureStats) -> Void

    /// `echo`: system audio marks it, the mic is muted by it. Pass nil when
    /// only one source is recording.
    init(
        side: Side, funnel: ChunkFunnel, echo: EchoGate?, config: Chunker.Config = Chunker.Config(),
        onFinish: @escaping @Sendable (Side, CaptureStats) -> Void
    ) {
        self.side = side
        self.funnel = funnel
        self.echo = echo
        self.onFinish = onFinish
        chunker = Chunker(side: side, config: config)
        stats.threshold = config.silenceThreshold
    }

    func process(_ samples: [Float]) {
        guard !finished, !samples.isEmpty else { return }
        let level = AudioMath.rms(samples)
        meter.observe(level)

        var muted = false
        switch side {
        case .them:
            if level >= stats.threshold { echo?.markActive() }
        case .you:
            muted = echo?.isActive == true
        }
        stats.observe(samples, level: level, muted: muted)

        // Muted audio is replaced rather than dropped, so chunk times stay true.
        let audio = muted ? [Float](repeating: 0, count: samples.count) : samples
        send(chunker.append(audio))
    }

    /// Sends the phrase in progress and reports this source as done.
    func finish() {
        guard !finished else { return }
        finished = true
        send(chunker.finish())
        funnel.producerFinished()
        log.info("\(self.side == .you ? "Microphone" : "System audio", privacy: .public): \(self.stats.description, privacy: .public)")
        onFinish(side, stats)
    }

    private func send(_ events: [AudioEvent]) {
        for event in events {
            if case .chunk = event { stats.chunksSent += 1 }
            funnel.yield(event)
        }
    }
}

/// Converts device buffers to 16 kHz mono. Call from one thread at a time.
final class Resampler: @unchecked Sendable {
    private let converter: AVAudioConverter

    init(from format: AVAudioFormat) throws {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: WhisperAudio.sampleRate, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: format, to: target)
        else { throw CaptureError.unsupportedFormat(format.description) }
        converter.downmix = true
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let ratio = converter.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard buffer.frameLength > 0,
            let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
        else { return [] }

        // The converter calls this synchronously, within convert(to:).
        var input: AVAudioPCMBuffer? = buffer
        var error: NSError?
        let status = withUnsafeMutablePointer(to: &input) { pending in
            nonisolated(unsafe) let pending = pending
            return converter.convert(to: output, error: &error) { _, inputStatus in
                guard let next = pending.pointee else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                pending.pointee = nil
                inputStatus.pointee = .haveData
                return next
            }
        }
        if status == .error {
            log.error("Resampling failed: \(error?.localizedDescription ?? "unknown error", privacy: .public)")
            return []
        }
        guard let data = output.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }
}

enum CaptureError: LocalizedError {
    case noInputDevice
    case unsupportedFormat(String)
    case coreAudio(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .noInputDevice: "No microphone is available."
        case .unsupportedFormat(let format): "The audio format isn't supported (\(format))."
        case .coreAudio(let step, let status): "Couldn't capture system audio: \(step) failed (\(status))."
        }
    }
}
