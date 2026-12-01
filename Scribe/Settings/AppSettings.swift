import Foundation
import Observation

/// User choices that persist across launches.
@MainActor @Observable
final class AppSettings {
    nonisolated static let defaultOutputDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Documents/Scribe", directoryHint: .isDirectory)

    private enum Key {
        static let model = "modelPath"
        static let outputDirectory = "outputDirectory"
        static let sources = "sources"
        static let echoSuppression = "echoSuppression"
    }

    /// Mute the mic while system audio plays, so speaker sound picked up
    /// by the mic isn't transcribed as "You". Off for headphones, where it
    /// would only drop your words when you talk over the other side.
    var echoSuppression: Bool {
        didSet { defaults.set(echoSuppression, forKey: Key.echoSuppression) }
    }

    /// What to record.
    var sources: AudioSources {
        didSet { defaults.set(sources.rawValue, forKey: Key.sources) }
    }

    /// The chosen model file, or nil for the default.
    var modelURL: URL? {
        didSet { defaults.set(modelURL?.path(percentEncoded: false), forKey: Key.model) }
    }

    /// The chosen transcript folder, or nil for the default.
    var outputDirectory: URL? {
        didSet { defaults.set(outputDirectory?.path(percentEncoded: false), forKey: Key.outputDirectory) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        echoSuppression = defaults.object(forKey: Key.echoSuppression) as? Bool ?? true
        sources = defaults.string(forKey: Key.sources).flatMap(AudioSources.init(rawValue:)) ?? .both
        modelURL = defaults.string(forKey: Key.model).map { URL(filePath: $0) }
        outputDirectory = defaults.string(forKey: Key.outputDirectory).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// The model that will be used: the chosen one if it still exists,
    /// otherwise the default.
    var effectiveModel: URL? {
        if let modelURL, FileManager.default.fileExists(atPath: modelURL.path(percentEncoded: false)) {
            return modelURL
        }
        return ModelCatalog.defaultModel()
    }

    func whisperConfig() throws -> WhisperConfig {
        guard let model = effectiveModel else {
            throw SettingsError.noModel(ModelCatalog.defaultDirectory.path(percentEncoded: false))
        }
        return WhisperConfig(
            modelPath: model.path(percentEncoded: false),
            vadModelPath: ModelCatalog.vadModel(near: model)?.path(percentEncoded: false))
    }
}

enum AudioSources: String, CaseIterable, Identifiable, Sendable {
    case microphone
    case system
    case both

    var id: Self { self }

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .system: "System Audio"
        case .both: "Microphone + System Audio"
        }
    }

    var sides: [Side] {
        switch self {
        case .microphone: [.you]
        case .system: [.them]
        case .both: [.you, .them]
        }
    }
}

enum SettingsError: LocalizedError {
    case noModel(String)

    var errorDescription: String? {
        switch self {
        case .noModel(let directory): "No whisper model found. Put a ggml model in \(directory) or choose one in Settings."
        }
    }
}

/// Where a recording's transcript goes.
struct OutputLocation: Equatable {
    let directory: URL
    /// The chosen folder was missing (e.g. an unplugged drive), so the
    /// default is used instead.
    let fellBack: Bool

    /// Uses `chosen` if it exists. A missing chosen folder is not created,
    /// since its drive may simply be unplugged; the default is used instead
    /// and created if needed.
    static func resolve(chosen: URL?, default fallback: URL = AppSettings.defaultOutputDirectory) throws -> OutputLocation {
        var isDirectory: ObjCBool = false
        if let chosen,
            FileManager.default.fileExists(atPath: chosen.path(percentEncoded: false), isDirectory: &isDirectory),
            isDirectory.boolValue
        {
            return OutputLocation(directory: chosen, fellBack: false)
        }
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return OutputLocation(directory: fallback, fellBack: chosen != nil)
    }
}
