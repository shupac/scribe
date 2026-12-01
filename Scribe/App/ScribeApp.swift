import SwiftUI

@main
struct ScribeApp: App {
    @State private var settings: AppSettings
    @State private var controller: RecordingController

    init() {
        let settings = AppSettings()
        _settings = State(initialValue: settings)
        _controller = State(initialValue: RecordingController(settings: settings))
    }

    var body: some Scene {
        Window("Scribe", id: "main") {
            ContentView()
                .environment(controller)
                .environment(settings)
        }
        .defaultSize(width: 520, height: 640)
        .commands {
            CommandMenu("Recording") {
                Button(controller.phase == .idle ? "Start Recording" : "Stop Recording") {
                    controller.toggleRecording()
                }
                .keyboardShortcut("r")
                .disabled(controller.phase == .starting || controller.phase == .stopping)

                Button("Clear Transcript") { controller.clear() }
                    .keyboardShortcut("k")
                    .disabled(controller.messages.isEmpty || controller.phase != .idle)
            }
        }

        Settings {
            SettingsView()
                .environment(controller)
                .environment(settings)
        }
    }
}
