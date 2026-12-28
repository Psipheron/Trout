# Trout

A terminal task manager with an AI agent backend. Create tasks, chat with an AI agent that can write code, run commands, search the web, and manage your calendar — all from your terminal.

![Go](https://img.shields.io/badge/Go-1.21+-00ADD8?logo=go)

> **Native Swift port (macOS):** a professional AppKit rewrite lives in
> [`cmd/trout-swift/`](cmd/trout-swift/README.md). It shares the same
> `~/.task-agent` data, uses a light white/grey/accent palette, renders the
> trout-voice plasma waveform as a full-width bottom dock while dictating or
> speaking, uses a radial plasma animation for running agents, includes a
> rounded in-app terminal, and delegates coding tasks to OpenCode with its
> JSON event stream translated into a native timeline instead of smelt. Build
> with `cd cmd/trout-swift && ./build-app.sh` to produce `dist/Trout.app`.

## Features

- **Task list** — add, delete, cycle status (todo → in progress → done)
- **Category tabs** — Email, Coding, Calendar, Other, and Conductor; every task is classified before tools can run
- **Custom tabs** — add your own tabs with a category filter, a per-tab tool set, and a model override
- **Voice conductor** — talk to Trout in the Conductor tab; a local Swift/FluidAudio helper does on-device Parakeet ASR and Kokoro/PocketTTS while the Go conductor runs the conversation and Trout actions
- **Global dictation hotkey** — hold **F8** in any app to open a floating white pill with a live purple/blue waveform and record; release to send, watch it idle while the conductor thinks, then follow the spoken answer
- **Chat threads** — each task has a comment thread; reply to the agent and it responds
- **Unread dot** — `●` indicator on tasks with new agent responses
- **Scoped agents** — email agents can draft replies and use calendar tools; calendar agents can only use calendar tools
- **Coding delegation** — coding tasks run in a detachable smelt TUI inside `screen`
- **File viewer** — agent-written files are linked in the thread; browse and view them in-TUI
- **Sandboxed changes** — edits and commands run in a private mirror; review and approve diffs before they touch the real workspace
- **Background daemon** — three modes: nightly at 23:00, responsive (every 5 min), or instant (every 5s)
- **Gmail polling** — inbox is polled for new emails; each one becomes a task automatically
- **Email replies** — three modes: summary only / draft for approval / auto-send
- **Google Calendar** — list, create, and update events, plus an 8am daily overview task
- **Web search** — agent searches Google and reads full page content (via [Flounder](https://github.com/ByteTheBait/Flounder))
- **qmd skills** — reusable `.qmd` procedures in `~/.task-agent/skills/`; the agent can list and run them, and `K` browses them in the TUI
- **Multi-provider** — Claude, Gemini, Groq, or any local model (Ollama, LM Studio, etc.)

## Installation

```bash
git clone https://github.com/Psipheron/Trout
cd Trout
go build -o trout ./cmd/trout
./trout
```

Requires Go 1.21+.

The app lives under `cmd/trout/`, with reusable pieces such as the background
smelt/screen launcher and the voice-conductor protocol under `internal/`. The
optional FluidAudio sidecar lives in `voice/`.

Optional runtime dependencies:

- [`smelt`](https://github.com/leonardcser/smelt) and GNU screen 5+ for Coding-tab delegation (`brew install screen`). macOS's bundled screen 4.00.03 only renders 16 colors.
- MXC (`mxc-exec-mac` on macOS) for sandboxed shell commands
- macOS 14+ and Swift 6.2+ for the optional voice Conductor sidecar (`cd voice && swift build -c release`)

## Usage

### TUI keybindings

**Task list:**

| Key | Action |
|-----|--------|
| `1`-`9` | Switch tab (built-in or custom) |
| `tab` / `shift+tab` | Next / previous tab |
| `T` | Manage tabs: add, rename, delete, and set per-tab tools/models |
| `n` | New task in the active tab |
| `enter` | Open task thread; on Coding, attach to the live smelt screen |
| `s` | Cycle task status |
| `t` | Edit task tags |
| `/` | Filter tasks |
| `d` | Delete task |
| `R` | Reload tasks from disk |
| `K` | Browse installed qmd skills |
| `c` | Open config |
| `q` | Quit |

**Task thread:**

| Key | Action |
|-----|--------|
| `r` | Reply / add comment |
| `j` / `k` | Scroll |
| `f` | Browse files the agent wrote / inspect sandbox diffs |
| `a` | Approve pending sandbox changes (copy into the real work dir) |
| `x` | Reject pending sandbox changes |
| `y` | Approve & send pending email draft |
| `n` | Edit pending email draft before sending |
| `esc` | Back to task list |

**File viewer:**

| Key | Action |
|-----|--------|
| `enter` | Open selected file |
| `j` / `k` | Navigate / scroll |
| `esc` | Back to file list |
| `b` | Back to thread |

**Conductor:**

| Key | Action |
|-----|--------|
| `v` | Start the voice helper or toggle the microphone |
| hold `F8` | Dictate from any app; release to send; hold again during an answer to interrupt |
| `i` | Focus the text fallback; `enter` sends, `esc` cancels |
| `s` | Stop speaking (barge-in) |
| `r` | Restart the voice helper and reconnect (spawns it if needed) |
| `tab` / `1`-`9` | Switch tabs (leaving the tab pauses the microphone) |
| `T` | Manage tabs and per-tab tools/models |
| `c` | Voice and provider settings |
| `q` | Quit |

`./trout --voice` (or `--conductor`) opens Trout directly on the Conductor tab and starts the helper.

The dictation shortcut is system-wide, so it works with Trout in the
background and another app in front. **Hold F8** and a small always-on-top
white pill appears with a purple/blue audio-reactive waveform: loud speech
spreads the wave and silence lets it settle. **Release F8** to send; the pill
switches to a quiet idle cosine wave while the conductor thinks, then reacts to
the spoken answer and disappears when the turn ends. No text is drawn on
screen. Holding F8 again while it is speaking interrupts the answer and starts
a new hold.

Change it under **Dictation key** in the config screen (default `f8`, `off`
disables it); press `r` on the Conductor tab to apply a new key immediately.
Any of `f1`–`f20` can be used bare, or combine letters/space with a modifier
(`ctrl+alt+space`, `cmd+shift+d`, …). If your keyboard's top row is set to
media keys, either enable **System Settings → Keyboard → Keyboard Shortcuts →
Function Keys → Use F1, F2, etc. keys as standard function keys**, or pick a
modifier combination instead.

### Config (`c` from task list)

- **Daemon mode** — `nightly` (runs at set time), `responsive` (every 5 min), or `instant` (every 5s)
- **Run at** — time for nightly mode, format `HH:MM`
- **Provider** — `claude`, `gemini`, `groq`, `local`
- **Model** — model name for the selected provider
- **API key** — provider API key
- **Work dir** — sandbox directory the agent works in (default `~/.task-agent/projects/`)
- **Local URL** — base URL for local models (default `http://localhost:11434`)
- **Email** — mode, provider (SMTP or Gmail OAuth), and credentials
- **Voice** — enable the Conductor voice helper; choose Kokoro or PocketTTS, set the voice name, helper binary, and socket path
- **Dictation key** — system-wide shortcut that opens the floating dictation overlay (default `f8`, `off` disables; bare `f1`–`f20` or a modifier combination)

### Daemon

Start/stop the background daemon from the config screen, or manually:

```bash
./trout --daemon   # run daemon in foreground (for testing)
```

The daemon re-execs the binary in the background and saves its PID to `~/.task-agent/daemon.pid`. Logs are written to `~/.task-agent/daemon.log`.

The daemon stays on the binary it started with. After rebuilding, stop and restart it from the config screen; otherwise new coding tasks keep using the old smelt launcher. Existing `screen` sessions also keep their original environment until smelt exits.

### Voice conductor

The Conductor tab keeps the voice sidecar deliberately small. Trout stays pure Go:

- `internal/conductor/` owns the NDJSON protocol, Unix-socket client, sentence chunker, and short-term conversation history.
- `voice/` is a standalone SwiftPM executable (`trout-voice`) that owns the microphone, [FluidAudio](https://github.com/FluidInference/FluidAudio) Parakeet EOU streaming ASR, Kokoro/PocketTTS, hardware echo cancellation, and barge-in. Trout defaults to Kokoro `am_puck`; use `c` → Voice conductor → TTS backend to switch to `pocket`, or set a different voice name (`af_heart`, `af_bella`, `am_puck`, … for Kokoro; `alba`, `anna`, `jane`, … for PocketTTS).

Build the helper once:

```bash
cd voice
swift build -c release
# .build/release/trout-voice
```

Trout finds the helper next to its binary, in `voice/.build/release/`, on `PATH`, or via `TROUT_VOICE_BIN`. Enable voice in `c` → Voice conductor, then open the Conductor tab. The helper is spawned on demand and kept warm; it listens on `~/.task-agent/voice.sock` and logs to `~/.task-agent/voice.sock.log`. First launch downloads and compiles the CoreML models (several hundred MB) and macOS asks for microphone access for your terminal; the TUI shows loading status while that happens.

Protocol (newline-delimited JSON, server → Trout): `partial`, `eou`, `status`, `ready`, `level`, `spoken`, `error`. Client → server: `speak`, `speak_end`, `stop`, `listen`, `ping`, `shutdown`. Normal replies are sent as one utterance so TTS keeps sentence prosody; very long replies are split at sentence boundaries and queued into the selected backend. Any partial transcript immediately flushes playback so you can interrupt mid-sentence. Before speech, markdown is stripped and numeric clock times are rewritten as words (`8:30` and `3:04 PM` become `eight thirty` and `three oh four p m`; ISO timestamps become a spoken date and time).

The conductor's tools are limited to Trout actions: list/read/create tasks, set status, stop a running agent, send a new instruction to a task's agent, tail an agent's latest output, approve or reject pending sandbox changes, send a pending email draft, list/create calendar events, and web search. Coding tasks are delegated to a controllable smelt session, so the conductor can cancel the active turn, resume the saved session, queue a replacement prompt, and report live assistant text and tool names without exposing shell commands or model reasoning. It never gets a shell or file access — those stay in normal coding tasks.

## AI Agent

The agent runs an agentic loop with these tools. The loop stops if the model repeats the same tool call three times.

| Tool | Description |
|------|-------------|
| `read_file` | Read a file from the workspace |
| `write_file` | Write a file (creates parent dirs) |
| `run_command` | Run a shell command (30s timeout) |
| `list_files` | List files at a path |
| `create_directory` | Create a directory |
| `search_files` | Find file/directory names on the real computer (read-only) |
| `import_folder` | Stage a real folder under `imported/<name>` in the sandbox |
| `web_search` | Search Google and return titles, URLs, and snippets |
| `fetch_page` | Fetch any URL and return its text content |
| `list_skills` | List installed `.qmd` skills, descriptions, and triggers |
| `run_skill` | Run an installed skill by name, with an optional query |
| `list_calendar_events` | List upcoming Google Calendar events |
| `create_calendar_event` | Create a new Google Calendar event |
| `update_calendar_event` | Update an existing Google Calendar event |

`web_search` and `fetch_page` require the [flounder](https://github.com/ByteTheBait/flounder) server to be running on `localhost:8000`.

**Sandbox & approval:** Each agent run gets a private lazy mirror of the work dir (build/dependency folders are skipped, and sensitive files such as `.ssh`, `.env`, credentials, and API-key configs never enter it). The model can edit and run commands freely inside that sandbox; shell commands run under [MXC](https://github.com/microsoft/mxc) with only the sandbox mounted read-write (network stays available). When the run finishes, the task shows the changed files and diffs with `a` to approve (copy into the real work dir) or `x` to reject. Nothing reaches the real workspace before approval.

To work on a folder outside the workspace, `search_files` locates it and `import_folder` stages it under `imported/<name>` in the sandbox. Approved edits are written back to the original folder.

**Project convention:** The agent creates `projects/<name>/` inside the workspace for code.

### Skills

Skills are reusable procedures stored as `.qmd` files in `~/.task-agent/skills/`. The directory and a few examples are created on first use. Press `K` from the task list to browse them (`enter` for details, `r` to reload after editing).

A skill is YAML frontmatter, optional prose, then optional fenced shell chunks:

````qmd
---
name: gh_issues
description: List open GitHub issues for this repo
triggers: [issues, github, gh]
---

List the open issues, then summarize them by priority.

```{sh}
gh issue list --limit 20
```
````

- `{query}` in a shell chunk is substituted as one shell-quoted word, so leave it bare (`cmd {query}`, not `cmd '{query}'`). Chunks run in order; output does not pipe between them.
- A skill with no chunks is prompt-only: its prose is expanded with `{input}` (or `{query}`) and handed back to the model. When a skill has both, the prose and the chunk output are returned together.
- Only fenced blocks marked ```` ```{sh} ```` or ```` ```{bash} ```` are executable. A plain ```` ```sh ```` fence stays in the prose, so a skill can document its own syntax.
- Skills run with the same sandbox, approval, and 30s command timeout as `run_command`. They are available to Coding (executor fallback) and Other tasks; Email, Calendar, and unclassified tasks cannot run them.

## Custom tabs and per-tab scope

Press `T` from the task list (or the Conductor tab) to open the tab manager.

- **Add a tab** with `a`. Give it a name, a category (Coding, Email, Calendar, Other, or Auto), an optional model override, and a tool set.
- **Edit a tab** with `enter`. Built-in tabs keep their fixed category but can be renamed and can override their model and tools. Custom tabs can use a fixed category or **Auto**, which lets the classifier choose the category while keeping the task in that tab.
- **Tools** — by default a tab inherits the tools its category allows. Choosing a custom set can only narrow that category scope, never widen it; the scheduler enforces the same allow-list again at dispatch time. Tasks created in the tab use that tool subset.
- **Model** — leave it blank to use the global model, or enter any model name supported by the configured provider. The override applies to classification, the task agent, and (for Coding tabs) the smelt session launched with `-m`.
- **Delete** with `d` on a custom tab. Its tasks fall back to the built-in tab for their category. Built-in tabs cannot be deleted.
- Coding tasks run inside smelt, so a Coding tab's tool list governs Trout's own fallback executor; smelt's tools are managed by smelt itself.

Tasks created from a custom tab stay there after classification, and the task list's tab bar shows counts per tab.

## Tabs, classification and coding delegation

New tasks are classified by the configured model into **Email**, **Coding**, **Calendar**, or **Other**. The task waits in Other while classification runs, then moves to its tab. Classification must succeed before any tool can run; if it fails, the task is blocked and reports the error.

For coding tasks the classifier also resolves the project directory and, when the request names one, the project's web page. Both appear in the task header as clickable hyperlinks (`project:` and `link:`), and any URLs in agent replies are clickable too, using OSC 8 terminal hyperlinks. Short URLs stay visible; URLs long enough for the renderer to wrap are shown as a short clickable label (for example `[zoom_us]`) whose target is the full URL, so a Zoom or Meet link can never be split into a broken fragment. Terminals without hyperlink support simply show the text.

- **Email** — Gmail-polled tasks go here directly. Every email task is required to produce a draft, even in summary-only mode; replies are threaded, while tasks you create yourself become new outbound emails.
- **Coding** — the daemon starts a smelt session inside a detached `screen` server, with the target project as its working directory. Press `enter` on the Coding tab to attach to the live smelt TUI (works while it is still running). Detach with `Ctrl-A D` to return to trout; resumed sessions are relaunched inside `screen` too, so the same detach key always works. To quit smelt entirely, type `/quit` (or `/exit`) at its prompt; pressing `enter` on the Coding tab afterward resumes the saved session. Trout uses GNU screen 5+ with `truecolor on` and `SMELT_COLOR=truecolor`; screen 4 falls back to a 256-color request but macOS's 4.00.03 still reduces that to 16 colors. This is intentionally a background smelt TUI rather than `smelt --headless`, because a headless smelt holds the session lock and cannot be resumed concurrently.
- **Calendar** — calendar tasks plus a daily overview task created at 8am local time (or when the daemon next starts after 8am). Event listings include the join URL from Google's Hangout/Meet metadata, and URLs past the description truncation cutoff are kept so conferencing links survive the trip to the model.
- **Other** — everything else, including tasks waiting for classification.

Tool access is scoped by category and enforced both in the tool schemas sent to the model and again in the executor:

- **Email** — calendar tools only. Email agents can check availability, avoid conflicts, and create/update events requested by an email, then produce a reviewable draft. File, host-search, shell, import, web, and skill tools are blocked.
- **Calendar** — only the three calendar tools. File, host-search, shell, import, web, and skill tools are blocked.
- **Coding** — delegated to smelt. If trout's executor is used as a fallback, it may use file, shell, search, web, import, and skill tools, but not calendar tools.
- **Other** — the full toolset.

## Email integration

Set **Email mode** in config:

- **Summary only** — agent posts a summary; email tasks still include a reviewable draft, and nothing is sent automatically
- **Draft + wait** — agent drafts an email; press `y` to send or `n` to edit before sending
- **Auto send** — agent drafts and sends immediately

### Gmail OAuth

Set **Email provider** to `gmail`, enter your OAuth client ID and secret, then authenticate from the config screen. The agent polls your primary inbox and skips automated mail: no-reply/notification addresses, bulk/list headers, `Auto-Submitted`, `List-Unsubscribe`, campaign/feedback headers, and common welcome/verification notifications.

Replies use the original message's `In-Reply-To`, `References`, and Gmail `threadId`, so sent messages stay in the existing Gmail conversation. Subjects are normalized to a single `Re:` prefix.

### SMTP

Configure host, port, from address, and credentials. Port 465 uses implicit TLS; all other ports use STARTTLS.

## Google Calendar

Requires Gmail OAuth to be set up (the Calendar scope is requested at the same time). Once authenticated, the agent can list, create, and update events. The daemon also creates one daily overview task at 8am local time (or at the next daemon start after 8am).

## Data storage

All data lives in `~/.task-agent/`:

| Path | Contents |
|------|----------|
| `tasks.json` | All tasks and comment threads |
| `config.json` | Settings (API keys, SMTP, etc.) — mode `0600` |
| `daemon.pid` / `daemon.lock` | Running daemon state |
| `daemon.log` | Daemon activity log |
| `gmail_seen.json` | Gmail message IDs already processed |
| `calendar_digest.json` | Date of the last 8am calendar overview |
| `oauth_token.json` | Gmail/Calendar OAuth token |
| `projects/` | Default agent workspace |
| `skills/` | User-editable `.qmd` skills (seeded with examples on first use) |
| `sandboxes/` | Per-task sandbox mirrors and pending diffs |
| `smelt/` | Prompts and session metadata for delegated coding tasks |

## Providers

| Provider | Default model | Notes |
|----------|--------------|-------|
| `claude` | `claude-opus-4-7` | Anthropic API |
| `gemini` | `gemini-2.5-pro` | Google via OpenAI-compat endpoint |
| `groq` | `llama-3.3-70b-versatile` | Groq Cloud |
| `local` | `llama3` | Ollama / LM Studio at configured URL |

## Dependencies

- [Bubble Tea](https://github.com/charmbracelet/bubbletea) — TUI framework
- [Lip Gloss](https://github.com/charmbracelet/lipgloss) — terminal styling
- [Bubbles](https://github.com/charmbracelet/bubbles) — textinput, textarea, viewport
- [Glamour](https://github.com/charmbracelet/glamour) — markdown rendering in terminal
- [yaml.v3](https://gopkg.in/yaml.v3) — `.qmd` skill frontmatter parsing
