# Scribe — Project Context for Claude

## What this is

A native macOS app (Swift + SwiftUI) that records the microphone and/or system
audio, transcribes locally with whisper.cpp, and shows the conversation live
as a chat between **You** (mic) and **Them** (system audio). Local only:
nothing is sent over the network.

Status: Phases 1–4 built. Phase 2 confirmed live; phases 3–4 (turns,
re-transcription, live drafts) pass tests incl. a real-model streaming test,
awaiting a live check. Phase 5 (packaging) next.

How text firms up: the Chunker emits drafts (~1 s, greedy, newest only),
chunks (0.7 s pause / 6 s, beam 5) and turns (1.5 s pause / ~25 s, beam 5,
re-transcribed whole). One bubble per turn; only final turn text goes to
the `.txt`.

Build: `make run` / `make test` (see README). The Xcode project is generated
from `project.yml` by XcodeGen; edit `project.yml`, never the `.xcodeproj`.
whisper.cpp is built from a pinned tag by `scripts/build-whisper.sh` into
`Vendor/` (git-ignored).

**Read `docs/handoff.md` before designing anything.** It holds the decisions,
tuned parameters, and bugs already found in the Go prototype this replaces.

## Key rules (from the prototype's bugs)

- Never block the main thread. UI on `@MainActor`; capture and transcription
  off it. A UI handler must never wait for the pipeline to finish.
- Stop ends capture only; queued audio is still transcribed and written.
- Use the macOS default input device; log which device was used.
- Whisper: language `en`, beam search (strategy *and* size 5), Silero VAD,
  previous text as prompt context (clean text only).
- Strip whisper annotations (`[BLANK_AUDIO]`, `(…)`, `♪`) before display,
  storage, or reuse as context. Use chunk times, not whisper timestamps.

## Environment

- Models: `~/whisper-models/` (`ggml-large-v3-turbo.bin`,
  `ggml-silero-v6.2.0.bin`, plus medium/small).
- Reference implementation: `~/code/kian` (Go), branch
  `local/shu-improvements`. Port behaviour, not code.
- Machine: Apple Silicon (M1 Max), macOS 26, Xcode 26. System audio taps need
  macOS 14.2+.

## Roadmap

1. Core: mic → whisper.cpp → chat window.
2. Parity: system audio tap, echo suppression, meters, settings, `.txt` output.
3. Corrections: turns + re-transcribe finished turns in place.
4. Live drafts: provisional text while speaking.
5. Packaging: signing, notarization, CI.
