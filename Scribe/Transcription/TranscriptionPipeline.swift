import Foundation
import os

private let log = Logger(subsystem: "local.scribe", category: "pipeline")

/// What the pipeline reports, per turn (one chat bubble).
enum TranscriptEvent: Sendable, Equatable {
    /// Provisional text for the phrase in progress; replaces the turn's
    /// previous draft.
    case draft(turn: UUID, side: Side, start: TimeInterval, text: String)
    /// A finished phrase: `text` is appended to the turn and its draft is
    /// cleared. `text` may be empty when the phrase held no speech.
    case chunk(turn: UUID, side: Side, start: TimeInterval, end: TimeInterval, text: String)
    /// The whole turn re-transcribed: replaces everything shown for it.
    /// Empty `text` means the turn held no speech after all.
    case final(turn: UUID, segment: TranscriptSegment)
}

/// Transcribes audio events and reports text as soon as it is ready.
///
/// Chunks and turns are transcribed in arrival order with beam search.
/// Drafts are only worked on when nothing else is waiting, and only the
/// newest per side is kept, so they never delay real text.
///
/// The output ends only after `events` ends and every queued chunk and
/// turn has been transcribed, so stopping capture drains the queue instead
/// of dropping the last words. It runs off the main actor.
enum TranscriptionPipeline {
    static func run(
        events: AsyncStream<AudioEvent>,
        transcriber load: @escaping @Sendable () async throws -> any Transcriber
    ) -> AsyncThrowingStream<TranscriptEvent, Error> {
        let (output, continuation) = AsyncThrowingStream.makeStream(of: TranscriptEvent.self)
        let queue = WorkQueue()

        Task.detached {
            for await event in events { await queue.add(event) }
            await queue.finish()
        }

        Task.detached {
            do {
                // Capture is already running while the model loads; its
                // audio waits in the queue.
                let transcriber = try await load()
                var worker = Worker(transcriber: transcriber, queue: queue, output: continuation)
                while let event = await queue.next() {
                    await worker.handle(event)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        return output
    }

    private struct Worker {
        let transcriber: any Transcriber
        let queue: WorkQueue
        let output: AsyncThrowingStream<TranscriptEvent, Error>.Continuation

        /// Context from drafts' and chunks' point of view: includes the
        /// current turn's chunks.
        var liveContext = PromptContext()
        /// Context of final text only, for re-transcribing turns.
        var finalContext = PromptContext()
        /// Chunk text per unfinished turn, the fallback if re-transcribing
        /// the whole turn finds nothing.
        var chunkTexts: [UUID: [String]] = [:]

        mutating func handle(_ event: AudioEvent) async {
            let audio = event.audio
            switch event {
            case .draft:
                let prompt = liveContext.prompt(for: audio.side, at: audio.start)
                guard let text = await transcribe(audio, prompt: prompt, decoding: .fast), !text.isEmpty,
                    await !queue.isChunked(audio.phrase)
                else { return }
                output.yield(.draft(turn: audio.turn, side: audio.side, start: audio.start, text: text))

            case .chunk:
                let prompt = liveContext.prompt(for: audio.side, at: audio.start)
                let text = await transcribe(audio, prompt: prompt, decoding: .accurate) ?? ""
                if !text.isEmpty {
                    chunkTexts[audio.turn, default: []].append(text)
                    liveContext.record(text, side: audio.side, start: audio.start, end: audio.end)
                }
                output.yield(.chunk(turn: audio.turn, side: audio.side, start: audio.start, end: audio.end, text: text))

            case .turn:
                let prompt = finalContext.prompt(for: audio.side, at: audio.start)
                var text = await transcribe(audio, prompt: prompt, decoding: .accurate) ?? ""
                let pieces = chunkTexts.removeValue(forKey: audio.turn) ?? []
                if text.isEmpty { text = pieces.joined(separator: " ") }
                if !text.isEmpty {
                    finalContext.record(text, side: audio.side, start: audio.start, end: audio.end)
                }
                // Later chunks continue from the corrected text.
                liveContext.copy(audio.side, from: finalContext)
                let segment = TranscriptSegment(side: audio.side, start: audio.start, end: audio.end, text: text)
                output.yield(.final(turn: audio.turn, segment: segment))
            }
        }

        /// Clean text, or nil if whisper failed. One bad piece of audio
        /// shouldn't end the recording.
        private func transcribe(_ audio: AudioChunk, prompt: String, decoding: Decoding) async -> String? {
            do {
                return TranscriptText.join(try await transcriber.transcribe(audio.samples, prompt: prompt, decoding: decoding))
            } catch {
                log.error("Skipping audio at \(audio.start)s: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }
}

/// Pending work: chunks and turns in order, plus the newest draft per side.
private actor WorkQueue {
    private var jobs: [AudioEvent] = []
    private var drafts: [Side: AudioEvent] = [:]
    private var chunkedPhrases: Set<UUID> = []
    private var finished = false
    private var waiter: CheckedContinuation<AudioEvent?, Never>?

    func add(_ event: AudioEvent) {
        let audio = event.audio
        switch event {
        case .draft:
            guard !chunkedPhrases.contains(audio.phrase) else { return }
            drafts[audio.side] = event
        case .chunk:
            chunkedPhrases.insert(audio.phrase)
            if drafts[audio.side]?.audio.phrase == audio.phrase { drafts[audio.side] = nil }
            jobs.append(event)
        case .turn:
            jobs.append(event)
        }
        wake()
    }

    /// No more audio is coming. Drafts are dropped: final text follows.
    func finish() {
        finished = true
        drafts.removeAll()
        wake()
    }

    /// The next event to transcribe, or nil once finished and drained.
    func next() async -> AudioEvent? {
        if let event = take() { return event }
        if finished { return nil }
        return await withCheckedContinuation { waiter = $0 }
    }

    /// True once the phrase's chunk has arrived, making its drafts stale.
    func isChunked(_ phrase: UUID) -> Bool {
        chunkedPhrases.contains(phrase)
    }

    private func take() -> AudioEvent? {
        if !jobs.isEmpty { return jobs.removeFirst() }
        // Oldest draft first, so both sides get a turn.
        guard let side = drafts.min(by: { $0.value.audio.start < $1.value.audio.start })?.key else { return nil }
        return drafts.removeValue(forKey: side)
    }

    private func wake() {
        guard let waiter else { return }
        if let event = take() {
            self.waiter = nil
            waiter.resume(returning: event)
        } else if finished {
            self.waiter = nil
            waiter.resume(returning: nil)
        }
    }
}
