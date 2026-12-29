# Trout for macOS — native Swift port

A professional native AppKit port of the Trout Go TUI. It uses the same
`~/.task-agent` data directory (`tasks.json`, `config.json`, `skills/`,
`sandboxes/`, `oauth_token.json`), so it can be run alongside or in place of the
original binary.

## Design

- **Light, quiet palette** — warm white surfaces, soft grey rules, and a single
  blue-violet accent with restrained state colours (amber unread, green done,
  accent in-progress).
- **Plasma everywhere** — the three-layer noise-field waveform from
  `trout-voice` is used throughout:
  - **Bottom-of-screen plasma dock** — while dictating, transcribing, thinking
    on a voice turn, or while TTS is speaking, the footer is replaced by a
    full-width plasma ribbon that rises from the bottom edge of the window.
    Levels come from the sidecar (`rms`, `low`, `mid`, `high`), with a
    procedural fallback for older helpers.
  - **Radial plasma** — every running agent shows a circular plasma orb instead
    of a spinner: tiny in task rows, in the header running badge, and larger in
    the task detail banner. It uses the same three-band field sampled in polar
    coordinates.
  - The smooth horizontal gradient is now a **particulate colour field**:
    dense drifting stipple grains plus soft radial colour blooms inside each
    ribbon/ring (with a quieter base fill underneath), so the colour reads as
    granular and organic rather than a flat linear gradient. Particles rise
    with the wave crests, twinkle, and brighten/spread with the live audio
    bands.
  - A subtle idle orb introduces the Conductor welcome card.
- **Native chrome** — hidden titlebar with a draggable header, custom tab strip,
  keyboard hint footer, sheets, toasts, file viewer with coloured diffs.

## Features

- Task tabs (Email, Coding, Calendar, Other, Conductor) with per-tab counts and
  custom tabs with model overrides and tool restrictions.
- Task list with unread markers, status cycling, tags, live filter, search, and
  inline running activity.
- Task detail thread with markdown-ish rendering, code blocks, reply composer,
  file chips, sandbox change review (Approve / Reject with conflict checks),
  email draft preview / send, and a live radial activity banner.
- Native task agent runner: classification, lazy sandbox mirror, scoped tools
  (`read_file`, `write_file`, `run_command`, `list_files`, `create_directory`,
  `search_files`, `import_folder`, `web_search`, `fetch_page`, `list_skills`,
  `run_skill`), file diffs, and approval-gated apply. Supports Claude,
  Gemini, Groq, and local OpenAI-compatible servers.
- Conductor tab: voice + text conversation, local `trout-voice` sidecar over
  Unix socket (Parakeet Unified 0.6B streaming ASR / Kokoro or PocketTTS), live partial transcript,
  barge-in, and conductor tools (list/read/create tasks, set status, stop task,
  send prompt, tail output, approve/reject changes, web search, and
  `fetch_page` to crawl any URL the user gives).
  - `fetch_page` fetches a URL directly over HTTPS and extracts readable text
    (title, stripped scripts/styles, decoded entities, optional query
    filtering), so it works without Flounder and is not confused by another
    server occupying port 8000.
  - `web_search` uses Flounder on `localhost:8000` when it actually answers
    `/search/web` with 200, and otherwise falls back to DuckDuckGo Lite.
  - Configurable model chain (conductor → optional escalation tier → optional
    final fallback; legacy Glimmer default is retired) with the rigid
    `trout.stage.v1` / `trout.handoff.v1` schema enforced on every transition.
- Global hold-to-talk dictation hotkey owned by the app (Carbon
  `RegisterEventHotKey`; default F8, configurable in Settings). The sidecar is
  launched with `--hotkey off`, so its small floating pill is not shown in this
  port — the in-app bottom plasma dock is the dictation animation.
- Built-in background scheduler (`Agents auto-run` pill in the header) with the
  same nightly / responsive / instant modes. No separate `--daemon` process is
  required while the app is open.
- Settings, Tab Manager, Skills browser, Add Task, Tags, and File Viewer sheets.
- Optional Gmail send (reuses the existing OAuth token, refreshes as needed) and
  SMTP send via `/usr/bin/curl`.

## Build & run

Requires macOS 14+ and a Swift toolchain (Swift 6.2+ recommended; builds with
the Command Line Tools toolchain).

```bash
cd cmd/trout-swift
swift build
swift run Trout
# or build a portable app bundle:
./build-app.sh
open dist/Trout.app
```

