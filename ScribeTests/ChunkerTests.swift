import Testing
@testable import Scribe

struct ChunkerTests {
    /// 0.1 s buffers at 16 kHz.
    static let bufferSize = 1_600
    static let loud = [Float](repeating: 0.1, count: bufferSize)
    static let quiet = [Float](repeating: 0, count: bufferSize)

    /// Feeds buffers and returns every chunk produced, plus the final flush.
    static func feed(_ buffers: [[Float]], into chunker: inout Chunker, finish: Bool = true) -> [AudioChunk] {
        var chunks = buffers.compactMap { chunker.append($0) }
        if finish, let last = chunker.finish() { chunks.append(last) }
        return chunks
    }

    @Test func silenceEndsAPhrase() {
        var chunker = Chunker(side: .you)
        // 1 s quiet, 1 s speech, 0.7 s quiet (cut), then more quiet.
        let buffers = Array(repeating: Self.quiet, count: 10) + Array(repeating: Self.loud, count: 10)
            + Array(repeating: Self.quiet, count: 7) + Array(repeating: Self.quiet, count: 5)
        let chunks = Self.feed(buffers, into: &chunker, finish: false)

        #expect(chunks.count == 1)
        let chunk = try! #require(chunks.first)
        #expect(chunk.side == .you)
        // Starts 0.3 s (preroll) before the speech at 1.0 s.
        #expect(abs(chunk.start - 0.7) < 0.001)
        // 0.3 s preroll + 1 s speech + 0.7 s quiet.
        #expect(abs(chunk.duration - 2.0) < 0.001)
        #expect(chunker.finish() == nil, "nothing left after the cut")
    }

    @Test func continuousSpeechIsCutAtMaxDuration() {
        var chunker = Chunker(side: .you)
        let chunks = Self.feed(Array(repeating: Self.loud, count: 130), into: &chunker) // 13 s

        #expect(chunks.map(\.duration) == [6, 6, 1])
        #expect(chunks.map(\.start) == [0, 6, 12], "chunk times follow the audio, with no gaps")
    }

    @Test func silenceProducesNoChunks() {
        var chunker = Chunker(side: .you)
        #expect(Self.feed(Array(repeating: Self.quiet, count: 100), into: &chunker).isEmpty)
    }

    @Test func finishFlushesSpeechInProgress() {
        var chunker = Chunker(side: .you)
        let chunks = Self.feed(Array(repeating: Self.loud, count: 5), into: &chunker)
        #expect(chunks.count == 1)
        #expect(abs((chunks.first?.duration ?? 0) - 0.5) < 0.001)
    }

    @Test func leadingTimeIsCountedInStartOffsets() {
        var chunker = Chunker(side: .them, config: .init(preroll: 0))
        let buffers = Array(repeating: Self.quiet, count: 50) + [Self.loud]
        let chunk = try! #require(Self.feed(buffers, into: &chunker).first)
        #expect(chunk.side == .them)
        #expect(abs(chunk.start - 5.0) < 0.001)
    }
}
