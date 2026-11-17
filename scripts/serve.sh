#!/usr/bin/env bash
# Runs the Mac master: llama-server with the Mac's Metal GPU plus any RPC
# workers, serving the OpenAI API on the LAN.
#   scripts/serve.sh MODEL.gguf [WORKER_HOST:PORT,...] [extra llama-server args]
# Example: scripts/serve.sh models/Qwen3-8B-Q4_K_M.gguf 192.168.1.42:50052 -ts 3,2
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODEL="$1"; shift
RPC=""
if [[ $# -gt 0 && "$1" != -* ]]; then RPC="$1"; shift; fi
# -lm none: no mmap. With mmap, an 8 GB Mac hit Metal out-of-memory on
# Qwen3-8B even with half the layers on a worker; without it the split runs.
ARGS=(-m "$MODEL" -ngl 999 -lm none -c 4096 --host 0.0.0.0 --port "${PORT:-8080}" --jinja -fa on)
[[ -n "$RPC" ]] && ARGS+=(--rpc "$RPC")
exec "$ROOT/build/macos/bin/llama-server" "${ARGS[@]}" "$@"