`build-app.sh` bundles `Trout.app` with the app icon, `Info.plist`, and — when
built — the `trout-voice` helper and its resource bundle. The app also looks
for `trout-voice` at `TROUT_VOICE_BIN`, next to its executable, in
`voice/.build/release/` up the directory tree, or on `PATH`.

### Command-line flags

| Flag | Meaning |
|------|---------|
| `--voice`, `--conductor` | Open directly on the Conductor tab and connect voice |
| `--run-task <id>` | Run the native task agent for one task and exit |
| `--approve-task <id>` | Apply a task's pending sandbox changes and exit |
| `--reject-task <id>` | Reject pending sandbox changes and exit |
| `--ask <text>` | Run one conductor turn and print the reply + actions |
| `--voice-check` | Connect/launch the voice helper and print events until `ready` |
| `--apply-worktree <id>` | Commit the task's worktree branch and merge it into the base branch |
| `--discard-worktree <id>` | Remove the task's worktree and branch |
| `--snapshot <dir>` | Render every screen and sheet to PNGs (dev/QA helper) |

### Voice helper

The updated helper in `voice/` adds three small protocol extensions used by the
app:

- `dictate_start` / `dictate_end` commands (drive the sidecar's push-to-talk
  state machine without its own overlay),
- `low` / `mid` / `high` fields on `level` events for both microphone and TTS
  output,
- `caps: ["bands", "dictate"]` on `ready` events.

Rebuild it once:

```bash
cd voice
swift build -c release
```

If an older helper is already warm on the socket, restart it from the app
(`r` on the Conductor tab or Settings → Restart voice helper). The app still
falls back to the legacy `listen` command if `dictate_start` is unknown.

## Keyboard shortcuts

**Task list**

| Key | Action |
|-----|--------|
| `1`–`9` | Switch tab |
| `tab` / `shift+tab` | Next / previous tab |
| `j` / `k` or ↑ / ↓ | Move selection |
| `enter` | Open selected task (click twice or double-click also opens) |
| `n` | New task (also ⌘N) |
| `s` | Cycle status todo → in progress → done |
| `/` | Focus filter |
| `t` | Edit tags |
| `d` / delete | Delete task |
| `R` | Reload tasks |
| `T` | Manage tabs |
| `K` | Browse skills |
| `c` | Settings (also ⌘,) |
| `q` | Quit |

**Task detail:** `r` reply · `f` files · `a` approve changes · `x` reject
changes · `⌘↩` send reply · `esc` back.

**Conductor:** `i` focus text input · `v` toggle microphone · hold `F8`
(configurable) to dictate, release to send · `s` stop speaking · `r` restart
voice helper · `tab` next tab · `c` settings · `q` quit.

## Data compatibility

The app reads and writes the same JSON as the Go build:

- `~/.task-agent/tasks.json` (locked with `flock`, atomic writes)
- `~/.task-agent/config.json` (0600, same keys and tab normalisation)
- `~/.task-agent/oauth_token.json` (Gmail send / refresh)
- `~/.task-agent/skills/*.qmd`
- `~/.task-agent/sandboxes/<task-id>/<run-id>/` (lazy mirror + diffs)

Set `TROUT_DATA_DIR` to point at a different data directory (useful for tests
and snapshots).

## Model chain

The conductor is a configurable chain with a **rigid JSON contract between
every model**:

1. **Conductor (primary model)** — defaults to local Qwen 3.5 (`Qwen3.5-9B-4bit`)
   via Inferrax at `http://127.0.0.1:8082/v1` (`api_key: inferrax`; configured
   in Settings → Conductor / primary model). It has the Trout tools and handles
   normal requests. Served with `--effort off --kv-cache fp16 --max-model-len 32k --cc 4 --prefix-cache-entries 2`.
2. **Escalation tier (optional)** — when enabled in Settings → Model chain,
   triggered if the primary model errors, returns invalid schema (after one
   repair attempt), or explicitly returns `status: "escalate"` with a structured
   handoff. The legacy Glimmer 30B default (`http://127.0.0.1:8081/v1`) is
   retired and disabled automatically; its fields are kept for manual reuse.
3. **Final fallback** — defaults to DeepSeek (`deepseek-v4.1-flash`) via Ollama
   Cloud's OpenAI-compatible endpoint `https://ollama.com/v1`
   (`OLLAMA_API_KEY` / `DEEPSEEK_API_KEY`). Must answer (escalation not allowed
   at the final tier).

