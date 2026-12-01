import Foundation
import Testing
@testable import Scribe

/// Replies with canned text per call and records what it was given.
private actor FakeTranscriber: Transcriber {
    private var replies: [[String]]
    private(set) var prompts: [String] = []
    private(set) var decodings: [Decoding] = []

    init(replies: [[String]]) {
        self.replies = replies
    }

    func transcribe(_ samples: [Float], prompt: String, decoding: Decoding) async throws -> [String] {
        prompts.append(prompt)
        decodings.append(decoding)
        return replies.isEmpty ? [] : replies.removeFirst()
    }
}

private func audio(
    _ side: Side = .you, at start: TimeInterval, seconds: TimeInterval = 1, turn: UUID = UUID(), phrase: UUID = UUID()
) -> AudioChunk {
    AudioChunk(
        side: side, samples: [Float](repeating: 0.1, count: Int(seconds * WhisperAudio.sampleRate)), start: start,
        turn: turn, phrase: phrase)
}

private func run(_ events: [AudioEvent], with fake: FakeTranscriber) async throws -> [TranscriptEvent] {
    let (stream, continuation) = AsyncStream.makeStream(of: AudioEvent.self)
    events.forEach { continuation.yield($0) }
    continuation.finish()

    var output: [TranscriptEvent] = []
    for try await event in TranscriptionPipeline.run(events: stream, transcriber: { fake }) {
        output.append(event)
    }
    return output
}

private func texts(_ events: [TranscriptEvent]) -> [String] {
    events.map {
        switch $0 {
        case .draft(_, _, _, let text): "draft: \(text)"
        case .chunk(_, _, _, _, let text): "chunk: \(text)"
        case .final(_, let segment): "final: \(segment.text)"
        }
    }
}

struct TranscriptionPipelineTests {
    @Test func usesChunkTimesAndJoinsSegments() async throws {
        let turn = UUID()
        let fake = FakeTranscriber(replies: [[" hello", "world "], ["hello world."]])
        let output = try await run(
            [.chunk(audio(.them, at: 30, seconds: 3, turn: turn)), .turn(audio(.them, at: 30, seconds: 3, turn: turn))],
            with: fake)

        #expect(output == [
            .chunk(turn: turn, side: .them, start: 30, end: 33, text: "hello world"),
            .final(turn: turn, segment: TranscriptSegment(side: .them, start: 30, end: 33, text: "hello world.")),
        ])
        #expect(await fake.decodings == [.accurate, .accurate])
    }

    @Test func finalFallsBackToChunkTextWhenTheTurnComesBackEmpty() async throws {
        let turn = UUID()
        let fake = FakeTranscriber(replies: [["one"], ["two"], ["[BLANK_AUDIO]"]])
        let output = try await run(
            [.chunk(audio(at: 0, turn: turn)), .chunk(audio(at: 1, turn: turn)), .turn(audio(at: 0, seconds: 2, turn: turn))],
            with: fake)
        #expect(texts(output) == ["chunk: one", "chunk: two", "final: one two"])
    }

    @Test func dropsAnnotationsAndKeepsThemOutOfContext() async throws {
        let fake = FakeTranscriber(replies: [
            ["[BLANK_AUDIO] Hello there. [BLANK_AUDIO]"], ["[BLANK_AUDIO]"], ["Next words."],
        ])
        let turn = UUID()
        let output = try await run(
            [.chunk(audio(at: 0, turn: turn)), .chunk(audio(at: 2, turn: turn)), .chunk(audio(at: 4, turn: turn))],
            with: fake)

        #expect(texts(output) == ["chunk: Hello there.", "chunk: ", "chunk: Next words."])
        #expect(await fake.prompts == ["", "Hello there.", "Hello there."])
    }

    @Test func passesRecentContextPerSide() async throws {
        let fake = FakeTranscriber(replies: [["text1"], ["text2"], ["text3"], ["text4"]])
        _ = try await run(
            [
                .chunk(audio(.you, at: 0)), .chunk(audio(.them, at: 1)), .chunk(audio(.you, at: 3)),
                .chunk(audio(.you, at: 60)),
            ], with: fake)

        #expect(await fake.prompts == [
            "", // first mic chunk: no context
            "", // system audio has its own context
            "text1", // mic continues from its previous text
            "", // mic context dropped after a long gap
        ])
    }

    @Test func turnsUseFinalTextAsContext() async throws {
        let first = UUID()
        let fake = FakeTranscriber(replies: [["draft wording"], ["Final wording."], ["more"]])
        _ = try await run(
            [.chunk(audio(at: 0, turn: first)), .turn(audio(at: 0, turn: first)), .chunk(audio(at: 2))], with: fake)

        #expect(await fake.prompts == [
            "", // the chunk
            "", // the turn: only earlier final text counts
            "Final wording.", // the next chunk continues from the corrected text
        ])
    }

    @Test func draftsUseFastDecoding() async throws {
        let turn = UUID()
        let fake = FakeTranscriber(replies: [["so the"]])
        let output = try await run([.draft(audio(at: 0, turn: turn))], with: fake)
        #expect(output == [.draft(turn: turn, side: .you, start: 0, text: "so the")])
        #expect(await fake.decodings == [.fast])
    }

    @Test func staleDraftsAreNeverShown() async throws {
        // The chunk for the same phrase arrives right behind the draft. The
        // worker may or may not have started on the draft; either way its
        // text must not appear once the chunk is in.
        let phrase = UUID()
        let turn = UUID()
        for _ in 0..<20 {
            let fake = FakeTranscriber(replies: [["stale"], ["fresh"]])
            let output = try await run(
                [.draft(audio(at: 0, turn: turn, phrase: phrase)), .chunk(audio(at: 0, turn: turn, phrase: phrase))],
                with: fake)
            #expect(!texts(output).contains { $0.hasPrefix("draft") })
            #expect(texts(output).count == 1)
            #expect(await fake.decodings.last == .accurate)
        }
    }

    @Test func drainsEveryQueuedChunkAfterCaptureEnds() async throws {
        // Capture has already finished the stream (Stop) with chunks still
        // queued; all of them must still come out.
        let fake = FakeTranscriber(replies: (1...5).map { ["chunk \($0)"] })
        let output = try await run((0..<5).map { .chunk(audio(at: Double($0) * 2)) }, with: fake)
        #expect(texts(output) == (1...5).map { "chunk: chunk \($0)" })
    }

    @Test func modelLoadFailureEndsTheStreamWithTheError() async {
        let (stream, continuation) = AsyncStream.makeStream(of: AudioEvent.self)
        continuation.finish()
        let output = TranscriptionPipeline.run(events: stream) { throw WhisperError.modelNotFound("/nope") }
        await #expect(throws: WhisperError.self) {
            for try await _ in output {}
        }
    }
}

