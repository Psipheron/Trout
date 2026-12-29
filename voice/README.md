# trout-voice

A small local audio sidecar for Trout's Conductor tab. It keeps all audio work
out of the Go binary:

- **Parakeet Unified 0.6B** streaming ASR (English, punctuation + capitalization,
  1.12 s latency tier) with energy-based end-of-utterance detection in listening mode
- Spoken-URL/domain normalization (`news dot y combinator dot com` →
  `news.ycombinator.com`, `new york times dot com` → `newyorktimes.com`, `w w w dot` → `www.`)
- **Kokoro ANE v3** speech synthesis (default, `am_puck` voice)
- **PocketTTS** as an optional streaming backend (24 kHz mono, ~80 ms frames)
- **Streaming playback** — each backend yields audio chunks as they decode; the
  helper schedules them immediately so playback starts before the utterance is
  finished. If a stream fails or yields no audio before playback starts, it
  falls back to the backend's one-shot synthesis instead of dropping the reply.
- **AVAudioEngine** microphone capture with hardware echo cancellation and
  instant barge-in when a partial transcript arrives
- **Global hold-to-talk hotkey** (Carbon `RegisterEventHotKey`, no Accessibility
  permission needed) driving an always-on-top white pill with a purple/blue
  audio-reactive waveform and no text at all. The wave measures RMS loudness and
  a fast 3-band FFT: low tones make broad swells, mid adds body, and high
  consonants ripple quickly. Between utterances it falls back to a gentle
  animated cosine wave; the key's press starts capture and its release ends it.

Trout talks to this process over `~/.task-agent/voice.sock` using
newline-delimited JSON. See `Sources/TroutVoice/main.swift` for the protocol and
the root README for how the Conductor tab uses it.

## Build

Requires macOS 14+ and Swift 6.2+ (for FluidAudio's SwiftPM traits).

```bash
cd voice
swift build -c release
```

Run with Kokoro (default) or PocketTTS:

```bash
.build/release/trout-voice --socket ~/.task-agent/voice.sock --backend kokoro --voice am_puck
.build/release/trout-voice --socket ~/.task-agent/voice.sock --backend pocket --voice alba
```

`--hotkey` sets the system-wide hold-to-talk shortcut (default `f8`);
`--hotkey off` disables the overlay and keeps the helper as a plain audio
daemon:

```bash
.build/release/trout-voice --hotkey f6
.build/release/trout-voice --hotkey cmd+shift+d
.build/release/trout-voice --hotkey off
```

Supported keys are letters, digits, space, return, tab, esc, `f1`–`f20`, and a
few punctuation keys. Bare function keys are allowed (that is what makes `f8`
work); every other key needs at least one of `ctrl`, `opt`/`alt`, `shift`, or
`cmd`. A shortcut another app already owns is reported to Trout instead of
silently failing.

Holding the key records; releasing it stops. Because macOS maps the top row to
media keys by default, a bare `f8` may need **System Settings → Keyboard →
Keyboard Shortcuts → Function Keys → Use F1, F2, etc. keys as standard function
keys** enabled, or a modifier combination instead.

The binary lands at `.build/release/trout-voice`. Trout auto-detects it next to
its own binary, in `voice/.build/release/`, on `PATH`, or via `TROUT_VOICE_BIN`.

Compare voices offline without touching the microphone or socket:

```bash
.build/release/trout-voice --synth "Hello from Trout." --backend kokoro --voice am_puck --out /tmp/kokoro.wav
.build/release/trout-voice --synth "Hello from Trout." --backend pocket --voice alba --out /tmp/pocket.wav
afplay /tmp/kokoro.wav
```

Set `TROUT_VOICE_NO_STREAM=1` when starting the socket helper to force the
one-shot synthesis path (useful for comparing streaming and non-streaming
latency or for isolating a streaming regression).

## Run manually

```bash
.build/release/trout-voice --socket ~/.task-agent/voice.sock --voice alba
```

The first launch downloads and compiles the CoreML models (several hundred MB).
Trout starts the helper automatically when the Conductor tab is opened with
voice enabled, and keeps it warm between sessions. Logs go to
`~/.task-agent/voice.sock.log`.

## Protocol

Swift → Trout:

```json
{"type":"partial","text":"schedule a meeting"}
{"type":"eou","text":"Schedule a meeting with Alex tomorrow at 2pm"}
{"type":"status","state":"listening","message":"microphone live"}
{"type":"ready","state":"listening","message":"voice ready","backend":"kokoro"}
{"type":"dictate","state":"recording"}
{"type":"dictate","state":"processing"}
{"type":"dictate","state":"idle"}
{"type":"hotkey","state":"ready","text":"f8","message":"F8"}
{"type":"spoken"}
{"type":"error","message":"..."}
```

Trout → Swift:

```json
{"type":"speak","text":"Checking your calendar.","voice":"alba"}
{"type":"speak_end"}
{"type":"stop"}
{"type":"listen","enabled":true}
{"type":"ping"}
{"type":"shutdown"}
```

Go sends each reply as one or more `speak` chunks followed by `speak_end`.
`stop` (sent on any partial transcript or the `s` key) flushes playback
immediately. `speak_end` lets the helper emit `spoken` only after the queued
audio has actually drained.

### Dictation hotkey (hold to talk)

The hotkey is entirely sidecar-owned because a terminal UI cannot register a
system-wide shortcut or draw above other windows:

1. Key down: capture pauses, the recognizer resets, the overlay appears, and
   `dictate: recording` is sent. Any answer still being spoken is cut off.
2. Key up: `dictate: processing` is sent and the pill switches to the quiet
   idle cosine while the helper pauses capture, drains the ASR pump, calls
   `finish()`, and emits exactly one `eou` with the whole transcript (or
   `dictate: idle` when nothing was said). Trout then runs its normal turn.
   The pill stays visible while the conductor thinks, follows the spoken answer
   through the TTS output meter, and disappears once that audio drains.
3. Holding the key again while the answer is playing starts another dictation;
   Trout cancels the in-flight turn (`stop`) before the new transcript arrives.

There is no separate start/stop step: holding is recording, releasing is send.
A tap that is too short to produce words ends as `dictate: idle` and sends no
turn. Automatic end-of-utterance detection is suppressed during a hold:
internal pauses re-arm the recognizer with `keepTranscript: true` instead of
sending an `eou`, so one hold records one turn. `listen` commands from Trout are
ignored while recording so a tab switch cannot cut dictation short.

## In-app dictation protocol extensions (Swift app)

The native Swift port launches the helper with `--hotkey off` and draws its own
full-width bottom-of-window plasma animation instead of the floating pill. To
support that, the helper also understands:

- Client → helper: `{"type":"dictate_start"}` and `{"type":"dictate_end"}`,
  which run the same push-to-talk path (`beginDictation`/`endDictation`) as
  the global hotkey, without requiring the overlay window.
- Helper → client: `level` events now include `low`, `mid`, `high` alongside
  `rms` for both microphone input and TTS output, so the app can drive the same
  three-band wave layers.
- Helper → client: `ready` events include
  `caps: ["bands","dictate","prewarm"]`. `prewarm` tells the app the helper
  initializes Kokoro with `prewarm: .all` so every decoder bucket and the base
  Albert are loaded before `ready` (eliminating lazy-load pauses between
  sentences). Older helpers still work through the legacy `listen` path.
