import Foundation
import Accelerate

/// Whisper's fixed input format: 16 kHz mono Float32.
enum WhisperAudio {
    static let sampleRate: Double = 16_000
}

/// A stretch of audio from one source, ready for whisper.
struct AudioChunk: Sendable, Equatable {
    let side: Side
    /// 16 kHz mono samples.
    let samples: [Float]
    /// Seconds from the start of the recording. Used instead of whisper's
    /// own timestamps, which are unreliable on short or near-silent clips.
    let start: TimeInterval
    /// The turn this audio belongs to; one chat bubble per turn.
    let turn: UUID
    /// The phrase this audio belongs to; a draft and its chunk share it.
    let phrase: UUID

    init(side: Side, samples: [Float], start: TimeInterval, turn: UUID = UUID(), phrase: UUID = UUID()) {
        self.side = side
        self.samples = samples
        self.start = start
        self.turn = turn
        self.phrase = phrase
    }

    var duration: TimeInterval { Double(samples.count) / WhisperAudio.sampleRate }
    var end: TimeInterval { start + duration }
}

enum AudioMath {
    static func rms(_ samples: [Float]) -> Float {
        samples.isEmpty ? 0 : vDSP.rootMeanSquare(samples)
    }
}
