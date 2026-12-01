import Foundation
import Testing
@testable import Scribe

struct ChunkerTests {
    /// 0.1 s buffers at 16 kHz.
    static let loud = [Float](repeating: 0.1, count: 1_600)
    static let quiet = [Float](repeating: 0, count: 1_600)

    static func buffers(_ buffer: [Float], seconds: Double) -> [[Float]] {
        Array(repeating: buffer, count: Int((seconds * 10).rounded()))
    }

    /// Feeds buffers and returns every event, plus the final flush.
    static func feed(_ buffers: [[Float]], into chunker: inout Chunker, finish: Bool = true) -> [AudioEvent] {
        var events = buffers.flatMap { chunker.append($0) }
        if finish { events += chunker.finish() }
        return events
    }

    static func chunks(_ events: [AudioEvent]) -> [AudioChunk] {
        events.compactMap { if case .chunk(let audio) = $0 { audio } else { nil } }
    }

    static func turns(_ events: [AudioEvent]) -> [AudioChunk] {
        events.compactMap { if case .turn(let audio) = $0 { audio } else { nil } }
    }

    static func drafts(_ events: [AudioEvent]) -> [AudioChunk] {
        events.compactMap { if case .draft(let audio) = $0 { audio } else { nil } }
    }

    static let noDrafts = Chunker.Config(draftInterval: nil)

    @Test func silenceEndsAPhraseThenTheTurn() throws {
        var chunker = Chunker(side: .you, config: Self.noDrafts)
        // 1 s quiet, 1 s speech, then 2 s quiet.
        let events = Self.feed(
            Self.buffers(Self.quiet, seconds: 1) + Self.buffers(Self.loud, seconds: 1)
                + Self.buffers(Self.quiet, seconds: 2),
            into: &chunker, finish: false)

        let chunk = try #require(Self.chunks(events).first)
        #expect(Self.chunks(events).count == 1)
        #expect(chunk.side == .you)
        // Starts 0.3 s (preroll) before the speech at 1.0 s.
        #expect(abs(chunk.start - 0.7) < 0.001)
        // 0.3 s preroll + 1 s speech + 0.7 s quiet.
        #expect(abs(chunk.duration - 2.0) < 0.001)

        let turn = try #require(Self.turns(events).first)
        #expect(turn.turn == chunk.turn)
        #expect(abs(turn.start - 0.7) < 0.001)
        #expect(abs(turn.duration - 2.0) < 0.001, "trailing quiet is trimmed to one pause")
        #expect(events.last == .turn(turn), "the turn comes after its chunks")
        #expect(chunker.finish().isEmpty, "nothing left after the turn")
    }

    @Test func shortPausesKeepOneTurn() {
        var chunker = Chunker(side: .you, config: Self.noDrafts)
        // Two phrases 1 s apart: two chunks, one turn.
        let events = Self.feed(
            Self.buffers(Self.loud, seconds: 1) + Self.buffers(Self.quiet, seconds: 1)
                + Self.buffers(Self.loud, seconds: 1),
            into: &chunker)

        let chunks = Self.chunks(events)
        #expect(chunks.count == 2)
        #expect(chunks[0].turn == chunks[1].turn)
        #expect(chunks[0].phrase != chunks[1].phrase)
        let turn = try! #require(Self.turns(events).first)
        #expect(Self.turns(events).count == 1)
        #expect(abs(turn.duration - 3.0) < 0.001, "the turn covers both phrases and the pause")
    }

    @Test func longPausesStartANewTurn() {
        var chunker = Chunker(side: .you, config: Self.noDrafts)
        let events = Self.feed(
            Self.buffers(Self.loud, seconds: 1) + Self.buffers(Self.quiet, seconds: 3)
                + Self.buffers(Self.loud, seconds: 1),
            into: &chunker)

        let turns = Self.turns(events)
        #expect(turns.count == 2)
        #expect(turns[0].turn != turns[1].turn)
        #expect(Self.chunks(events).map(\.turn) == turns.map(\.turn))
    }

    @Test func continuousSpeechIsCutAtMaxDuration() {
        var chunker = Chunker(side: .you, config: Self.noDrafts)
        let events = Self.feed(Self.buffers(Self.loud, seconds: 13), into: &chunker)
        let chunks = Self.chunks(events)

        #expect(chunks.map(\.start) == [0, 6, 12], "chunk times follow the audio, with no gaps")
        #expect(chunks.map(\.duration) == [6, 6, 1], "no overlap: words aren't transcribed twice")
    }

    @Test func longTurnsAreSplitAtAPhraseCut() {
        var chunker = Chunker(side: .you, config: Self.noDrafts)
        let events = Self.feed(Self.buffers(Self.loud, seconds: 40), into: &chunker)
        let turns = Self.turns(events)

        #expect(turns.count == 2)
        #expect(abs(turns[0].duration - 30) < 0.001, "first phrase cut past 25 s")
        #expect(abs(turns[1].start - 30) < 0.001, "the next turn picks up where it ended")
    }

    @Test func draftsGoOutEverySecondOfAPhrase() {
        var chunker = Chunker(side: .you)
        let events = Self.feed(Self.buffers(Self.loud, seconds: 3.5) + Self.buffers(Self.quiet, seconds: 2), into: &chunker)
        let drafts = Self.drafts(events)
        let chunk = Self.chunks(events).first

        // At 1, 2 and 3 s, and once more during the pause before the cut.
        #expect(drafts.count == 4)
        #expect(drafts.allSatisfy { $0.phrase == chunk?.phrase }, "drafts share their phrase's ID")
        #expect(drafts.map(\.duration).allSatisfy { $0 >= 1 })
        #expect(drafts.map(\.samples.count) == drafts.map(\.samples.count).sorted(), "each draft covers more")
    }

    @Test func silenceProducesNothing() {
        var chunker = Chunker(side: .you)
        #expect(Self.feed(Self.buffers(Self.quiet, seconds: 10), into: &chunker).isEmpty)
    }

    @Test func finishFlushesSpeechInProgress() {
        var chunker = Chunker(side: .you, config: Self.noDrafts)
        let events = Self.feed(Self.buffers(Self.loud, seconds: 0.5), into: &chunker)
        #expect(Self.chunks(events).count == 1)
        #expect(Self.turns(events).count == 1)
        #expect(abs((Self.chunks(events).first?.duration ?? 0) - 0.5) < 0.001)
    }

    @Test func leadingTimeIsCountedInStartOffsets() throws {
        var chunker = Chunker(side: .them, config: .init(preroll: 0, draftInterval: nil))
        let events = Self.feed(Self.buffers(Self.quiet, seconds: 5) + [Self.loud], into: &chunker)
        let chunk = try #require(Self.chunks(events).first)
        #expect(chunk.side == .them)
        #expect(abs(chunk.start - 5.0) < 0.001)
    }
}
