#!/bin/bash
# Manage Inferrax serving local models:
#   qwen    -> Qwen3.5-9B-4bit               on 127.0.0.1:8082 (--cc 4, reserves 2 batch slots for Trout priority requests)
#   laguna  -> Laguna-XS-2.1-4bit            on 127.0.0.1:8083 (--cc 2, native Inferrax hybrid-attn + 256-expert MoE + DFlash draft)
#   glimmer -> Muse-Glimmer-1.5-30B-MLX-4bit on 127.0.0.1:8081 (+ DFlash2 draft; optional heavy coding/escalation)
# Usage: scripts/inferrax.sh [start|stop|status|logs] [qwen|laguna|glimmer|all]   (default: all = qwen + laguna)
# Note: 'glimmer' and 'laguna' each load ~17-18 GiB of weights; don't start glimmer alongside qwen+laguna.
set -euo pipefail

INFERRAX="${INFERRAX_BIN:-$HOME/.local/bin/inferrax}"
QWEN_MODEL="${QWEN_MODEL:-$HOME/.omlx/models/Qwen3.5-9B-4bit}"
GLIMMER_MODEL="${GLIMMER_MODEL:-$HOME/.omlx/models/Muse-Glimmer-1.5-30B-MLX-4bit}"
LAGUNA_MODEL="${LAGUNA_MODEL:-$HOME/.omlx/models/Laguna-XS-2.1-4bit}"
LAGUNA_DRAFT="${LAGUNA_DRAFT:-$HOME/.omlx/models/Laguna-XS-2.1-DFlash}"
GLIMMER_DRAFT="${GLIMMER_DRAFT:-$HOME/.omlx/models/Muse-Glimmer-1.5-30B-assistant-MLX-4bit}"
QWEN_PORT="${QWEN_PORT:-8082}"
GLIMMER_PORT="${GLIMMER_PORT:-8081}"
LAGUNA_PORT="${LAGUNA_PORT:-8083}"
# Qwen defaults to non-thinking: OpenCode fires background title/task requests
# without reasoning_effort, and thinking there burned 2k tokens + blocked the
# queue. Trout's conductor explicitly sends reasoning_effort=low and the
# X-Inferrax-Priority header (reserved batch slots).
QWEN_EFFORT="${QWEN_EFFORT:-off}"
# OpenCode doesn't send reasoning_effort: low keeps Glimmer coding steps short
# (medium generated 1200-1700 reasoning tokens per step). Trout's escalation
# stage explicitly requests reasoning_effort=medium.
GLIMMER_EFFORT="${GLIMMER_EFFORT:-low}"
# Laguna's chat template uses a boolean thinking switch (on for low/medium/high, off for off).
LAGUNA_EFFORT="${LAGUNA_EFFORT:-low}"
# Memory safety: Inferrax reserves a full max_model_len KV cache for every active
# request, so default concurrency 8 x 131k context can balloon to tens of GiB.
# Keep context at 32k and no SSD disk KV cache.
QWEN_MAX_MODEL_LEN="${QWEN_MAX_MODEL_LEN:-32k}"
GLIMMER_MAX_MODEL_LEN="${GLIMMER_MAX_MODEL_LEN:-32k}"
LAGUNA_MAX_MODEL_LEN="${LAGUNA_MAX_MODEL_LEN:-32k}"
# Qwen keeps 4 batch slots with normal clients serialized to 1 active request,
# reserving the remaining slots for priority requests from Trout (conductor +
# classifier), so the conductor is never queued behind OpenCode/Smelt.
# Laguna runs cc 2: decoders allocate KV lazily per admitted request, so idle
# slots cost nothing; two concurrent normal clients (e.g. interactive OpenCode +
# automated task) are allowed. Glimmer stays at 1 (large weights).
QWEN_CC="${QWEN_CC:-4}"
GLIMMER_CC="${GLIMMER_CC:-1}"
LAGUNA_CC="${LAGUNA_CC:-2}"
# Qwen: fp16 keeps the NAX flash-prefill fast path (INT8 uses the generic flash
# kernel and is ~3-5x slower on cold prompts; set QWEN_KV_CACHE=int8 if you
# prefer lower KV memory over prefill speed).
QWEN_KV_CACHE="${QWEN_KV_CACHE:-fp16}"
GLIMMER_KV_CACHE="${GLIMMER_KV_CACHE:-int8}"
LAGUNA_KV_CACHE="${LAGUNA_KV_CACHE:-fp16}"
# Two warm RAM prefix slots: one for the conductor's repeated system+tools
# prefix, one for general traffic.
QWEN_PREFIX_CACHE_ENTRIES="${QWEN_PREFIX_CACHE_ENTRIES:-2}"
GLIMMER_PREFIX_CACHE_ENTRIES="${GLIMMER_PREFIX_CACHE_ENTRIES:-0}"
# Laguna caches warm prompt prefixes in RAM (2 slots) so OpenCode tool loops reuse
# the shared system+tools history instead of re-prefilling ~28k tokens every turn.
# SSD state export is not implemented yet; disk cache stays off globally.
LAGUNA_PREFIX_CACHE_ENTRIES="${LAGUNA_PREFIX_CACHE_ENTRIES:-2}"
# Disk KV cache disabled by default: its snapshot exports/restores grew Qwen's
# Metal footprint from ~4.8 GiB to ~15 GiB and added several GiB of file cache.
# Override with INFERRAX_PREFIX_CACHE_DISK_SIZE=4g if you want SSD prefix reuse.
PREFIX_CACHE_DISK_SIZE="${INFERRAX_PREFIX_CACHE_DISK_SIZE:-0}"
DATA_DIR="${TROUT_DATA_DIR:-$HOME/.task-agent}"
mkdir -p "$DATA_DIR"

