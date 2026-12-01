import Foundation
import os

/// Peak level of one source between reads. The capture thread calls
/// `observe` for every buffer; the UI calls `take` on a timer.
final class LevelMeter: Sendable {
    private let peak = OSAllocatedUnfairLock<Float>(initialState: 0)

    func observe(_ level: Float) {
        peak.withLock { $0 = max($0, level) }
    }

    /// Returns the peak since the last call and resets it.
    func take() -> Float {
        peak.withLock { value in
            defer { value = 0 }
            return value
        }
    }
}

/// End-of-recording summary for one source, logged on stop. It makes
/// "nothing was transcribed" diagnosable in one try.
struct CaptureStats: Sendable, CustomStringConvertible {
    var buffers = 0
    var loudBuffers = 0
    /// Buffers of exact zeros: the built-in mic does this with the lid
    /// closed, and so does a binary that lost its mic permission.
    var zeroBuffers = 0
    /// Mic buffers muted as echo of system audio.
    var mutedBuffers = 0
    var peak: Float = 0
    var chunksSent = 0
    var threshold: Float = 0

    /// `samples` is the buffer as captured, before any muting.
    mutating func observe(_ samples: [Float], level: Float, muted: Bool = false) {
        buffers += 1
        if level >= threshold { loudBuffers += 1 }
        if level == 0, samples.allSatisfy({ $0 == 0 }) { zeroBuffers += 1 }
        if muted { mutedBuffers += 1 }
        peak = max(peak, level)
    }

    var description: String {
        String(
            format: "%d buffers, %d above threshold, %d all-zero, %d muted as echo, peak level %.4f (threshold %.4f), %d chunks sent",
            buffers, loudBuffers, zeroBuffers, mutedBuffers, peak, threshold, chunksSent)
    }

    /// True when the device delivered nothing but digital silence.
    var onlyZeros: Bool { buffers > 0 && zeroBuffers == buffers }
}
