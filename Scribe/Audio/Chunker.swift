import Foundation

/// What a source's audio stream produces for transcription.
enum AudioEvent: Sendable, Equatable {
    /// The phrase in progress so far, for provisional text. Superseded by
    /// the `chunk` with the same phrase ID.
    case draft(AudioChunk)
    /// A finished phrase, cut at a pause or at the maximum length.
    case chunk(AudioChunk)
    /// A whole finished turn, to re-transcribe in one pass for final text.
    case turn(AudioChunk)

    var audio: AudioChunk {
        switch self {
        case .draft(let audio), .chunk(let audio), .turn(let audio): audio
        }
    }
}

/// Cuts one source's 16 kHz mono stream into phrases and turns.
///
/// - A **phrase** ends after `silenceDuration` of quiet or at `maxDuration`.
///   Each phrase is sent as soon as it is cut, so text appears during a
///   monologue. (Waiting for a long pause meant no output at all.)
/// - A **turn** is a run of phrases from one side. It ends after `turnGap`
///   of quiet or once it passes `maxTurnDuration`, and is then re-transcribed
///   whole, which fixes words split across phrase cuts.
/// - While a phrase is in progress, a **draft** snapshot goes out every
///   `draftInterval` for provisional text.
///
/// Speech is detected by RMS level per buffer. Whisper's Silero VAD then
/// decides what inside the audio is actually speech, so a threshold that is
/// too low only costs latency, not accuracy.
struct Chunker {
    struct Config: Sendable {
        /// RMS level at or above which a buffer counts as sound.
        var silenceThreshold: Float = 0.003
        /// Quiet time that ends a phrase.
        var silenceDuration: TimeInterval = 0.7
        /// Longest phrase; caps latency during continuous speech.
        var maxDuration: TimeInterval = 6
        /// Audio kept from before the first loud buffer, so quiet onsets
        /// ("so…", "h-") are not clipped.
        var preroll: TimeInterval = 0.3
        /// Quiet time that ends a turn.
        var turnGap: TimeInterval = 1.5
        /// A turn ends at the first phrase cut after this long, keeping
        /// re-transcription within whisper's 30 s window.
        var maxTurnDuration: TimeInterval = 25
        /// How often a draft of the phrase in progress goes out; nil for none.
        var draftInterval: TimeInterval? = 1
    }

    let side: Side
    let config: Config

    private var samplesSeen = 0
    private var quietRun = 0
    private var preroll: [Float] = []

    // The turn in progress.
    private var inTurn = false
    private var turnID = UUID()
    private var turn: [Float] = []
    private var turnStart = 0
    private var chunksInTurn = 0
    private var draftsInTurn = 0

    // The phrase in progress.
    private var inPhrase = false
    private var phraseID = UUID()
    private var phrase: [Float] = []
    private var phraseStart = 0
    private var lastDraftLength = 0
    /// Sample index where the last phrase ended.
    private var lastPhraseEnd = 0

    private func samples(_ seconds: TimeInterval) -> Int { Int(seconds * WhisperAudio.sampleRate) }

    init(side: Side, config: Config = Config()) {
        self.side = side
        self.config = config
    }

    /// Adds one buffer and returns whatever it completed, in order.
    mutating func append(_ samples: [Float]) -> [AudioEvent] {
        defer { samplesSeen += samples.count }
        let loud = AudioMath.rms(samples) >= config.silenceThreshold
        var events: [AudioEvent] = []

        if !inTurn {
            guard loud else {
                preroll.append(contentsOf: samples)
                if preroll.count > self.samples(config.preroll) {
                    preroll.removeFirst(preroll.count - self.samples(config.preroll))
                }
                return []
            }
            inTurn = true
            turnID = UUID()
            turn = preroll
            turnStart = samplesSeen - preroll.count
            chunksInTurn = 0
            draftsInTurn = 0
            preroll = []
        }
        if !inPhrase, loud {
            // Start a phrase, with the quiet before it as preroll. Never
            // reach back into the previous phrase: after a cut mid-speech
            // that would transcribe the same words twice.
            inPhrase = true
            phraseID = UUID()
            let quietBefore = max(0, samplesSeen - max(lastPhraseEnd, turnStart))
            phrase = Array(turn.suffix(min(self.samples(config.preroll), quietBefore)))
            phraseStart = samplesSeen - phrase.count
            lastDraftLength = 0
        }

        turn.append(contentsOf: samples)
        if inPhrase { phrase.append(contentsOf: samples) }
        quietRun = loud ? 0 : quietRun + samples.count

        if inPhrase {
            if quietRun >= self.samples(config.silenceDuration) || phrase.count >= self.samples(config.maxDuration) {
                events += cutPhrase()
                if turn.count >= self.samples(config.maxTurnDuration) { events += endTurn() }
            } else if let interval = config.draftInterval,
                phrase.count - lastDraftLength >= self.samples(interval)
            {
                lastDraftLength = phrase.count
                draftsInTurn += 1
                events.append(.draft(audio(phrase, start: phraseStart, phrase: phraseID)))
            }
        }
        if inTurn, quietRun >= self.samples(config.turnGap) {
            events += endTurn()
        }
        return events
    }

    /// Flushes the phrase and turn in progress. Call when capture stops so
    /// the last words are not lost.
    mutating func finish() -> [AudioEvent] {
        endTurn()
    }

    private mutating func cutPhrase() -> [AudioEvent] {
        guard inPhrase else { return [] }
        inPhrase = false
        lastPhraseEnd = phraseStart + phrase.count
        let chunk = audio(phrase, start: phraseStart, phrase: phraseID)
        phrase = []
        // A lone click in a stretch of quiet is not worth a whisper call.
        guard AudioMath.rms(chunk.samples) >= config.silenceThreshold else { return [] }
        chunksInTurn += 1
        return [.chunk(chunk)]
    }

    private mutating func endTurn() -> [AudioEvent] {
        guard inTurn else { return [] }
        var events = cutPhrase()
        inTurn = false
        // Keep at most a phrase-ending pause of trailing quiet.
        let excessQuiet = max(0, min(quietRun, turn.count) - samples(config.silenceDuration))
        let audio = audio(Array(turn.dropLast(excessQuiet)), start: turnStart, phrase: turnID)
        turn = []
        // A turn that only showed drafts still gets a final pass, which
        // replaces or removes its provisional text.
        if chunksInTurn > 0 || draftsInTurn > 0 { events.append(.turn(audio)) }
        return events
    }

    private func audio(_ samples: [Float], start: Int, phrase: UUID) -> AudioChunk {
        AudioChunk(
            side: side, samples: samples, start: Double(start) / WhisperAudio.sampleRate, turn: turnID, phrase: phrase)
    }
}