action="${1:-start}"
which="${2:-all}"

health() { curl -s -m 2 "http://127.0.0.1:$1/health" >/dev/null 2>&1; }
pidfile() { echo "$DATA_DIR/inferrax-$1.pid"; }
logfile() { echo "$DATA_DIR/inferrax-$1.log"; }

start_one() {
  local name="$1" port="$2" max_len="$3" cc="$4" prefix_entries="$5" kv_cache="$6" effort="$7"; shift 7
  local pf; pf="$(pidfile "$name")"; local lf; lf="$(logfile "$name")"
  if health "$port"; then echo "$name already healthy on http://127.0.0.1:$port/v1"; return 0; fi
  if [ ! -x "$INFERRAX" ]; then echo "inferrax binary not found at $INFERRAX"; return 1; fi
  python3 - "$lf" "$pf" "$INFERRAX" serve --port "$port" --plain --kv-cache "$kv_cache" --max-model-len "$max_len" --cc "$cc" --prefix-cache-entries "$prefix_entries" --prefix-cache-disk-size "$PREFIX_CACHE_DISK_SIZE" --effort "$effort" "$@" <<'PY'
import subprocess, sys
log_path, pid_path, *args = sys.argv[1:]
log = open(log_path, "w")
p = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
open(pid_path, "w").write(str(p.pid))
name = args[args.index("--model-name") + 1] if "--model-name" in args else "inferrax"
print("started %s (pid %d), logging to %s" % (name, p.pid, log_path))
PY
  for _ in $(seq 1 90); do
    if health "$port"; then echo "$name healthy on http://127.0.0.1:$port/v1"; return 0; fi
    sleep 1
  done
  echo "$name did not become healthy in 90s; see $lf"; return 1
}

stop_one() {
  local name="$1" port="$2" pf; pf="$(pidfile "$name")"
  if [ -f "$pf" ]; then
    local pid; pid="$(cat "$pf")"
    kill "$pid" 2>/dev/null || true
    rm -f "$pf"
    echo "stopped $name (pid $pid)"
  elif health "$port"; then
    echo "$name is running on $port but has no pid file at $pf"
  else
    echo "$name is not running"
  fi
}

