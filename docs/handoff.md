# Scribe — handoff from the Kian prototype

Written 2026-11-30 at the end of the session that hardened the Go prototype
(`~/code/kian`, branch `local/shu-improvements`) and decided to rebuild as a
native Swift app. Everything here was observed or measured on Shu's Mac
(M1 Max, macOS 26, Xcode 26), not guessed.

## What Scribe is

A local-only macOS app that records the microphone and/or system audio,
transcribes it on-device with whisper.cpp, and shows the conversation live as
a chat (You vs. Them) in its own window. No audio or text leaves the machine.

## Decisions already made

| Topic | Decision | Why |
|---|---|---|
| Language/UI | Swift + SwiftUI, standalone window app (Dock icon); optional menu bar extra later | Native audio APIs without cgo; SwiftUI handles live-updating chat |
| Engine | **whisper.cpp** via its Swift package / XCFramework | Reuses existing ggml models and the tuning below; proven on this Mac. WhisperKit is the fallback if live drafts prove hard (it has built-in confirmed/provisional streaming but needs Core ML models) |
| Speakers | Two sides only: mic = **You**, system audio = **Them** | Multi-speaker diarization is a separate, much harder project |
| Privacy | Local only. No network listener. Any cloud LLM cleanup would be opt-in, off by default | Original motivation was a security review |
| Repo | New repo, no Kian history; Kian is MIT — credit it in the README | User wants this to be their own app |

## Build order (each phase usable on its own)

1. **Core** — Swift app: record mic → whisper.cpp → chat bubbles in a window.
2. **Parity with the Go prototype** — system audio tap, echo suppression,
   level meters, settings (model, sources, output folder), `.txt` output.
3. **Corrections** — group consecutive speech into turns; when a turn ends,
   re-transcribe the whole turn and replace the bubble text.
4. **Live drafts** — re-transcribe the in-progress turn ~every 1 s and show it
   as provisional text that firms up.
5. **Packaging** — signing, notarization, CI.

Data model implied by 3–4: a message has an ID, side (You/Them), start/end,
text, and state (draft → final); the UI updates messages in place. The `.txt`
file only ever gets final text.

## Models on this machine

- `~/whisper-models/ggml-large-v3-turbo.bin` — current choice.
  SHA-256 `1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69`
- `~/whisper-models/ggml-silero-v6.2.0.bin` — Silero VAD for whisper.cpp.
  SHA-256 `2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987`
  (from `huggingface.co/ggml-org/whisper-vad`)
- `ggml-medium.bin`, `ggml-small.bin` — older alternatives.
- Homebrew also has `whisper.cpp 1.9.5` (`whisper-cli`) — handy for benchmarks.

Measured (11 s clip `samples/jfk.wav`, Metal): medium ≈ 0.25 s encode / ~1 s
total incl. load; large-v3-turbo with beam 5 + VAD ≈ 0.5–0.65 s per call.
**The model is not the latency bottleneck; chunking and buffering are.**

## Tuned values that work (carry these over)

| Setting | Value | Notes |
|---|---|---|
| Language | `en` (fixed) | `auto` made whisper "detect" Korean etc. on music/noise |
| Decoding | Beam search, beam size 5 | Must set the **strategy** to beam search, not just `beam_size` — whisper ignores beam_size under greedy. (The Go bindings needed a patch for this.) |
| VAD | Silero via whisper's built-in `vad` + `vad_model_path` | Pure silence → zero segments. Kills `[BLANK_AUDIO]` from noisy mics |
| Chunk cut | 0.7 s of silence, or 6 s max | Gave ~1.5–2 s latency after a pause, ≤ ~7 s during continuous speech. 20 s/1.5 s was the original ~30 s delay |
| Silence threshold | RMS 0.003 per buffer | Too low for the LG display mic (noise floor above it half the time). VAD-based cutting would replace this |
| Context | Pass the source's previous text as `initial_prompt` (last ~600 chars, cut at a word); drop it after >10 s gap; keep per source | Helps across 6 s cuts. Never include annotations in it (see below) |
| Echo suppression | Mute mic chunks while system audio was above threshold within the last 300 ms | Needed with speakers + mic; ~20–30% of mic buffers muted in tests |
| Threads | 4 | GPU does the heavy lifting |

## Hard-won lessons (bugs we actually hit)

