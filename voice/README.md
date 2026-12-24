# trout-voice

A small local audio sidecar for Trout's Conductor tab. It keeps all audio work
out of the Go binary:

- **Parakeet EOU 120m** streaming ASR with end-of-utterance detection
- **Kokoro ANE v3** speech synthesis (default, `am_puck` voice)
- **PocketTTS** as an optional streaming backend (24 kHz mono, ~80 ms frames)
- **AVAudioEngine** microphone capture with hardware echo cancellation and
  instant barge-in when a partial transcript arrives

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

The binary lands at `.build/release/trout-voice`. Trout auto-detects it next to
its own binary, in `voice/.build/release/`, on `PATH`, or via `TROUT_VOICE_BIN`.

Compare voices offline without touching the microphone or socket:

```bash
.build/release/trout-voice --synth "Hello from Trout." --backend kokoro --voice am_puck --out /tmp/kokoro.wav
.build/release/trout-voice --synth "Hello from Trout." --backend pocket --voice alba --out /tmp/pocket.wav
afplay /tmp/kokoro.wav
```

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
