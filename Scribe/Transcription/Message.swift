import Foundation

/// Who is speaking. Scribe only tells the two audio sources apart; it does
/// not separate speakers within a source.
enum Side: Sendable, Hashable {
    /// The microphone.
    case you
    /// System audio (phase 2).
    case them
}

/// One bubble in the chat. Phases 3–4 update `text` and `state` in place,
/// so the UI keys bubbles by `id`.
struct Message: Identifiable, Sendable, Equatable {
    enum State: Sendable, Equatable {
        /// Provisional text that may still change (phase 4).
        case draft
        /// Final text; the only kind written to the transcript file.
        case final
    }

    let id: UUID
    let side: Side
    /// Seconds from the start of the recording.
    var start: TimeInterval
    var end: TimeInterval
    var text: String
    var state: State

    init(_ segment: TranscriptSegment) {
        id = UUID()
        side = segment.side
        start = segment.start
        end = segment.end
        text = segment.text
        state = .final
    }
}

/// The clean text of one transcribed chunk.
struct TranscriptSegment: Sendable, Equatable {
    let side: Side
    let start: TimeInterval
    let end: TimeInterval
    let text: String
}
