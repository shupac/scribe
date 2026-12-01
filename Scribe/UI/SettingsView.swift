import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RecordingController.self) private var controller
    @State private var models: [ModelCatalog.Model] = []

    private var isRecording: Bool { controller.phase != .idle }

    var body: some View {
        Form {
            Section {
                modelPicker
                Button("Choose Model File…", action: chooseModel)
                LabeledContent("Voice detection") {
                    if let vad = ModelCatalog.vadModel(near: settings.effectiveModel) {
                        Text(vad.lastPathComponent)
                    } else {
                        Text("Silero model not found: silence may produce stray text")
                            .foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Transcription")
            } footer: {
                footer("Models are read from \(Self.display(ModelCatalog.defaultDirectory)). Larger models are more accurate but slower.")
            }
            .disabled(isRecording)

            Section {
                @Bindable var settings = settings
                Toggle("Mute my microphone while system audio plays", isOn: $settings.echoSuppression)
            } header: {
                Text("Recording")
            } footer: {
                footer("Keeps sound from your speakers from being transcribed as you. Turn off when using headphones, so you can talk over the other side.")
            }
            .disabled(isRecording)

            Section {
                LabeledContent("Save to") {
                    Text(Self.display(settings.outputDirectory ?? AppSettings.defaultOutputDirectory))
                        .truncationMode(.middle)
                        .lineLimit(1)
                        .help((settings.outputDirectory ?? AppSettings.defaultOutputDirectory).path(percentEncoded: false))
                }
                HStack {
                    Button("Choose Folder…", action: chooseFolder)
                    Button("Show in Finder", action: showFolder)
                    if settings.outputDirectory != nil {
                        Button("Use Default") { settings.outputDirectory = nil }
                    }
                }
                if outputFolderMissing {
                    Text("This folder isn't available, so transcripts go to \(Self.display(AppSettings.defaultOutputDirectory)).")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Transcripts")
            } footer: {
                footer("Each recording is saved as a .txt file named after the time it started.")
            }
            .disabled(isRecording)

            if isRecording {
                Text("Settings apply to the next recording.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: reloadModels)
    }

    private var modelPicker: some View {
        Picker("Model", selection: Binding(
            get: { settings.effectiveModel },
            set: { settings.modelURL = $0 })
        ) {
            if models.isEmpty {
                Text("No models found").tag(URL?.none)
            }
            ForEach(models) { model in
                Text([model.name, model.sizeDescription].compactMap(\.self).joined(separator: " · "))
                    .tag(Optional(model.url))
            }
        }
    }

    private var outputFolderMissing: Bool {
        guard let directory = settings.outputDirectory else { return false }
        return !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
    }

    private func footer(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    /// Lists the models folder plus the chosen model if it lives elsewhere.
    private func reloadModels() {
        var found = ModelCatalog.models()
        if let chosen = settings.effectiveModel, !found.contains(where: { $0.url == chosen }) {
            let size = try? chosen.resourceValues(forKeys: [.fileSizeKey]).fileSize
            found.append(ModelCatalog.Model(url: chosen, size: size.map(Int64.init)))
        }
        models = found
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.message = "Choose a whisper.cpp ggml model (.bin)"
        panel.allowedContentTypes = [.data]
        panel.allowsOtherFileTypes = true
        panel.directoryURL = settings.effectiveModel?.deletingLastPathComponent() ?? ModelCatalog.defaultDirectory
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if url.pathExtension.lowercased() != "bin" || ModelCatalog.isVADModel(url) {
                controller.errorMessage = "\(url.lastPathComponent) isn't a whisper transcription model."
                return
            }
            settings.modelURL = url
            reloadModels()
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose where Scribe saves transcripts"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = settings.outputDirectory ?? AppSettings.defaultOutputDirectory
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            settings.outputDirectory = url
        }
    }

    private func showFolder() {
        let directory = settings.outputDirectory ?? AppSettings.defaultOutputDirectory
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } else {
            NSSound.beep()
        }
    }

    /// "~/Documents/Scribe" rather than the full path.
    static func display(_ url: URL) -> String {
        (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }
}
