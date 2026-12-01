import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(RecordingController.self) private var controller

    var body: some View {
        VStack(spacing: 0) {
            TranscriptView(messages: controller.messages, isRecording: controller.phase != .idle)
            Divider()
            ControlBar()
        }
        .frame(minWidth: 380, minHeight: 300)
    }
}

private struct TranscriptView: View {
    let messages: [Message]
    let isRecording: Bool

    var body: some View {
        if messages.isEmpty, isRecording {
            ContentUnavailableView(
                "Listening…",
                systemImage: "waveform",
                description: Text("Text appears a moment after each pause."))
        } else if messages.isEmpty {
            ContentUnavailableView(
                "No transcript yet",
                systemImage: "waveform",
                description: Text("Press Record (⌘R) and start talking."))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(messages) { MessageBubble(message: $0) }
                    }
                    .padding(16)
                }
                // Follow new bubbles and the latest bubble's growing text.
                .onChange(of: messages.last.map { [$0.id.uuidString, $0.text] }) { _, last in
                    guard let id = messages.last?.id, last != nil else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onAppear {
                    if let last = messages.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
        }
    }
}

private struct MessageBubble: View {
    let message: Message

    private var isYou: Bool { message.side == .you }

    var body: some View {
        HStack {
            if isYou { Spacer(minLength: 48) }
            Text(styledText)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(isYou ? Color.white : Color.primary)
                .background(
                    isYou ? Color.accentColor : Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .animation(.easeOut(duration: 0.15), value: message.text)
                .accessibilityLabel("\(isYou ? "You" : "Them"): \(message.text)")
            if !isYou { Spacer(minLength: 48) }
        }
        .id(message.id)
    }

    /// Settled text in full color, then the draft of the phrase in
    /// progress dimmed, so text visibly firms up.
    private var styledText: AttributedString {
        let color: Color = isYou ? .white : .primary
        var confirmed = AttributedString(message.confirmed)
        confirmed.foregroundColor = color
        guard !message.draft.isEmpty else { return confirmed }
        var draft = AttributedString((message.confirmed.isEmpty ? "" : " ") + message.draft)
        draft.foregroundColor = color.opacity(0.55)
        return confirmed + draft
    }
}

private struct ControlBar: View {
    @Environment(RecordingController.self) private var controller
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 12) {
            Button(action: controller.toggleRecording) {
                Label(buttonTitle, systemImage: isActive ? "stop.fill" : "record.circle")
                    .frame(minWidth: 72)
            }
            .controlSize(.large)
            .tint(isActive ? .red : nil)
            .buttonStyle(.borderedProminent)
            .disabled(controller.phase == .starting || controller.phase == .stopping)

            @Bindable var settings = settings
            Picker("Record", selection: $settings.sources) {
                ForEach(AudioSources.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(controller.phase != .idle)
            .help("What to record")

            VStack(alignment: .leading, spacing: 4) {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(controller.errorMessage == nil ? Color.secondary : Color.red)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if controller.phase == .recording {
                    ForEach(controller.recordingSides, id: \.self) { side in
                        LevelBar(side: side, level: controller.levels[side] ?? 0)
                    }
                }
                if let notice = controller.notice {
                    Text(notice).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            if let url = controller.transcriptURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("Show Transcript", systemImage: "doc.text.magnifyingglass")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Show \(url.lastPathComponent) in Finder")
            }
            SettingsLink {
                Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Model and transcript folder")
        }
        .padding(12)
    }

    private var isActive: Bool { controller.phase == .recording || controller.phase == .stopping }

    private var buttonTitle: String { isActive ? "Stop" : "Record" }

    private var status: String {
        if let error = controller.errorMessage { return error }
        switch controller.phase {
        case .idle:
            if let url = controller.transcriptURL { return "Saved \(url.lastPathComponent)" }
            return "Ready · \(settings.effectiveModel.map { ModelCatalog.Model(url: $0, size: nil).name } ?? "no model")"
        case .starting: return "Starting…"
        case .recording: return "Recording · \(controller.deviceName ?? "microphone")"
        case .stopping:
            return controller.isQuitting ? "Finishing transcription before quitting…" : "Stopping… finishing transcription"
        }
    }
}

private struct LevelBar: View {
    let side: Side
    let level: Float

    var body: some View {
        HStack(spacing: 6) {
            Text(side == .you ? "You" : "Them")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(side == .you ? Color.accentColor : Color.green)
                        .frame(width: geometry.size.width * CGFloat(level))
                }
            }
            .frame(width: 140, height: 5)
        }
        .animation(.linear(duration: 0.05), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(side == .you ? "Microphone level" : "System audio level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }
}
