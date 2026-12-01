# Scribe

Live, local transcription for macOS. Scribe records your microphone and/or
system audio, transcribes it on-device with
[whisper.cpp](https://github.com/ggml-org/whisper.cpp), and shows the
conversation as a chat in its own window. Nothing leaves your Mac.

Status: early development. Phase 1: microphone → whisper.cpp → chat.

## Building

Requirements: Apple Silicon Mac, macOS 14.2+, Xcode 26, CMake, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install cmake xcodegen`).

Models are read from `~/whisper-models/`:
`ggml-large-v3-turbo.bin` and the Silero VAD model `ggml-silero-v6.2.0.bin`
(from [ggml-org/whisper-vad](https://huggingface.co/ggml-org/whisper-vad)).

```sh
make run     # builds whisper.cpp (first time), generates the project, builds, opens the app
make test    # unit tests, plus a real-model test when the models are present
```

`make` builds whisper.cpp from a pinned tag into `Vendor/whisper.xcframework`
(`scripts/build-whisper.sh`) and generates `Scribe.xcodeproj` from
`project.yml`. Open the generated project in Xcode to work on the app.

In the app, **Settings** (⌘,) picks the model (any ggml `.bin`; models in
`~/whisper-models/` are listed) and the folder transcripts are saved to
(default `~/Documents/Scribe`). Each recording is written as it goes to
`transcript_YYYY-MM-DD_HH-MM-SS.txt`.

**Microphone permission and signing.** macOS ties the microphone permission
to the app's signature. The default ad-hoc signature changes on every build,
so the permission silently stops working (the mic delivers only zeros). To
keep it, create `Config/Local.xcconfig` with your Apple Development identity;
see `Config/Signing.xcconfig`.

## Acknowledgements

Scribe began as a rewrite of [Kian](https://github.com/viktorminko/kian)
(MIT License, © 2025 Kian contributors), a Go menu bar transcription app.
Its approach to capturing system audio with Core Audio process taps informed
Scribe's design.