### Rigid schema (`trout.stage.v1` / `trout.handoff.v1`)

Every conductor stage uses JSON mode (`response_format: json_object`) and its
output is validated locally before use:

```json
{
  "schema": "trout.stage.v1",
  "stage": "qwen3.5 | glimmer | deepseek",
  "status": "answer | escalate",
  "answer": "string",
  "reason": "string",
  "handoff": null
}
```

When escalating, `handoff` must be an exact `trout.handoff.v1` object with
`from`, `to`, `problem`, `blocker`, `attempted[]`, `context`, `question`,
`constraints[]`, and `expected_format: "trout.stage.v1"`. Extra/missing keys,
wrong stage names, wrong target stage, or prose outside the JSON are rejected.
A single schema-repair call is attempted; if it still fails, the router
escalates automatically using a synthesized handoff that includes the failure,
prior tool actions, and context. The UI shows escalation notes (`Model chain:
…`) and labels each reply with `via qwen3.5`, `via glimmer 30B`, or
`via deepseek`.

Configure the chain in **Settings → Model chain** (config keys:
`escalation_enabled`, `escalation_model`, `escalation_url`,
`escalation_api_key`, `deepseek_enabled`, `deepseek_model`, `deepseek_url`,
`deepseek_api_key`). The home config has been populated with the working setup
above; `--ask` prints `[stage]` and `[chain]` lines for inspection.

### Muse Glimmer download

Downloaded with aria2c (see `scripts/download-muse-glimmer.py`) into
`~/.omlx/models/`:

- `Muse-Glimmer-1.5-30B-MLX-4bit` — `mlx-community/Muse-Glimmer-1.5-30B-MLX-4bit`
  (~19.5 GB, 4-bit MLX SafeTensors)
- `Muse-Glimmer-1.5-30B-assistant-MLX-4bit` —
  `exa-quants/Muse-Glimmer-1.5-30B-assistant-MLX-4bit` (~1.7 GB DFlash2 draft)

The original `meta-models/Muse-Glimmer-1.5-30B` BF16 repo is ~60 GB and is not
practical on a 48 GB Mac; the 4-bit MLX checkpoint is the right fit.

### Laguna XS 2.1 download (native Inferrax)

Downloaded with the generic `scripts/download-hf-mlx.py` helper into
`~/.omlx/models/`:

- `Laguna-XS-2.1-4bit` — `mlx-community/Laguna-XS-2.1-4bit`
  (~17.5 GiB on disk, 40 layers, hidden 2048, 10 full + 30 sliding-window
  attention layers, 256 routed experts top-8 + shared expert, vocab 100352,
  4-bit affine g64 weights with 8-bit g64 router gates).
- `Laguna-XS-2.1-DFlash` — `poolside/Laguna-XS-2.1-DFlash`
  (~0.9 GiB BF16; official 5-layer DFlash draft with fused QKV, per-head
  softplus attention gating, per-tap aux hidden norms, and causal block-16
  drafting over target taps `[1, 13, 25, 33, 39]`).

It runs **natively in Inferrax** (no MLX/oMLX at inference time): the local
patch adds `src/laguna.rs`, Laguna Metal ops, FP16 KV caches, and a native
`laguna` chat template / poolside_v1 tool+reasoning parser for OpenAI and
Anthropic endpoints. Thinking follows the template's boolean switch:
non-`off` effort levels emit ` thinking`, `off` jumps straight to the answer.
RAM prompt-prefix snapshots/cloning are enabled (`--prefix-cache-entries 2`) so
OpenCode tool loops reuse the shared system+tools prefix instead of re-prefilling
~28k tokens each turn. SSD state export is still disabled (`--prefix-cache-disk-size 0`).

### Inferrax viability

Assessed and tested on this machine (Apple M5 Pro, 16-core GPU, 48 GiB unified
memory, macOS 27.3.1, Metal 4/4.1, Rust 1.101):

- `cargo build --release --locked` succeeded from the repo in ~18 s; the
  resulting `inferrax 0.1.1` binary was installed at `~/.local/bin/inferrax`.
- It natively implements the architectures we need (`qwen3_5*`,
  `muse_glimmer*`, and now Laguna XS 2.1 via the local patch), OpenAI +
  Anthropic APIs, and DFlash2 speculative decoding.
