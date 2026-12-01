import AppKit
import SwiftUI

@main
struct ScribeApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        let controller = appDelegate.controller
        let settings = appDelegate.settings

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

/// Owns the app's state, and keeps Quit from losing the last words.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings: AppSettings
    let controller: RecordingController

    override init() {
        settings = AppSettings()
        controller = RecordingController(settings: settings)
        super.init()
    }

    /// Quitting mid-recording stops capture, waits for the queued audio to
    /// be transcribed and written, then quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller.phase != .idle else { return .terminateNow }
        controller.finishThenQuit()
        return .terminateLater
    }
}
