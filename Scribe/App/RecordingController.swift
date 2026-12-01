import AppKit
import AVFoundation
import Observation
import os

private let log = Logger(subsystem: "local.scribe", category: "recording")

/// Owns a recording session and the chat it produces.
///
/// Main-thread rule: handlers here only start and signal work. `stop()`
/// ends capture and returns at once; the session task finishes on its own
/// once the queued audio is transcribed.
@MainActor @Observable
final class RecordingController {
    enum Phase: Equatable {
        case idle
        case starting
        case recording
        /// Capture has ended; queued audio is still being transcribed.
        case stopping
    }

    private(set) var phase: Phase = .idle
    private(set) var transcript = Transcript()
    var messages: [Message] { transcript.messages }
    /// Levels for the meters, 0…1 on a perceptual scale.
    private(set) var levels: [Side: Float] = [:]
    /// The sources of the current or last recording.
    private(set) var recordingSides: [Side] = []
    private(set) var deviceNames: [Side: String] = [:]
    var deviceName: String? {
        let names = recordingSides.compactMap { deviceNames[$0] }
        return names.isEmpty ? nil : names.joined(separator: " + ")
    }
    /// Quit was requested while recording; the app quits once the queued
    /// audio is transcribed and written.
    private(set) var isQuitting = false
    /// The transcript file of the current or last recording.
    private(set) var transcriptURL: URL?
    var errorMessage: String?
    /// Non-error information, e.g. that the default folder was used.
    private(set) var notice: String?

    let settings: AppSettings
    private var captures: [any AudioCapture] = []
    /// Loaded on first use and kept for later recordings with the same model.
    private var transcriber: (config: WhisperConfig, task: Task<WhisperTranscriber, Error>)?

    init(settings: AppSettings) {
        self.settings = settings
    }

    func toggleRecording() {
        switch phase {
        case .idle: start()
        case .recording: stop()
        case .starting, .stopping: break
        }
    }

    func clear() {
        transcript = Transcript()
    }

    /// Called when the app is asked to quit during a recording: stops
    /// capture, lets transcription finish, then quits.
    func finishThenQuit() {
        isQuitting = true
        if phase == .recording { stop() }
    }

    func start() {
        guard phase == .idle else { return }
        phase = .starting
        // Each recording gets its own chat; the last one stays on screen
        // after Stop until the next Record.
        transcript = Transcript()
        transcriptURL = nil
        deviceNames = [:]
        errorMessage = nil
        notice = nil
        Task { await runSession() }
    }

    func stop() {
        guard phase == .recording else { return }
        phase = .stopping
        captures.forEach { $0.stop() }
    }

    private func runSession() async {
        defer {
            captures = []
            levels = [:]
            phase = .idle
            if isQuitting { NSApp.reply(toApplicationShouldTerminate: true) }
        }

        let sides = settings.sources.sides
        recordingSides = sides
        if sides.contains(.you), !(await Self.microphoneAccess()) {
            errorMessage = "Scribe can't use the microphone. Allow it in System Settings › Privacy & Security › Microphone."
            return
        }

        let config: WhisperConfig
        do {
            config = try settings.whisperConfig()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if config.vadModelPath == nil {
            log.warning("No Silero VAD model found; silence may produce stray text")
        }

        // File-system work (a slow or vanished drive) stays off the main thread.
        let chosenDirectory = settings.outputDirectory
        let file: TranscriptFile
        let location: OutputLocation
        do {
            (file, location) = try await Task.detached {
                let location = try OutputLocation.resolve(chosen: chosenDirectory)
                let file = try TranscriptFile.create(in: location.directory) { error in
                    Task { @MainActor [weak self] in
                        self?.errorMessage = "Couldn't write the transcript: \(error.localizedDescription)"
                    }
                }
                return (file, location)
            }.value
        } catch {
            errorMessage = "Couldn't create the transcript file: \(error.localizedDescription)"
            return
        }
        defer { file.close() }
        transcriptURL = file.url
        if location.fellBack, let chosenDirectory {
            notice = "\(chosenDirectory.lastPathComponent) wasn't found, so the transcript is in \(location.directory.lastPathComponent)."
        }

        let transcriber = loadTranscriber(config)
        let funnel = ChunkFunnel(producers: sides.count)
        // Echo suppression only matters when both sources are recorded.
        let echo = sides.count > 1 && settings.echoSuppression ? EchoGate() : nil
        let captures: [any AudioCapture] = sides.map { side in
            let sink = ChunkSink(side: side, funnel: funnel, echo: echo) { side, stats in
                Task { @MainActor [weak self] in self?.report(stats, for: side) }
            }
            switch side {
            case .you:
                return MicrophoneCapture(sink: sink) { name in
                    Task { @MainActor [weak self] in self?.deviceNames[.you] = name }
                }
            case .them: return SystemAudioCapture(sink: sink)
            }
        }

        for (index, capture) in captures.enumerated() {
            do {
                deviceNames[capture.sink.side] = try capture.start()
            } catch {
                errorMessage = error.localizedDescription
                captures[..<index].forEach { $0.stop() }
                return
            }
        }
        self.captures = captures
        phase = .recording
        if isQuitting { stop() }

        let meters = Task { [weak self, meters = captures.map { ($0.sink.side, $0.sink.meter) }] in
            while !Task.isCancelled {
                for (side, meter) in meters { self?.updateLevel(meter.take(), for: side) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { meters.cancel() }

        let events = TranscriptionPipeline.run(events: funnel.events) { try await transcriber.value }
        do {
            for try await event in events {
                // Only final text goes to the file.
                if let segment = transcript.apply(event) { file.append(segment) }
            }
        } catch {
            log.error("Session ended: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
            self.transcriber = nil // retry the load next time
            captures.forEach { $0.stop() }
        }
    }

    private func report(_ stats: CaptureStats, for side: Side) {
        switch side {
        case .you where stats.onlyZeros:
            errorMessage = "The microphone sent only silence. If the lid is closed, choose another input in System Settings › Sound."
        case .them where stats.peak == 0:
            notice = "No system audio was heard. If something was playing, allow Scribe under System Settings › Privacy & Security › Screen & System Audio Recording."
        default:
            break
        }
    }

    private func loadTranscriber(_ config: WhisperConfig) -> Task<WhisperTranscriber, Error> {
        if let transcriber, transcriber.config == config { return transcriber.task }
        // A different model: the old context is freed once nothing uses it.
        let task = Task.detached { try await WhisperTranscriber.load(config) }
        transcriber = (config, task)
        return task
    }

    private func updateLevel(_ rms: Float, for side: Side) {
        // Map RMS to 0…1 over -60…0 dBFS, with a quick attack and slow decay.
        let db = 20 * log10(max(rms, 1e-6))
        let target = min(max((db + 60) / 60, 0), 1)
        let current = levels[side] ?? 0
        levels[side] = target > current ? target : current * 0.85 + target * 0.15
    }

    private static func microphoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }
}