- `inferrax serve` mounted `Muse-Glimmer-1.5-30B-MLX-4bit` + its DFlash2
  assistant with `--kv-cache int8 --max-model-len 131k` at ~15–17.5 GiB
  footprint (DFlash2 active), and answered strict-JSON chat completions
  successfully (~4 s at low reasoning effort, ~7 s at medium for a short math
  question). The banner reports `[METAL 4.1]`.
- Running it alongside oMLX (Qwen 3.5-9B ~5.6 GB) stays within ~23 GB of RAM,
  well inside this machine's 48 GB / ~37 GB GPU working-set budget.
- Caveats: Inferrax is young (v0.1.1, ~90 commits; benchmarks published on M5
  Max) and its HTTP server has no built-in auth — keep it bound to
  `127.0.0.1`. It is inference-only (no model training).

### Serving local models with Inferrax

Inferrax serves Qwen 3.5 (conductor, priority-reserved slots), Laguna XS 2.1
(default coding model on `:8083`), and optionally Glimmer 30B. The default
`start all` target launches **Qwen + Laguna** (~23 GiB total, fits this 48 GiB
Mac); Glimmer remains available separately for heavy escalation. Conductor
priority uses reserved batch slots on the single Qwen server rather than a
second model copy:

| Port | Model | Extra flags | Footprint |
| --- | --- | --- | --- |
| `127.0.0.1:8082` | `Qwen3.5-9B-4bit` (conductor + general) | `--effort off` `--cc 4` `--prefix-cache-entries 2` | ~4.3–7 GiB |
| `127.0.0.1:8083` | `Laguna-XS-2.1-4bit` (OpenCode/Smelt coding) | `--effort low` `--cc 2` `--kv-cache fp16` `--prefix-cache-entries 2` `--draft ~/.omlx/models/Laguna-XS-2.1-DFlash` | ~20–28 GiB |
| `127.0.0.1:8081` | `Muse-Glimmer-1.5-30B-MLX-4bit` (optional escalation) | `--kv-cache int8 --draft …assistant --effort low --cc 1` | ~17–22 GiB |

All use `--plain --max-model-len 32k --prefix-cache-disk-size 0` and expose
OpenAI (`/v1/chat/completions`) + Anthropic (`/v1/messages`) endpoints without
auth (any non-empty key, e.g. `inferrax`, is accepted by clients).

- **Reserved conductor slots (local Inferrax patch):** normal clients are
  serialized to a single active request (`acquire_normal_slot`), leaving 3 of
  Qwen's 4 batch slots available to requests carrying
  `X-Inferrax-Priority: high`. Trout's `LLMClient` sends that header for local
  provider requests (conductor + classifier), so the conductor is never queued
  behind OpenCode/interactive/Smelt traffic. Qwen also keeps 2 warm RAM prefix
  slots; the conductor's repeated ~2.4k system/tools prefix is reused
  (ttft ~0.2s on cache hit, ~2s cold under light load).
- Qwen defaults to **FP16 KV** so the NAX flash-prefill fast path is active
  (15k-token prefill ~16s vs ~61s with INT8). Set `QWEN_KV_CACHE=int8` to opt
  into quantized KV when memory matters more than cold-prefill speed.
- Qwen defaults to `--effort off` (non-thinking): OpenCode fires background
  title/task requests without `reasoning_effort`, and thinking there burned
  2048 tokens (~45s) and blocked queues. Trout's conductor explicitly sends
  `reasoning_effort=low` so its strict JSON/tool schema still works.
- Laguna defaults to `--effort low` (thinking enabled via its chat template);
  OpenCode/Smelt can pass `reasoning_effort=off` for direct answers. Its
  experts are uploaded once into shared GPU buffers per checkpoint and reused
  by every request decoder.
- Laguna serves with the official `poolside/Laguna-XS-2.1-DFlash` draft via
  Inferrax's DFlash2 engine (MxFp4 draft quantization by default, adaptive
  depth up to 15 drafts). Drafts are non-authoritative: every proposal is
  verified by the target model. Without a draft directory attached, Laguna
  falls back to Inferrax prompt/suffix-lookup speculation (`lookahead=8`).
- Laguna keeps two warm RAM prompt-prefix entries. Repeated agent turns hit
  the cached prefix (e.g. a 3.2k-token prompt dropped from 4.9 s to 0.23 s TTFT,
  5.3 s to 0.54 s total for 48 output tokens), which removes the ~10–50 s
  re-prefill tax on OpenCode tool loops.
