import Foundation

/// Who is speaking. Scribe only tells the two audio sources apart; it does
/// not separate speakers within a source.
enum Side: Sendable, Hashable {
    /// The microphone.
    case you
    /// System audio.
    case them
}

/// One bubble in the chat: one turn of one side. Its text firms up in
/// place: draft → confirmed phrases → final re-transcription of the turn.
struct Message: Identifiable, Sendable, Equatable {
    enum State: Sendable, Equatable {
        /// The turn is still going or awaiting re-transcription.
        case live
        /// Final text; the only kind written to the transcript file.
        case final
    }

    /// The turn's ID.
    let id: UUID
    let side: Side
    /// Seconds from the start of the recording.
    var start: TimeInterval
    var end: TimeInterval
    /// Text that is settled for now (finished phrases, or the final text).
    var confirmed: String
    /// Provisional text for the phrase in progress, shown dimmed.
    var draft: String
    var state: State

    var text: String {
        [confirmed, draft].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The text of one finished turn.
struct TranscriptSegment: Sendable, Equatable {
    let side: Side
    let start: TimeInterval
    let end: TimeInterval
    let text: String
}

/// The chat of one recording, built from pipeline events.
struct Transcript: Equatable {
    private(set) var messages: [Message] = []

    /// Applies an event. Returns the finished segment when a turn becomes
    /// final, for the transcript file.
    @discardableResult
    mutating func apply(_ event: TranscriptEvent) -> TranscriptSegment? {
        switch event {
        case let .draft(turn, side, start, text):
            update(turn, side: side, start: start) { $0.draft = text }

        case let .chunk(turn, side, start, end, text):
            guard !text.isEmpty || index(of: turn) != nil else { return nil }
            update(turn, side: side, start: start) { message in
                if !text.isEmpty {
                    message.confirmed = message.confirmed.isEmpty ? text : message.confirmed + " " + text
                }
                message.draft = ""
                message.end = max(message.end, end)
            }

        case let .final(turn, segment):
            guard !segment.text.isEmpty else {
                if let index = index(of: turn) { messages.remove(at: index) }
                return nil
            }
            update(turn, side: segment.side, start: segment.start) { message in
                message.start = segment.start
                message.end = segment.end
                message.confirmed = segment.text
                message.draft = ""
                message.state = .final
            }
            return segment
        }
        return nil
    }

    private func index(of turn: UUID) -> Int? {
        messages.lastIndex { $0.id == turn }
    }

    /// Updates the turn's bubble, creating it in spoken order if needed.
    /// (Sources are transcribed in arrival order, so one side's turn can
    /// show up after a later turn of the other side.)
    private mutating func update(_ turn: UUID, side: Side, start: TimeInterval, _ change: (inout Message) -> Void) {
        if let index = index(of: turn) {
            change(&messages[index])
            return
        }
        var message = Message(
            id: turn, side: side, start: start, end: start, confirmed: "", draft: "", state: .live)
        change(&message)
        let index = messages.lastIndex { $0.start <= message.start }.map { $0 + 1 } ?? 0
        messages.insert(message, at: index)
    }
}
