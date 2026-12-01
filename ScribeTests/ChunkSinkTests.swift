import Testing
@testable import Scribe

struct ChunkSinkTests {
    static let loud = [Float](repeating: 0.1, count: 1_600) // 0.1 s
    static let quiet = [Float](repeating: 0, count: 1_600)

    /// The chunks that came through, ignoring drafts and turns.
    private static func collect(_ funnel: ChunkFunnel) async -> [AudioChunk] {
        var chunks: [AudioChunk] = []
        for await event in funnel.events {
            if case .chunk(let chunk) = event { chunks.append(chunk) }
        }
        return chunks
    }

    @Test func funnelFinishesOnlyAfterEverySourceFinishes() async {
        let funnel = ChunkFunnel(producers: 2)
        let mic = ChunkSink(side: .you, funnel: funnel, echo: nil) { _, _ in }
        let system = ChunkSink(side: .them, funnel: funnel, echo: nil) { _, _ in }

        mic.process(Self.loud)
        mic.finish()
        system.process(Self.loud)
        system.finish()

        let chunks = await Self.collect(funnel)
        #expect(chunks.map(\.side) == [.you, .them], "stop flushes each source's phrase in progress")
    }

    @Test func micIsMutedWhileSystemAudioPlays() async {
        let funnel = ChunkFunnel(producers: 2)
        let echo = EchoGate()
        let mic = ChunkSink(side: .you, funnel: funnel, echo: echo) { side, stats in
            #expect(stats.mutedBuffers == 10)
        }
        let system = ChunkSink(side: .them, funnel: funnel, echo: echo) { _, _ in }

        // System audio is playing; the mic hears it through the speakers.
        for _ in 0..<10 {
            system.process(Self.loud)
            mic.process(Self.loud)
        }
        mic.finish()
        system.finish()

        let chunks = await Self.collect(funnel)
        #expect(chunks.map(\.side) == [.them], "the mic's echo is not transcribed")
    }

    @Test func micIsNotMutedWithoutSystemAudio() async {
        let funnel = ChunkFunnel(producers: 2)
        let echo = EchoGate()
        let mic = ChunkSink(side: .you, funnel: funnel, echo: echo) { _, _ in }
        let system = ChunkSink(side: .them, funnel: funnel, echo: echo) { _, _ in }

        for _ in 0..<10 {
            system.process(Self.quiet)
            mic.process(Self.loud)
        }
        mic.finish()
        system.finish()

        #expect(await Self.collect(funnel).map(\.side) == [.you])
    }

    @Test func echoGateExpires() async throws {
        let gate = EchoGate()
        #expect(!gate.isActive)
        gate.markActive()
        #expect(gate.isActive)
        try await Task.sleep(for: EchoGate.window + .milliseconds(50))
        #expect(!gate.isActive)
    }
}
