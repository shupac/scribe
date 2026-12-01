import os

private let log = Logger(subsystem: "local.scribe", category: "pipeline")

/// Transcribes chunks in arrival order and emits each chunk's clean text as
/// soon as it is ready.
///
/// The output ends only after `chunks` ends and every queued chunk has been
/// transcribed, so stopping capture drains the queue instead of dropping
/// the last words. It runs off the main actor.
enum TranscriptionPipeline {
    static func run(
        chunks: AsyncStream<AudioChunk>,
        transcriber load: @escaping @Sendable () async throws -> any Transcriber
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let (segments, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
        Task.detached {
            do {
                // Capture is already running while the model loads; its
                // chunks wait in the stream.
                let transcriber = try await load()
                var context = PromptContext()
                for await chunk in chunks {
                    let prompt = context.prompt(for: chunk.side, at: chunk.start)
                    let text: String
                    do {
                        text = TranscriptText.join(try await transcriber.transcribe(chunk.samples, prompt: prompt))
                    } catch {
                        // One bad chunk shouldn't end the recording.
                        log.error("Skipping chunk at \(chunk.start)s: \(error.localizedDescription, privacy: .public)")
                        continue
                    }
                    guard !text.isEmpty else { continue }
                    context.record(text, side: chunk.side, start: chunk.start, end: chunk.end)
                    continuation.yield(TranscriptSegment(side: chunk.side, start: chunk.start, end: chunk.end, text: text))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        return segments
    }
}
