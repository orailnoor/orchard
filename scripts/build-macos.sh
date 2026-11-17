#!/usr/bin/env bash
# Builds llama.cpp (vendor/llama.cpp) for this Mac with Metal + RPC.
# Output: build/macos/bin/{llama-server,ggml-rpc-server,llama-bench,llama-cli}
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/vendor/llama.cpp"
OUT="$ROOT/build/macos"
# vendor/llama.cpp is a shallow clone, so its build number reads as 1; pin the
# web UI bundle to the tag instead.
TAG="$(git -C "$SRC" describe --tags --exact-match 2>/dev/null || echo b11157)"
export HF_UI_VERSION="$TAG"

cmake -S "$SRC" -B "$OUT" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_RPC=ON \
  -DLLAMA_BUILD_NUMBER="${TAG#b}" \
  -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF

cmake --build "$OUT" --target llama-server ggml-rpc-server llama-bench llama-cli -j "$(sysctl -n hw.ncpu)"
echo "Built: $(ls "$OUT/bin")"
