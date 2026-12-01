import Foundation

/// Cuts one source's 16 kHz mono stream into phrases for whisper.
///
/// A chunk ends after `silenceDuration` of quiet or at `maxDuration`,
/// whichever comes first. Each chunk is sent on as soon as it is cut; the
/// UI does any grouping. (Waiting for a long pause meant no output at all
/// during a monologue.)
///
/// Speech is detected by RMS level per buffer. Whisper's Silero VAD then
/// decides what inside a chunk is actually speech, so a threshold that is
/// too low only costs latency (chunks run to `maxDuration`), not accuracy.
struct Chunker {
    struct Config: Sendable {
        /// RMS level at or above which a buffer counts as sound.
        var silenceThreshold: Float = 0.003
        /// Quiet time that ends a phrase.
        var silenceDuration: TimeInterval = 0.7
        /// Longest chunk; caps latency during continuous speech.
        var maxDuration: TimeInterval = 6
        /// Audio kept from before the first loud buffer, so quiet onsets
        /// ("so…", "h-") are not clipped.
        var preroll: TimeInterval = 0.3
    }

    let side: Side
    let config: Config

    private var phrase: [Float] = []
    private var phraseStart = 0 // sample index of phrase[0]
    private var preroll: [Float] = []
    private var samplesSeen = 0
    private var quietRun = 0
    private var inPhrase = false

    private var silenceSamples: Int { Int(config.silenceDuration * WhisperAudio.sampleRate) }
    private var maxSamples: Int { Int(config.maxDuration * WhisperAudio.sampleRate) }
    private var prerollSamples: Int { Int(config.preroll * WhisperAudio.sampleRate) }

    init(side: Side, config: Config = Config()) {
        self.side = side
        self.config = config
    }

    /// Adds one buffer and returns a chunk if this buffer completed one.
    mutating func append(_ samples: [Float]) -> AudioChunk? {
        defer { samplesSeen += samples.count }
        let loud = AudioMath.rms(samples) >= config.silenceThreshold

        if !inPhrase {
            guard loud else {
                preroll.append(contentsOf: samples)
                if preroll.count > prerollSamples {
                    preroll.removeFirst(preroll.count - prerollSamples)
                }
                return nil
            }
            inPhrase = true
            phrase = preroll
            phraseStart = samplesSeen - preroll.count
            preroll = []
            quietRun = 0
        }

        phrase.append(contentsOf: samples)
        quietRun = loud ? 0 : quietRun + samples.count

        guard quietRun >= silenceSamples || phrase.count >= maxSamples else { return nil }
        return cut()
    }

    /// Returns whatever phrase is in progress. Call when capture stops so
    /// the last words are not lost.
    mutating func finish() -> AudioChunk? {
        inPhrase ? cut() : nil
    }

    private mutating func cut() -> AudioChunk? {
        let chunk = AudioChunk(side: side, samples: phrase, start: Double(phraseStart) / WhisperAudio.sampleRate)
        phrase = []
        inPhrase = false
        quietRun = 0
        // A lone click in a stretch of quiet is not worth a whisper call.
        return AudioMath.rms(chunk.samples) >= config.silenceThreshold ? chunk : nil
    }
}