1. **Mic selection** — Use the macOS *default input device*. Kian matched
   device names ("built-in"), but modern macOS calls it "MacBook Pro
   Microphone", so it fell back to the wrong device. Also: the built-in mic
   returns **exact zeros when the lid is closed** (clamshell with external
   display). Log the chosen device per recording.
2. **Never block the main thread** — The tray library ran click handlers on
   the main thread and dispatched UI updates to it *synchronously*. Stop waited
   for the pipeline, the pipeline waited for a UI update → permanent deadlock
   (beach ball, frozen meter). In Swift: UI on `@MainActor`, audio/transcription
   off it, and never `await`/wait on pipeline completion from a UI handler.
3. **Stop must drain** — Pressing Stop originally dropped the last speech: the
   final chunk send raced against cancellation, and the transcriber was
   cancelled too. Stop should end *capture* only; transcription and writing
   finish the queued audio. Show "Stopping…" meanwhile.
4. **Whisper non-speech annotations** — whisper emits `[BLANK_AUDIO]`,
   `[silence]`, `(text chimes)`, `♪`, lone `.`/`-`. Strip `[...]`, `(...)`,
   `♪♫`; drop text with no letters/digits. **Feeding annotations back as
   prompt context made whisper produce more of them.**
5. **Whisper timestamps are unreliable** on short/near-silent clips (saw a
   30 s span for a 6 s chunk). Use the chunk's real start + sample count.
6. **Buffering hides latency** — Kian merged same-speaker segments and only
   wrote after 5 s of quiet, which during a monologue meant no output at all.
   Emit each chunk immediately; do grouping in the UI layer instead.
7. **Level meter + diagnostics** — A per-source live meter and an
   end-of-recording summary (buffers, above-threshold, muted-as-echo, peak,
   chunks sent) made every audio problem diagnosable in one try. Keep both.
8. **Tap sample rate** — Kian assumes 48 kHz for the system-audio tap instead
   of reading the aggregate device's nominal rate. Read it.
9. **Permissions** — Replacing the app binary silently revokes mic permission
   (reads return zeros). Launched from a terminal, the *terminal* app is the
   one that needs mic permission. A sandboxed/notarized app needs
   `NSMicrophoneUsageDescription` and `NSAudioCaptureUsageDescription`.
10. **Model files** — Silero files match `ggml-*.bin` too; don't list them as
    transcription models.

## System audio capture recipe (macOS 14.2+)

From Kian's `internal/audio/tap_darwin.m`:

1. `CATapDescription(stereoGlobalTapButExcludeProcesses: [])` →
   `AudioHardwareCreateProcessTap` → read the tap's UUID (`kAudioTapPropertyUID`).
2. `AudioHardwareCreateAggregateDevice` with `name`, `uid`, `private = 1`,
   `taps = [[uid: <tap UUID>]]` (destroy any stale aggregate with the same UID
   first).
3. `AudioDeviceCreateIOProcIDWithBlock` on the aggregate, copy float samples
   into a ring buffer, `AudioDeviceStart`.
4. On stop: `AudioDeviceStop`, `AudioDeviceDestroyIOProcID`, destroy the
   aggregate, `AudioHardwareDestroyProcessTap`.

Consider excluding Scribe's own process from the tap. Apple's sample code
"Capturing system audio with Core Audio taps" covers the Swift version.

## Pipeline shape that worked

```
mic ─┐                                   ┌─ UI (chat, meters)
     ├─ chunker ─ queue ─ whisper ─ text ┤
tap ─┘ (per source, with                 └─ .txt (final text only)
        echo suppression)
```

One transcription queue shared by both sources; each chunk carries its source
and start offset. Downsample to 16 kHz mono before whisper.

## Features in the Go prototype to keep or replace

- Model picker (any ggml file; remembered), output folder picker (remembered;
  fall back to default if the folder is missing, e.g. unplugged drive).
- Sources: Microphone / System Audio / both.
- Live per-source level meters while recording.
- Transcript file `transcript_YYYY-MM-DD_HH-MM-SS.txt`, lines like
  `[Microphone] [00:30 → 00:35] text`.
- Opening an iTerm `tail -F` window — the chat window replaces this.

## Reference code

`~/code/kian` (Go), branch `local/shu-improvements` — see
`internal/audio` (capture, tap, device choice, meters), `internal/pipeline`
(chunk → transcribe → write, cleanup, context), `internal/transcriber`
(whisper params), `internal/ui/tray.go` (main-thread rules). Its tests are a
good behaviour checklist. Don't copy its code verbatim; port the behaviour.
