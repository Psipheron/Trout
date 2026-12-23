# Trout

A terminal task manager with an AI agent backend. Create tasks, chat with an AI agent that can write code, run commands, search the web, and manage your calendar — all from your terminal.

![Go](https://img.shields.io/badge/Go-1.21+-00ADD8?logo=go)

## Features

- **Task list** — add, delete, cycle status (todo → in progress → done)
- **Category tabs** — Email, Coding, Calendar, and Other; every task is classified before tools can run
- **Chat threads** — each task has a comment thread; reply to the agent and it responds
- **Unread dot** — `●` indicator on tasks with new agent responses
- **Scoped agents** — email agents can only draft replies; calendar agents can only use calendar tools
- **Coding delegation** — coding tasks run in a detachable smelt TUI inside `screen`
- **File viewer** — agent-written files are linked in the thread; browse and view them in-TUI
- **Sandboxed changes** — edits and commands run in a private mirror; review and approve diffs before they touch the real workspace
- **Background daemon** — three modes: nightly at 23:00, responsive (every 5 min), or instant (every 5s)
- **Gmail polling** — inbox is polled for new emails; each one becomes a task automatically
- **Email replies** — three modes: summary only / draft for approval / auto-send
- **Google Calendar** — list, create, and update events, plus an 8am daily overview task
- **Web search** — agent searches Google and reads full page content (via [Flounder](https://github.com/ByteTheBait/Flounder))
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
smelt/screen launcher under `internal/`.

Optional runtime dependencies:

- [`smelt`](https://github.com/leonardcser/smelt) and `screen` for Coding-tab delegation
- MXC (`mxc-exec-mac` on macOS) for sandboxed shell commands

## Usage

### TUI keybindings

**Task list:**

| Key | Action |
|-----|--------|
| `1`-`4` | Switch tab: Email, Coding, Calendar, Other |
| `tab` / `shift+tab` | Next / previous tab |
| `n` | New task |
| `enter` | Open task thread; on Coding, attach to the live smelt screen |
| `s` | Cycle task status |
| `d` | Delete task |
| `R` | Reload tasks from disk |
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

### Config (`c` from task list)

- **Daemon mode** — `nightly` (runs at set time), `responsive` (every 5 min), or `instant` (every 5s)
- **Run at** — time for nightly mode, format `HH:MM`
- **Provider** — `claude`, `gemini`, `groq`, `local`
- **Model** — model name for the selected provider
- **API key** — provider API key
- **Work dir** — sandbox directory the agent works in (default `~/.trout/projects/`)
- **Local URL** — base URL for local models (default `http://localhost:11434`)
- **Email** — mode, provider (SMTP or Gmail OAuth), and credentials

### Daemon

Start/stop the background daemon from the config screen, or manually:

```bash
./trout --daemon   # run daemon in foreground (for testing)
```

The daemon re-execs the binary in the background and saves its PID to `~/.trout/daemon.pid`. Logs are written to `~/.trout/daemon.log`.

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
| `list_calendar_events` | List upcoming Google Calendar events |
| `create_calendar_event` | Create a new Google Calendar event |
| `update_calendar_event` | Update an existing Google Calendar event |

`web_search` and `fetch_page` require the [flounder](https://github.com/ByteTheBait/flounder) server to be running on `localhost:8000`.

**Sandbox & approval:** Each agent run gets a private lazy mirror of the work dir (build/dependency folders are skipped, and sensitive files such as `.ssh`, `.env`, credentials, and API-key configs never enter it). The model can edit and run commands freely inside that sandbox; shell commands run under [MXC](https://github.com/microsoft/mxc) with only the sandbox mounted read-write (network stays available). When the run finishes, the task shows the changed files and diffs with `a` to approve (copy into the real work dir) or `x` to reject. Nothing reaches the real workspace before approval.

To work on a folder outside the workspace, `search_files` locates it and `import_folder` stages it under `imported/<name>` in the sandbox. Approved edits are written back to the original folder.

**Project convention:** The agent creates `projects/<name>/` inside the workspace for code.

## Tabs, classification and coding delegation

New tasks are classified by the configured model into **Email**, **Coding**, **Calendar**, or **Other**. The task waits in Other while classification runs, then moves to its tab. Classification must succeed before any tool can run; if it fails, the task is blocked and reports the error.

- **Email** — Gmail-polled tasks go here directly. Every email task is required to produce a draft, even in summary-only mode; replies are threaded, while tasks you create yourself become new outbound emails.
- **Coding** — the daemon starts a smelt session inside a detached `screen` server, with the target project as its working directory. Press `enter` on the Coding tab to attach to the live smelt TUI (works while it is still running). Detach with `Ctrl-A D` to return to trout. This is intentionally a background smelt TUI rather than `smelt --headless`, because a headless smelt holds the session lock and cannot be resumed concurrently.
- **Calendar** — calendar tasks plus a daily overview task created at 8am local time (or when the daemon next starts after 8am).
- **Other** — everything else, including tasks waiting for classification.

Tool access is scoped by category and enforced both in the tool schemas sent to the model and again in the executor:

- **Email** — no tools. Email agents only produce a reviewable draft and cannot search or read files, run commands, browse, or use calendar tools.
- **Calendar** — only the three calendar tools. File, host-search, shell, import, and web tools are blocked.
- **Coding** — delegated to smelt. If trout's executor is used as a fallback, it may use file, shell, search, web, and import tools, but not calendar tools.
- **Other** — the full toolset.

## Email integration

Set **Email mode** in config:

- **Summary only** — agent posts a summary; email tasks still include a reviewable draft, and nothing is sent automatically
- **Draft + wait** — agent drafts an email; press `y` to send or `n` to edit before sending
- **Auto send** — agent drafts and sends immediately

### Gmail OAuth

Set **Email provider** to `gmail`, enter your OAuth client ID and secret, then authenticate from the config screen. The agent will poll your primary inbox and create tasks from incoming emails, skipping no-reply senders, bulk mail, and anything with a `List-Unsubscribe` header.

### SMTP

Configure host, port, from address, and credentials. Port 465 uses implicit TLS; all other ports use STARTTLS.

## Google Calendar

Requires Gmail OAuth to be set up (the Calendar scope is requested at the same time). Once authenticated, the agent can list, create, and update events. The daemon also creates one daily overview task at 8am local time (or at the next daemon start after 8am).

## Data storage

All data lives in `~/.trout/`:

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