- SSD disk KV cache is disabled by default: its snapshot exports/restores
  grew Qwen's footprint to ~15 GiB and added several GiB to Cached Files.
  Override with `INFERRAX_PREFIX_CACHE_DISK_SIZE=4g` to enable it.

**Laguna speed (measured on this M5 Pro 16-core GPU, greedy decode):**

- ~106 tok/s short-context decode, ~84 tok/s at ~1.2k context (no draft).
- With Laguna DFlash draft (adaptive depth, MxFp4): ~120–126 tok/s on
  162–200-token coding replies (vs ~93–95 without; ~70% draft token
  acceptance, ~69.7% across a 5-prompt chat batch), `ttft` ~0.10–0.12 s warm.
- ~990 tok/s prefill (1,201-token prompt), ~15 s server mount (+~1 s for the
  draft).
- ~17.5 GiB Metal footprint without draft (~19.7 GiB with draft, ~17.9 GiB
  Metal); stable across repeated requests.

The local Laguna path uses fused Q/K RMSNorm+RoPE+FP16 KV writes, fused
softplus head gate + FP16/x_sum prep, fused SwiGLU→x_h/x_sum, fused
post-attention/MLP residual+RMSNorm boundaries, vectorized affine4 MoE
encode/decode kernels, float32 MoE slot accumulation with scaled FP16 mid
buffers (for >6e5 outlier activations), and fused greedy lm_head argmax.

**Memory safety.** Qwen's attention state reserves its context per active
request; the old default of `--cc 8` with `131k` context multiplied into ~59 GiB
peak (OOM) when OpenCode sent concurrent/long prompts. The script therefore
pins `32k` context and one Qwen server at `--cc 4` where normal clients are
serialized to 1 active request (3 batch slots reserved for priority requests).
Laguna decoder/KV state is allocated lazily per admitted request (sliding-window
KV is fixed ~120 MB/decoder, global KV grows from 256 to the request's actual
context), so `--cc 2` does not reserve 2×32k KV up front; memory rises only for
requests actually in flight. Glimmer stays at `--cc 1`. In
addition a local patch to the Inferrax source (saved at `scripts/patches/inferrax-local.patch`,
applied to `~/.local/bin/inferrax`; original binary kept as
`inferrax.orig-0.1.1`) does these things:

- Makes Qwen3.5 actually store KV in packed **INT8** when `--kv-cache int8` is
  requested (0.1.1 mapped it to FP16 for Qwen3.5). Caveat: INT8 disables the
  NAX FP16 flash-prefill path, so cold prefill is ~3–5x slower; the script
  therefore defaults Qwen to FP16 and keeps INT8 as an opt-in.
- Adds native **Laguna XS 2.1** support (model forward, MoE/hybrid-attention
  Metal ops, chat template, poolside_v1 tool/reasoning parsing) with the
  performance fusions listed above, plus native DFlash draft support
  (`DFlashLagunaForCausalLM`: fused QKV, per-head softplus gate, aux hidden
  norms, causal block attention, target hidden taps) and linear verification
  for prompt-lookup speculation.
- Caps Inferrax's private Metal buffer pool at 2 GiB / 32 buffers instead of
  160 exact-size buffers, preventing multi-request memory accumulation.
- Maps model shards shared/read-only and calls `msync(MS_INVALIDATE)` when the
  engine goes idle, dropping clean mmap pages from macOS's "Cached Files".
  Weights already packed into Metal shared buffers stay resident, so this does
  not slow inference or reduce model availability; mmap-backed tensors fault
  back from disk on demand. Cached Files drops from ~16–17 GiB (all model
  shards) to ~1.5 GiB while Qwen/Laguna remain loaded.

Verified: with disk KV cache off, a 15k-token FP16-KV prompt peaks at ~7 GiB
and Qwen settles back to ~4.8–5 GiB after requests (vs 20+ GiB before). With
Qwen + Laguna loaded and idle, Cached Files settles around ~1.5–2 GiB and the
machine keeps ~15+ GiB unused RAM.

Manage them with:

```bash
cd cmd/trout-swift
./scripts/inferrax.sh start            # default target all: qwen (:8082) + laguna (:8083)
./scripts/inferrax.sh start qwen       # :8082 Qwen3.5 (conductor + general)
./scripts/inferrax.sh start laguna     # :8083 ~17.5 GiB; OpenCode/Smelt coding
./scripts/inferrax.sh start glimmer    # :8081 ~17-22 GiB; optional escalation (don't combine with qwen+laguna)
./scripts/inferrax.sh status all       # model, port, memory, requests, cc
./scripts/inferrax.sh logs laguna      # logs in ~/.task-agent/inferrax-<name>.log
./scripts/inferrax.sh stop laguna      # frees ~17.5 GiB
./scripts/inferrax.sh stop all
```

