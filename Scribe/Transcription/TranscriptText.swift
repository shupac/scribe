import Foundation

/// Cleans whisper output before it is shown, stored, or reused as context.
enum TranscriptText {
    /// Removes non-speech annotations ([BLANK_AUDIO], [silence], (text
    /// chimes), ♪) and extra whitespace. Returns "" if no letters or digits
    /// are left, e.g. for a lone "." or "-".
    static func clean(_ text: String) -> String {
        let stripped = text.replacing(/\[[^\]]*\]|\([^)]*\)|[♪♫]+/, with: " ")
        let collapsed = stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.contains { $0.isLetter || $0.isNumber } ? collapsed : ""
    }

    /// Joins whisper's segments for one chunk into one clean line.
    static func join(_ segments: [String]) -> String {
        segments.map(clean).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The last `maxLength` characters of `text`, starting at a word
    /// boundary when it has to cut.
    static func tail(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let suffix = text.suffix(maxLength)
        guard let space = suffix.firstIndex(of: " ") else { return String(suffix) }
        return String(suffix[suffix.index(after: space)...])
    }
}

/// The recent transcript of each side, passed to whisper as its initial
/// prompt so wording stays consistent across chunk cuts.
struct PromptContext {
    /// Whisper keeps at most ~224 prompt tokens; this is comfortably above
    /// that while keeping the most recent words.
    static let maxLength = 600
    /// After this much quiet, old text is more likely to cause repeated or
    /// invented words than to help, so it is dropped.
    static let maxGap: TimeInterval = 10

    private var recent: [Side: (text: String, end: TimeInterval)] = [:]

    /// The prompt for a chunk of `side` starting at `start`.
    func prompt(for side: Side, at start: TimeInterval) -> String {
        guard let previous = recent[side], start - previous.end <= Self.maxGap else { return "" }
        return previous.text
    }

    /// Records clean text for a chunk. Never pass annotations: feeding them
    /// back makes whisper produce more of them.
    mutating func record(_ text: String, side: Side, start: TimeInterval, end: TimeInterval) {
        let previous = prompt(for: side, at: start)
        let combined = previous.isEmpty ? text : previous + " " + text
        recent[side] = (TranscriptText.tail(combined, maxLength: Self.maxLength), end)
    }

    /// Replaces `side`'s context with `other`'s, e.g. after a turn's text
    /// was corrected.
    mutating func copy(_ side: Side, from other: PromptContext) {
        recent[side] = other.recent[side]
    }
}
