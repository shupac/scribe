import Testing
@testable import Scribe

struct TranscriptTextTests {
    @Test(arguments: [
        ("[BLANK_AUDIO]", ""),
        ("[silence]", ""),
        (" .", ""),
        ("- ", ""),
        ("(text chimes)", ""),
        ("♪ ♪", ""),
        ("[BLANK_AUDIO] Yeah, what I'm seeing.", "Yeah, what I'm seeing."),
        ("As a text file and it's. [BLANK_AUDIO]", "As a text file and it's."),
        ("[BLANK_AUDIO] Okay. [BLANK_AUDIO]", "Okay."),
        ("  plain   speech  ", "plain speech"),
        ("Great.", "Great."),
        ("Call 911.", "Call 911."),
    ])
    func clean(input: String, expected: String) {
        #expect(TranscriptText.clean(input) == expected)
    }

    @Test func joinDropsAnnotationOnlySegments() {
        #expect(TranscriptText.join([" hello", "[BLANK_AUDIO]", "world "]) == "hello world")
        #expect(TranscriptText.join(["[silence]", "."]) == "")
        #expect(TranscriptText.join([]) == "")
    }

    @Test func tailCutsAtWordBoundary() {
        #expect(TranscriptText.tail("short", maxLength: 10) == "short")
        #expect(TranscriptText.tail("one two three four five", maxLength: 10) == "four five")
    }
}

struct PromptContextTests {
    @Test func keepsContextPerSideAndDropsItAfterLongGap() {
        var context = PromptContext()
        #expect(context.prompt(for: .you, at: 0) == "")

        context.record("hello", side: .you, start: 0, end: 2)
        #expect(context.prompt(for: .you, at: 3) == "hello")
        #expect(context.prompt(for: .them, at: 3) == "", "each side has its own context")
        #expect(context.prompt(for: .you, at: 2 + PromptContext.maxGap + 1) == "", "stale after a long gap")

        context.record("there", side: .you, start: 3, end: 5)
        #expect(context.prompt(for: .you, at: 6) == "hello there")

        context.record("fresh", side: .you, start: 60, end: 62)
        #expect(context.prompt(for: .you, at: 63) == "fresh", "old text is not carried over a long gap")
    }

    @Test func boundsContextLength() {
        var context = PromptContext()
        let words = Array(repeating: "word", count: 400).joined(separator: " ")
        context.record(words, side: .you, start: 0, end: 1)
        #expect(context.prompt(for: .you, at: 1).count <= PromptContext.maxLength)
    }
}
