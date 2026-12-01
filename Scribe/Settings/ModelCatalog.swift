import Foundation

/// Finds whisper models on disk.
enum ModelCatalog {
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "whisper-models", directoryHint: .isDirectory)
    static let preferredModelName = "ggml-large-v3-turbo.bin"

    struct Model: Identifiable, Hashable {
        let url: URL
        let size: Int64?

        var id: URL { url }

        /// "large-v3-turbo" for "ggml-large-v3-turbo.bin".
        var name: String {
            var name = url.deletingPathExtension().lastPathComponent
            if name.hasPrefix("ggml-") { name.removeFirst(5) }
            return name
        }

        var sizeDescription: String? {
            size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        }
    }

    /// Transcription models (`*.bin`) in `directory`, sorted by name. VAD
    /// models are left out: Silero files are `ggml-*.bin` too, but whisper
    /// can't transcribe with them.
    static func models(in directory: URL = defaultDirectory) -> [Model] {
        binFiles(in: directory)
            .filter { !isVADModel($0) }
            .map { url in
                let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                return Model(url: url, size: size.map(Int64.init))
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The Silero VAD model next to `model`, else in the default directory.
    /// Picks the highest version if there are several.
    static func vadModel(near model: URL?) -> URL? {
        let directories = [model?.deletingLastPathComponent(), defaultDirectory].compactMap(\.self)
        for directory in directories {
            let candidates = binFiles(in: directory).filter(isVADModel)
            if let best = candidates.max(by: {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }) {
                return best
            }
        }
        return nil
    }

    /// The model to use when none has been chosen: large-v3-turbo if
    /// present, else the first model found.
    static func defaultModel(in directory: URL = defaultDirectory) -> URL? {
        let preferred = directory.appending(path: preferredModelName)
        if FileManager.default.fileExists(atPath: preferred.path(percentEncoded: false)) { return preferred }
        return models(in: directory).first?.url
    }

    static func isVADModel(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.contains("silero") || name.contains("-vad")
    }

    private static func binFiles(in directory: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        return contents.filter { $0.pathExtension.lowercased() == "bin" }
    }
}
