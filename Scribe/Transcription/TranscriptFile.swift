import Foundation
import os

private let log = Logger(subsystem: "local.scribe", category: "transcript")

/// The `.txt` transcript of one recording. Only final text is written, one
/// line per chunk as soon as it arrives:
///
///     [Microphone] [00:30 → 00:35] text
///
/// Writes happen on a private queue, never on the main thread.
final class TranscriptFile: @unchecked Sendable {
    let url: URL

    private let handle: FileHandle
    private let queue = DispatchQueue(label: "local.scribe.transcript", qos: .utility)
    private let onError: @Sendable (Error) -> Void
    private var failed = false // owned by `queue`

    /// Creates `transcript_YYYY-MM-DD_HH-MM-SS.txt` in `directory`.
    static func create(
        in directory: URL, date: Date = .now, onError: @escaping @Sendable (Error) -> Void = { _ in }
    ) throws -> TranscriptFile {
        let base = filename(for: date)
        var url = directory.appending(path: base + ".txt")
        var suffix = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = directory.appending(path: "\(base)-\(suffix).txt")
            suffix += 1
        }
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path(percentEncoded: false)])
        }
        let handle = try FileHandle(forWritingTo: url)
        log.info("Transcript: \(url.path(percentEncoded: false), privacy: .public)")
        return TranscriptFile(url: url, handle: handle, onError: onError)
    }

    private init(url: URL, handle: FileHandle, onError: @escaping @Sendable (Error) -> Void) {
        self.url = url
        self.handle = handle
        self.onError = onError
    }

    func append(_ segment: TranscriptSegment) {
        let data = Data((Self.line(for: segment) + "\n\n").utf8)
        queue.async { [self] in
            guard !failed else { return }
            do {
                try handle.write(contentsOf: data)
            } catch {
                failed = true
                log.error("Writing transcript failed: \(error.localizedDescription, privacy: .public)")
                onError(error)
            }
        }
    }

    /// Closes the file after every pending write.
    func close() {
        queue.async { [handle] in try? handle.close() }
    }

    static func line(for segment: TranscriptSegment) -> String {
        "[\(label(for: segment.side))] [\(timestamp(segment.start)) → \(timestamp(segment.end))] \(segment.text)"
    }

    static func label(for side: Side) -> String {
        switch side {
        case .you: "Microphone"
        case .them: "System Audio"
        }
    }

    /// "MM:SS"; minutes keep counting past an hour ("61:30").
    static func timestamp(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func filename(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "transcript_" + formatter.string(from: date)
    }
}
