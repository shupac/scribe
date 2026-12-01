import Foundation
import os
import whisper

private let log = Logger(subsystem: "local.scribe", category: "whisper")

/// How hard whisper works on a piece of audio.
enum Decoding: Sendable {
    /// Beam search: for text that is kept.
    case accurate
    /// Greedy, no temperature fallback: for drafts that are replaced soon.
    case fast
}

/// Turns 16 kHz mono audio into text. `prompt` is the text spoken just
/// before these samples ("" for none).
protocol Transcriber: Sendable {
    func transcribe(_ samples: [Float], prompt: String, decoding: Decoding) async throws -> [String]
}

extension Transcriber {
    func transcribe(_ samples: [Float], prompt: String) async throws -> [String] {
        try await transcribe(samples, prompt: prompt, decoding: .accurate)
    }
}

struct WhisperConfig: Sendable, Equatable {
    var modelPath: String
    /// Silero VAD model. With VAD, pure silence produces no segments.
    var vadModelPath: String?
    /// Fixed: with "auto", whisper "detected" Korean etc. in music and noise.
    var language = "en"
    var beamSize: Int32 = 5
    /// The GPU does the heavy lifting.
    var threads: Int32 = 4

    /// large-v3-turbo and Silero VAD from ~/whisper-models.
    static let `default` = WhisperConfig(
        modelPath: ModelCatalog.defaultDirectory.appending(path: ModelCatalog.preferredModelName)
            .path(percentEncoded: false),
        vadModelPath: ModelCatalog.vadModel(near: nil)?.path(percentEncoded: false))
}

enum WhisperError: LocalizedError {
    case modelNotFound(String)
    case loadFailed(String)
    case transcriptionFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .modelNotFound(let path): "Model not found at \(path)."
        case .loadFailed(let path): "Couldn't load the model at \(path)."
        case .transcriptionFailed(let code): "Transcription failed (whisper error \(code))."
        }
    }
}

/// Owns one whisper.cpp context.
///
/// `whisper_full` blocks for ~0.5 s per chunk, so every call runs on a
/// private serial queue: never on the main thread, and never tying up a
/// thread of Swift's cooperative pool.
final class WhisperTranscriber: Transcriber, @unchecked Sendable {
    private let context: OpaquePointer
    private let config: WhisperConfig
    private let queue = DispatchQueue(label: "local.scribe.whisper", qos: .userInitiated)

    /// Loads the model off the calling thread (large-v3-turbo is 1.6 GB).
    static func load(_ config: WhisperConfig) async throws -> WhisperTranscriber {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try WhisperTranscriber(config) })
            }
        }
    }

    private init(_ config: WhisperConfig) throws {
        Self.routeLogs()
        for path in [config.modelPath, config.vadModelPath].compactMap(\.self)
        where !FileManager.default.fileExists(atPath: path) {
            throw WhisperError.modelNotFound(path)
        }

        var params = whisper_context_default_params()
        params.use_gpu = true
        params.flash_attn = true
        let start = ContinuousClock.now
        guard let context = whisper_init_from_file_with_params(config.modelPath, params) else {
            throw WhisperError.loadFailed(config.modelPath)
        }
        log.info("Loaded \(config.modelPath, privacy: .public) in \(ContinuousClock.now - start)")
        self.context = context
        self.config = config
    }

    deinit {
        whisper_free(context)
    }

    func transcribe(_ samples: [Float], prompt: String, decoding: Decoding) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.run(samples, prompt: prompt, decoding: decoding) })
            }
        }
    }

    private func run(_ samples: [Float], prompt: String, decoding: Decoding) throws -> [String] {
        guard !samples.isEmpty else { return [] }

        var params: whisper_full_params
        switch decoding {
        case .accurate:
            // The strategy must be beam search: under greedy, beam_size is ignored.
            params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
            params.beam_search.beam_size = config.beamSize
        case .fast:
            params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            params.greedy.best_of = 1
            params.temperature_inc = 0 // no slow retries at higher temperature
        }
        params.n_threads = config.threads
        params.no_context = true // context comes only from our clean prompt
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.vad = config.vadModelPath != nil

        let start = ContinuousClock.now
        let code = config.language.withCString { language in
            withOptionalCString(prompt.isEmpty ? nil : prompt) { prompt in
                withOptionalCString(config.vadModelPath) { vadModel in
                    params.language = language
                    params.initial_prompt = prompt
                    params.vad_model_path = vadModel
                    return samples.withUnsafeBufferPointer { buffer in
                        whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
                    }
                }
            }
        }
        guard code == 0 else { throw WhisperError.transcriptionFailed(code) }

        let segments = (0..<whisper_full_n_segments(context)).compactMap { index in
            whisper_full_get_segment_text(context, index).map { String(cString: $0) }
        }
        log.debug("Transcribed \(samples.count) samples in \(ContinuousClock.now - start)")
        return segments
    }

    /// Sends whisper.cpp's own logging (very chatty on stderr) to the
    /// unified log: warnings and errors only.
    private static func routeLogs() {
        whisper_log_set({ level, text, _ in
            guard let text, level == GGML_LOG_LEVEL_WARN || level == GGML_LOG_LEVEL_ERROR else { return }
            let message = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            Logger(subsystem: "local.scribe", category: "whisper.cpp").warning("\(message, privacy: .public)")
        }, nil)
    }
}

private func withOptionalCString<R>(_ string: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
    guard let string else { return body(nil) }
    return string.withCString { body($0) }
}
