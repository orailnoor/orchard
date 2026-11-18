#!/usr/bin/env bash
# Builds one self-contained llama-server (static ggml/llama, Metal kernels
# embedded) for the Orchard Mac app to bundle.
# Output: build/macos-static/bin/llama-server
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/vendor/llama.cpp"
OUT="$ROOT/build/macos-static"
TAG="$(git -C "$SRC" describe --tags --exact-match 2>/dev/null || echo b11157)"
export HF_UI_VERSION="$TAG"

cmake -S "$SRC" -B "$OUT" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DBUILD_SHARED_LIBS=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_RPC=ON \
  -DLLAMA_BUILD_NUMBER="${TAG#b}" \
  -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF

cmake --build "$OUT" --target llama-server -j "$(sysctl -n hw.ncpu)"
otool -L "$OUT/bin/llama-server" | grep -v /usr/lib | grep -v /System || true
echo "Built $OUT/bin/llama-server ($(du -h "$OUT/bin/llama-server" | cut -f1))"