struct TranscriptTests {
    let you = UUID()
    let them = UUID()

    @Test func textFirmsUpFromDraftToFinal() {
        var transcript = Transcript()
        transcript.apply(.draft(turn: you, side: .you, start: 0, text: "so the plan"))
        #expect(transcript.messages.map(\.text) == ["so the plan"])
        #expect(transcript.messages.first?.state == .live)

        transcript.apply(.chunk(turn: you, side: .you, start: 0, end: 2, text: "So the plan is"))
        transcript.apply(.draft(turn: you, side: .you, start: 2, text: "to ship"))
        #expect(transcript.messages.first?.confirmed == "So the plan is")
        #expect(transcript.messages.first?.draft == "to ship")
        #expect(transcript.messages.first?.text == "So the plan is to ship")

        let segment = TranscriptSegment(side: .you, start: 0, end: 4, text: "So the plan is to ship it.")
        #expect(transcript.apply(.final(turn: you, segment: segment)) == segment, "final text goes to the file")
        #expect(transcript.messages.map(\.text) == ["So the plan is to ship it."])
        #expect(transcript.messages.first?.state == .final)
    }

    @Test func liveTextIsNotWrittenToTheFile() {
        var transcript = Transcript()
        #expect(transcript.apply(.draft(turn: you, side: .you, start: 0, text: "hi")) == nil)
        #expect(transcript.apply(.chunk(turn: you, side: .you, start: 0, end: 1, text: "Hi.")) == nil)
    }

    @Test func bubblesStayInSpokenOrder() {
        var transcript = Transcript()
        transcript.apply(.chunk(turn: them, side: .them, start: 5, end: 6, text: "later"))
        transcript.apply(.chunk(turn: you, side: .you, start: 1, end: 2, text: "earlier"))
        #expect(transcript.messages.map(\.text) == ["earlier", "later"])
    }

    @Test func emptyTurnsDisappear() {
        var transcript = Transcript()
        transcript.apply(.draft(turn: you, side: .you, start: 0, text: "uh"))
        transcript.apply(.chunk(turn: you, side: .you, start: 0, end: 1, text: ""))
        #expect(transcript.messages.map(\.text) == [""])
        transcript.apply(.final(turn: you, segment: TranscriptSegment(side: .you, start: 0, end: 1, text: "")))
        #expect(transcript.messages.isEmpty)
    }

    @Test func emptyChunkForAnUnknownTurnAddsNothing() {
        var transcript = Transcript()
        transcript.apply(.chunk(turn: you, side: .you, start: 0, end: 1, text: ""))
        #expect(transcript.messages.isEmpty)
    }
}
