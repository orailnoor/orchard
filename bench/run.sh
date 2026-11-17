#!/usr/bin/env bash
# One benchmark run: start llama-server with the given workers, measure, stop.
#   bench/run.sh LABEL MODEL [RPC_LIST|-] [llama-server args...]
# Results append to bench/results/results.jsonl.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="$1"; MODEL="$2"; RPC="${3:--}"; shift 3 || shift $#
PORT="${PORT:-8090}"
LOG="$ROOT/bench/results/server-$(echo "$LABEL" | tr -c 'A-Za-z0-9.+-' '_').log"
if [[ "$RPC" == "-" ]]; then
  PORT=$PORT "$ROOT/scripts/serve.sh" "$MODEL" "$@" > "$LOG" 2>&1 &
else
  PORT=$PORT "$ROOT/scripts/serve.sh" "$MODEL" "$RPC" "$@" > "$LOG" 2>&1 &
fi
PID=$!
trap 'kill $PID 2>/dev/null; wait $PID 2>/dev/null || true' EXIT
for _ in $(seq 1 600); do
  curl -sf "localhost:$PORT/health" >/dev/null && break
  kill -0 $PID 2>/dev/null || { echo "server died:"; tail -20 "$LOG"; exit 1; }
  sleep 1
done
"$ROOT/bench/measure.py" --url "http://127.0.0.1:$PORT" --label "$LABEL" --runs "${RUNS:-3}" --tokens "${TOKENS:-256}" --prompt "${PROMPT_KIND:-explain}" \
  --json-out "$ROOT/bench/results/results.jsonl"
