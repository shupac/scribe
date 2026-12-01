import Foundation
import Testing
@testable import Scribe

/// Replies with canned text and records the prompts it was given.
private actor FakeTranscriber: Transcriber {
    private var replies: [[String]]
    private(set) var prompts: [String] = []

    init(replies: [[String]]) {
        self.replies = replies
    }

    func transcribe(_ samples: [Float], prompt: String) async throws -> [String] {
        prompts.append(prompt)
        return replies.isEmpty ? [] : replies.removeFirst()
    }
}

private func chunk(_ side: Side = .you, at start: TimeInterval, seconds: TimeInterval = 1) -> AudioChunk {
    AudioChunk(side: side, samples: [Float](repeating: 0.1, count: Int(seconds * WhisperAudio.sampleRate)), start: start)
}

private func runPipeline(_ chunks: [AudioChunk], with fake: FakeTranscriber) async throws -> [TranscriptSegment] {
    let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
    chunks.forEach { continuation.yield($0) }
    continuation.finish()

    var segments: [TranscriptSegment] = []
    for try await segment in TranscriptionPipeline.run(chunks: stream, transcriber: { fake }) {
        segments.append(segment)
    }
    return segments
}

struct TranscriptionPipelineTests {
    @Test func usesChunkTimesAndJoinsSegments() async throws {
        let fake = FakeTranscriber(replies: [[" hello", "world "]])
        let segments = try await runPipeline([chunk(.them, at: 30, seconds: 3)], with: fake)
        #expect(segments == [TranscriptSegment(side: .them, start: 30, end: 33, text: "hello world")])
    }

    @Test func dropsBlankChunksAndKeepsAnnotationsOutOfContext() async throws {
        let fake = FakeTranscriber(replies: [
            ["[BLANK_AUDIO] Hello there. [BLANK_AUDIO]"], ["[BLANK_AUDIO]"], ["Next words."],
        ])
        let segments = try await runPipeline([chunk(at: 0), chunk(at: 2), chunk(at: 4)], with: fake)

        #expect(segments.map(\.text) == ["Hello there.", "Next words."])
        #expect(await fake.prompts == ["", "Hello there.", "Hello there."])
    }

    @Test func passesRecentContextPerSide() async throws {
        let fake = FakeTranscriber(replies: [["text1"], ["text2"], ["text3"], ["text4"]])
        _ = try await runPipeline(
            [chunk(.you, at: 0), chunk(.them, at: 1), chunk(.you, at: 3), chunk(.you, at: 60)], with: fake)

        #expect(await fake.prompts == [
            "", // first mic chunk: no context
            "", // system audio has its own context
            "text1", // mic continues from its previous text
            "", // mic context dropped after a long gap
        ])
    }

    @Test func drainsEveryQueuedChunkAfterCaptureEnds() async throws {
        // Capture has already finished the stream (Stop) with chunks still
        // queued; all of them must still come out.
        let fake = FakeTranscriber(replies: (1...5).map { ["chunk \($0)"] })
        let segments = try await runPipeline((0..<5).map { chunk(at: Double($0) * 2) }, with: fake)
        #expect(segments.map(\.text) == (1...5).map { "chunk \($0)" })
    }

    @Test func modelLoadFailureEndsTheStreamWithTheError() async {
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        continuation.finish()
        let segments = TranscriptionPipeline.run(chunks: stream) { throw WhisperError.modelNotFound("/nope") }
        await #expect(throws: WhisperError.self) {
            for try await _ in segments {}
        }
    }
}
