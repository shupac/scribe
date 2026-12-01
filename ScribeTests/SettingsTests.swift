import Foundation
import Testing
@testable import Scribe

/// A fresh temporary directory, removed when the test ends.
final class TemporaryDirectory {
    let url = FileManager.default.temporaryDirectory.appending(path: "ScribeTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func touch(_ name: String) -> URL {
        let file = url.appending(path: name)
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data("x".utf8))
        return file
    }
}

struct ModelCatalogTests {
    @Test func listsTranscriptionModelsButNotVADModels() throws {
        let dir = try TemporaryDirectory()
        dir.touch("ggml-small.bin")
        dir.touch("ggml-large-v3-turbo.bin")
        dir.touch("ggml-silero-v6.2.0.bin")
        dir.touch("notes.txt")

        let models = ModelCatalog.models(in: dir.url)
        #expect(models.map(\.name) == ["large-v3-turbo", "small"])
    }

    @Test func picksNewestSileroModel() throws {
        let dir = try TemporaryDirectory()
        let model = dir.touch("ggml-small.bin")
        dir.touch("ggml-silero-v5.1.2.bin")
        dir.touch("ggml-silero-v6.2.0.bin")

        #expect(ModelCatalog.vadModel(near: model)?.lastPathComponent == "ggml-silero-v6.2.0.bin")
    }

    @Test func defaultPrefersLargeV3Turbo() throws {
        let dir = try TemporaryDirectory()
        dir.touch("ggml-base.bin")
        #expect(ModelCatalog.defaultModel(in: dir.url)?.lastPathComponent == "ggml-base.bin")
        dir.touch("ggml-large-v3-turbo.bin")
        #expect(ModelCatalog.defaultModel(in: dir.url)?.lastPathComponent == "ggml-large-v3-turbo.bin")
    }
}

@MainActor
struct AppSettingsTests {
    @Test func remembersChoicesAcrossLaunches() throws {
        let suite = "ScribeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppSettings(defaults: defaults)
        #expect(first.modelURL == nil && first.outputDirectory == nil)
        first.modelURL = URL(filePath: "/models/ggml-small.bin")
        first.outputDirectory = URL(filePath: "/Volumes/Notes/Transcripts", directoryHint: .isDirectory)

        let second = AppSettings(defaults: defaults)
        #expect(second.modelURL?.path(percentEncoded: false) == "/models/ggml-small.bin")
        #expect(second.outputDirectory?.path(percentEncoded: false) == "/Volumes/Notes/Transcripts/")

        second.outputDirectory = nil
        #expect(AppSettings(defaults: defaults).outputDirectory == nil)
    }

    @Test func missingChosenModelFallsBackToDefault() throws {
        let suite = "ScribeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.modelURL = URL(filePath: "/nowhere/ggml-gone.bin")
        #expect(settings.effectiveModel == ModelCatalog.defaultModel())
    }
}

struct OutputLocationTests {
    @Test func usesChosenFolderWhenPresent() throws {
        let chosen = try TemporaryDirectory()
        let fallback = try TemporaryDirectory()
        let location = try OutputLocation.resolve(chosen: chosen.url, default: fallback.url)
        #expect(location == OutputLocation(directory: chosen.url, fellBack: false))
    }

    @Test func missingChosenFolderFallsBackWithoutCreatingIt() throws {
        let root = try TemporaryDirectory()
        let unplugged = root.url.appending(path: "Unplugged Drive/Transcripts")
        let fallback = root.url.appending(path: "Default")

        let location = try OutputLocation.resolve(chosen: unplugged, default: fallback)
        #expect(location == OutputLocation(directory: fallback, fellBack: true))
        #expect(FileManager.default.fileExists(atPath: fallback.path(percentEncoded: false)), "default is created")
        #expect(!FileManager.default.fileExists(atPath: unplugged.path(percentEncoded: false)), "chosen is not")
    }

    @Test func noChoiceUsesDefaultWithoutNotice() throws {
        let root = try TemporaryDirectory()
        let location = try OutputLocation.resolve(chosen: nil, default: root.url.appending(path: "Default"))
        #expect(!location.fellBack)
    }
}

struct TranscriptFileTests {
    @Test func formatsLines() {
        let segment = TranscriptSegment(side: .you, start: 30, end: 35.4, text: "hello world")
        #expect(TranscriptFile.line(for: segment) == "[Microphone] [00:30 → 00:35] hello world")
        let them = TranscriptSegment(side: .them, start: 3690, end: 3695, text: "hi")
        #expect(TranscriptFile.line(for: them) == "[System Audio] [61:30 → 61:35] hi")
    }

    @Test func writesEachSegmentAndNeverOverwrites() async throws {
        let dir = try TemporaryDirectory()
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        let first = try TranscriptFile.create(in: dir.url, date: date)
        first.append(TranscriptSegment(side: .you, start: 0, end: 2, text: "first"))
        first.append(TranscriptSegment(side: .them, start: 2, end: 4, text: "second"))
        first.close()

        let second = try TranscriptFile.create(in: dir.url, date: date)
        second.close()
        #expect(second.url != first.url, "same start second gets a new name")
        #expect(second.url.lastPathComponent.hasSuffix("-2.txt"))
        #expect(first.url.lastPathComponent.hasPrefix("transcript_"))

        // Writes are asynchronous; wait for them to land.
        var text = ""
        for _ in 0..<50 {
            text = try String(contentsOf: first.url, encoding: .utf8)
            if text.contains("second") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(text == "[Microphone] [00:00 → 00:02] first\n\n[System Audio] [00:02 → 00:04] second\n\n")
    }
}