status_one() {
  local name="$1" port="$2"
  if health "$port"; then
    curl -s -m 2 "http://127.0.0.1:$port/health" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("'$name':", d["model"], "| port '$port' | mem GiB:", round(d["memory"]["phys_footprint_bytes"]/1073741824,2), "| DFlash2:", d["speculative"]["enabled"], "| requests:", d["total_requests"], "| active:", d.get("active_requests"), "| cc:", d.get("concurrency"))'
  else
    echo "$name: not running on port $port"
  fi
}

do_qwen() {
  case "$action" in
    start)
      start_one qwen "$QWEN_PORT" "$QWEN_MAX_MODEL_LEN" "$QWEN_CC" "$QWEN_PREFIX_CACHE_ENTRIES" "$QWEN_KV_CACHE" "$QWEN_EFFORT" --model "$QWEN_MODEL" --model-name "Qwen3.5-9B-4bit"
      ;;
    stop) stop_one qwen "$QWEN_PORT" ;;
    status) status_one qwen "$QWEN_PORT" ;;
    logs) tail -n "${LOG_LINES:-40}" "$(logfile qwen)" ;;
  esac
}

do_laguna() {
  case "$action" in
    start)
      echo "note: laguna loads ~17.5 GiB of native Inferrax expert buffers (~19.5 GiB with DFlash draft)."
      local args=(--model "$LAGUNA_MODEL" --model-name "Laguna-XS-2.1-4bit")
      [ -d "$LAGUNA_DRAFT" ] && args+=(--draft "$LAGUNA_DRAFT")
      start_one laguna "$LAGUNA_PORT" "$LAGUNA_MAX_MODEL_LEN" "$LAGUNA_CC" "$LAGUNA_PREFIX_CACHE_ENTRIES" "$LAGUNA_KV_CACHE" "$LAGUNA_EFFORT" "${args[@]}"
      ;;
    stop) stop_one laguna "$LAGUNA_PORT" ;;
    status) status_one laguna "$LAGUNA_PORT" ;;
    logs) tail -n "${LOG_LINES:-40}" "$(logfile laguna)" ;;
  esac
}

do_glimmer() {
  case "$action" in
    start)
      echo "note: glimmer loads ~18 GiB of weights (~17-22 GiB RAM); stop it when done."
      local args=(--model "$GLIMMER_MODEL" --model-name "Muse-Glimmer-1.5-30B-MLX-4bit")
      [ -d "$GLIMMER_DRAFT" ] && args+=(--draft "$GLIMMER_DRAFT")
      start_one glimmer "$GLIMMER_PORT" "$GLIMMER_MAX_MODEL_LEN" "$GLIMMER_CC" "$GLIMMER_PREFIX_CACHE_ENTRIES" "$GLIMMER_KV_CACHE" "$GLIMMER_EFFORT" "${args[@]}"
      ;;
    stop) stop_one glimmer "$GLIMMER_PORT" ;;
    status) status_one glimmer "$GLIMMER_PORT" ;;
    logs) tail -n "${LOG_LINES:-40}" "$(logfile glimmer)" ;;
  esac
}

case "$action" in
  start|stop|status|logs) ;;
  *) echo "usage: $0 [start|stop|status|logs] [qwen|laguna|glimmer|all]  (default: all = qwen + laguna)"; exit 2 ;;
esac
case "$which" in
  qwen|conductor) do_qwen ;;
  laguna) do_laguna ;;
  glimmer) do_glimmer ;;
  all)
    if [ "$action" = "status" ]; then
      do_qwen || true; do_laguna || true; do_glimmer || true
    elif [ "$action" = "stop" ]; then
      do_glimmer; do_laguna; do_qwen
    else
      do_qwen; do_laguna
    fi
    ;;
  *) echo "unknown target $which"; exit 2 ;;
esac
