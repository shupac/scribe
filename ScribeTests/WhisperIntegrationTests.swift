import Foundation
import Testing
@testable import Scribe

private let jfkSample = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Vendor/whisper.cpp/samples/jfk.wav")

private let modelsAvailable = WhisperConfig.default.vadModelPath != nil
    && [WhisperConfig.default.modelPath, jfkSample.path(percentEncoded: false)]
        .allSatisfy(FileManager.default.fileExists(atPath:))

/// Runs the real models from ~/whisper-models on whisper.cpp's JFK sample.
/// Skipped when the models or the vendored sample are missing.
@Suite(.serialized, .enabled(if: modelsAvailable, "needs ~/whisper-models and Vendor/whisper.cpp"))
struct WhisperIntegrationTests {
    static let config = WhisperConfig.default
    static let sample = jfkSample

    @Test func transcribesSpeech() async throws {
        let whisper = try await WhisperTranscriber.load(Self.config)
        let samples = try Self.readWAV16kMono(Self.sample)

        let start = ContinuousClock.now
        let text = TranscriptText.join(try await whisper.transcribe(samples, prompt: ""))
        print("jfk.wav (\(samples.count / 16_000) s) in \(ContinuousClock.now - start): \(text)")

        #expect(text.lowercased().contains("ask not what your country can do for you"))
    }

    @Test func silenceProducesNoText() async throws {
        let whisper = try await WhisperTranscriber.load(Self.config)
        let segments = try await whisper.transcribe([Float](repeating: 0, count: 3 * 16_000), prompt: "")
        #expect(TranscriptText.join(segments).isEmpty)
    }

    /// Reads a canonical 16-bit PCM, 16 kHz mono WAV file.
    static func readWAV16kMono(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        try #require(data.count > 44 && data.prefix(4) == Data("RIFF".utf8))
        let channels = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 22, as: UInt16.self) }
        let rate = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) }
        try #require(channels == 1 && rate == 16_000)
        return data.dropFirst(44).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32_768 }
        }
    }
}