PID files live at `~/.task-agent/inferrax-{qwen,laguna,glimmer}.pid`;
`scripts/serve-glimmer.sh` is a backwards-compatible wrapper for the glimmer
target; `start conductor`/`stop conductor` are aliases for `qwen`.
`scripts/inferrax-env.sh` points generic OpenAI/Anthropic clients at Qwen
`:8082` (`OPENAI_BASE_URL`, `ANTHROPIC_BASE_URL`, …) and exports
`INFERRAX_LAGUNA_BASE_URL=http://127.0.0.1:8083/v1`. Note: Activity Monitor's
large "Cached Files" number is mostly the memory-mapped model safetensors; it
is reclaimable file cache, not an app leak.

Laguna runs `--cc 2`; decoder/KV buffers are allocated lazily per admitted
request (sliding-window KV is fixed ~120 MB/decoder, global KV grows only to
the request's actual context), so idle slots have no KV preallocation cost.
Interactive OpenCode and an automated Trout task can run concurrently; memory
rises only with the requests actually in flight.

To rebuild the patched binary from upstream:

```bash
git clone https://github.com/erfanzar/inferrax /tmp/inferrax-check
cd /tmp/inferrax-check
git apply /path/to/cmd/trout-swift/scripts/patches/inferrax-local.patch
cargo build --release --locked
install target/release/inferrax ~/.local/bin/inferrax
```

Other local servers (left running if present): oMLX at `127.0.0.1:8000`
(legacy fallback, also used by Flounder web search), devstral at `:8080`,
Ollama at `:11434`.

### Harness wiring

All installed harnesses are configured to recognize and use Inferrax:

- **Trout** (Swift app + Go TUI share `~/.task-agent/config.json`):
  `provider: local`, `model: Qwen3.5-9B-4bit` (conductor / voice replies),
  `local_url: http://127.0.0.1:8082/v1` (priority-reserved conductor), `api_key: inferrax`;
  escalation → Glimmer `http://127.0.0.1:8081/v1` → DeepSeek;
  `opencode_model: inferrax-laguna/Laguna-XS-2.1-4bit` for coding tasks
  (Qwen remains the priority conductor; Glimmer available via
  `inferrax-glimmer/Muse-Glimmer-1.5-30B-MLX-4bit` when running).
  `Trout --ask "…"` prints `[stage] qwen3.5` when routing through Inferrax.
- **Smelt** (`~/.config/smelt/init.lua`): providers `inferrax`
  (`http://127.0.0.1:8082/v1` Qwen, `Qwen3.5-9B-4bit`),
  `inferrax-laguna` (`http://127.0.0.1:8083/v1`, `Laguna-XS-2.1-4bit`), and
  `inferrax-glimmer` (`http://127.0.0.1:8081/v1`,
  `Muse-Glimmer-1.5-30B-MLX-4bit`); defaults to
  `inferrax-laguna/Laguna-XS-2.1-4bit`.
- **OpenCode** (`~/.config/opencode/opencode.json`, 0600): default coding model
  `inferrax-laguna/Laguna-XS-2.1-4bit` (Glimmer available via `--model
  inferrax-glimmer/Muse-Glimmer-1.5-30B-MLX-4bit` when running); `small_model`
  is `inferrax/Qwen3.5-9B-4bit`; providers `inferrax` (Qwen `:8082`),
  `inferrax-laguna` (Laguna `:8083`), and `inferrax-glimmer` (Glimmer `:8081`)
  using `@ai-sdk/openai-compatible` with context 32768 / output 4096
  (matching the capped server). Verify with `opencode models | grep inferrax`.
- Not installed on this machine: claude, codex, hermes, xerxes.

## Integrations

### Native coding agent (OpenCode optional fallback)

Coding tasks now run through Trout's **native Swift coding backend** by default.
It is a single in-process agent with no Node runtime, no background daemon, and
no subagents. It talks to the local coding model directly through the OpenAI
compatible API (`coding_model` defaults to `Laguna-XS-2.1-4bit` on
`http://127.0.0.1:8083/v1`; configure `coding_backend`, `coding_model`,
`coding_url`, `coding_api_key` in `config.json` or
**Settings → Coding agent**).

Built-in tools:

- `glob` — recursive glob search (`**`, `*`, `?`, `[..]`, `{a,b}`), newest first
- `grep` — regex content search using native `/opt/homebrew/bin/rg` when present
  with a pure Swift fallback
- `read_file` — numbered line ranges with output caps
- `edit_file` — exact string replacement with ambiguity protection
- `write_file` — atomic whole-file writes
- `list_files` — bounded directory listing
- `run_command` — bounded shell execution (default 120 s, max 300 s, output caps)

Tool execution is confined to the task's project/worktree root; symlinks and
sensitive paths (`.ssh`, `.aws`, `.env`, secrets, task-agent data) are blocked.
Generated cache artifacts (`__pycache__`, `.pyc`, `.pytest_cache`, etc.) are
excluded from worktree review. Stop (task header or conductor) cancels the
active command/agent loop and leaves the task in `todo`.

Native tool calls and assistant commentary are written to the task's coding
timeline as they happen (reusing the expandable tool-card UI), while streamed
SSE tokens/reasoning appear in a live output card; once a tool call is parsed,
the live row settles into a running tool card with output/status and the next
stream begins. Generated artifacts are filtered from the worktree review, and
Apply/Discard show confirmation dialogs with change counts. Coding task detail
has a compact top-right **Changes / Conversation** toggle: the Changes view lists
live file diffs from the task worktree, sandbox change set, direct git working
tree, or (for non-git workspaces) agent-written files reconstructed from
timeline write/edit tool records and comment file lists, with colored additions,
deletions, and refresh/apply/discard controls. The header health
pill shows Qwen/Laguna reachability and active/cc slots, with a popover for
model, memory, DFlash acceptance, and prefix-cache telemetry. **Settings →
General → Appearance** offers System / Light / Dark; the palette, ambient
aurora, plasma discs, cards, and sheets switch live after saving.

The native agent **auto-compacts** its conversation before each model call:
when the estimated history exceeds 75% of `coding_context_tokens` (default
26,000; old 18k/22k defaults migrate automatically; configurable under
**Settings → Coding agent → Context budget**), older exchanges are summarized
into a compact context note while recent tool results are kept (and oversized
recent tool outputs are trimmed to fit). Compaction targets ~half the trigger
with a smaller tail budget so it doesn't immediately re-trigger on the next
file read; `read_file` caps output at 12k chars per call (use `start_line` for
more) to avoid a single read consuming most of the window.

Pi CLI and OpenCode CLI support are available as fallbacks under
**Settings → Coding agent**:

- **Pi** (`coding_backend: "pi"`): install with
  `npm install -g @earendil-works/pi-coding-agent`; auto-detects `pi` (or set `pi_binary`),
  optional `pi_model` (passed as `--model`) and `pi_args` (extra flags). Runs
  `pi --mode json --approve --session-id trout-<task> -- <prompt>` in the task
  worktree, with global `~/.pi/agent` and project `.pi/` extensions, skills,
  prompt templates, and `AGENTS.md` left enabled. If the task prompt starts
  with `/`, it is passed through untouched so Pi custom extension commands,
  `/skill:name`, and prompt templates execute. Its JSONL events stream into the
  shared timeline (`~/.task-agent/opencode/<task>.json`) as tool cards and
  assistant text; compaction and extension errors are surfaced too.
- **OpenCode** (`coding_backend: "opencode"`): configure `opencode_binary` /
  `opencode_model`; the existing OpenCode JSON timeline and MXC worktree
  sandbox are used. The default native backend does not launch or require
  either CLI.

### Integrated terminal

- Click the terminal icon in the header (or **Terminal** in a coding task's
  detail header) to open the in-app terminal overlay in the current workspace
  or project directory.
- It is a real PTY (`/bin/zsh -f`, 256-colour + truecolor `xterm-256color`)
  rendered in a dark, rounded card with a subtle header, traffic-light dots,
  path/title bar, focus ring, block cursor, ANSI colour palette, alternate
  screen and common cursor/addressing sequences. Scrollback is preserved.
- Press Esc (or click Close / ⌘`) to leave the terminal overlay; Option-Esc sends a raw ESC byte to the PTY for editors/TUIs.
- Type normally; Enter/Backspace/Tab/arrows/Home/End/PageUp/PageDown,
  Ctrl-C/Ctrl-D/Ctrl-L/etc. and ⌘C / ⌘V / ⌘K work; the terminal resizes the PTY
  when the window changes. Close with the header button or ⌘`.

### Sandboxed git worktree + MXC

With **Settings → Coding agent → Worktree sandbox** enabled (the default), each
coding task gets an isolated git worktree:

- On first run, Trout creates a worktree under
  `~/.task-agent/worktrees/<task-id>` on branch `trout/<task-id>`, based on the
  repo's current `HEAD` / branch. Follow-up turns reuse the same worktree.
- When `mxc-exec-mac` is available (from `mxc_binary` in `config.json`,
  `TROUT_MXC_BIN`, `~/.local/bin`, `/opt/homebrew/bin`, or `PATH`), OpenCode is
  launched through MXC with a seatbelt profile that allows writes only to:
  - the task worktree,
  - the repo's `.git` directory (worktree metadata / git commands inside the
    worktree),
  - a per-task cache/tmp directory under `~/.task-agent/worktree-cache/`,
  - OpenCode's own state/config/cache directories.
  Sensitive paths (`~/.ssh`, `~/.aws`, keychains, etc.) are denied, and
  outbound network is allowed for model calls. `allowLocalNetwork` is enabled
  because `opencode --standalone` runs its private API on loopback inside the
  sandbox.
- If MXC is missing, OpenCode still runs inside the isolated worktree.
- The task detail header shows a **Sandboxed git worktree** bar with:
  - **Review** — opens the changed files and unified diffs in the file viewer,
  - **Apply** — stages and commits on the worktree branch, then merges into the
    original branch (requires the repo to be clean and on the base branch;
    conflicts abort safely and leave the worktree intact),
  - **Discard** — removes the worktree and branch.
- **Terminal** in the task header and OpenCode session card opens the shell in
  the worktree directory.
- Non-git projects, or tasks with worktrees disabled, fall back to running
  OpenCode directly in the project directory as before.
- CLI helpers: `--apply-worktree <task-id>` and `--discard-worktree <task-id>`.

### Voice sidecar note

Dictation uses Parakeet Unified 0.6B streaming ASR with configurable URL/domain
normalization; **Settings → Voice conductor → Dictation key** has a Record
button that captures any supported shortcut (`f8`, `ctrl+alt+space`,
`cmd+shift+d`, or `off`).

`trout-voice` is launched with `--hotkey off` and the app owns the global
hold-to-talk shortcut. A warm helper from an older build is automatically
restarted once (it now advertises `caps: ["bands", "dictate", "prewarm"]`) so
it stops drawing the floating pill and the bottom plasma dock is used
exclusively.

Two sync fixes:

- **No more 8–10 s sentence stalls.** The helper now initializes Kokoro with
  `prewarm: .all`, loading every decoder bucket and the flexible base Albert up
  front instead of lazily on the first longer sentence. First-launch warm-up
  takes longer once (the status line says “loading Kokoro TTS + warming voices
  (one-time)…”); after that, sentences play back-to-back with only natural
  pauses. The app also sends a whole reply as one utterance rather than
  splitting it into 24-word chunks.
- **The bottom plasma now matches the sound and your voice.** The bug was in
  the band renderer: on 60 fps ticks where no new ~20 Hz meter event had
  arrived, it fell back to a synthetic random speech envelope, and dropped real
  levels to zero between frames. The renderer now holds and smooths the latest
  real `rms/low/mid/high` frame from the microphone or TTS output meter only;
  silence decays to the gentle idle breath. No synthetic envelope is used.

## Differences from the Go TUI

- Coding tasks run through OpenCode (or the built-in Swift sandbox agent when
  OpenCode is unavailable) rather than being delegated to `smelt` inside
  `screen`; there is no terminal attach step.
- Calendar tools are listed for scope compatibility but return a clear
  "not available in this Swift build" error (Gmail/Calendar OAuth sign-in and
  polling are not re-implemented; the existing OAuth token file is reused for
  Gmail send).
- Email drafts can be reviewed, copied, sent (Gmail OAuth or SMTP), or edited
  in storage; inbound Gmail polling is not built into the Swift app.
- Conductor tool surface omits calendar/email-send tools; tasks, prompts,
  approvals, output tailing, and web search are available.
- Voice is controlled in-app: the sidecar overlay pill is disabled and the
  bottom plasma dock is used instead.
