#!/usr/bin/env bash
# Builds llama.cpp (vendor/llama.cpp) for iOS devices (arm64) as one static
# library with CPU + Metal + RPC, for the worker app.
# Output: vendor/llama-ios/lib/libllama_ios.a, vendor/llama-ios/include/,
#         vendor/llama-ios/metal/*.metallib
# Adapted from PrivateLM's build_llama_ios.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/vendor/llama.cpp"
OUT="$ROOT/vendor/llama-ios"
BUILD="$ROOT/build/ios"

cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
  -DBUILD_SHARED_LIBS=OFF \
  -DGGML_NATIVE=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=OFF \
  -DGGML_RPC=ON -DGGML_BLAS=OFF -DGGML_OPENMP=OFF \
  -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_COMMON=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF

# The worker only needs ggml (the RPC server); llama itself isn't linked.
cmake --build "$BUILD" --target ggml ggml-base ggml-cpu ggml-metal ggml-rpc ggml-metal-lib -j "$(sysctl -n hw.ncpu)"

rm -rf "$OUT"
mkdir -p "$OUT/lib" "$OUT/include" "$OUT/metal"
libtool -static -o "$OUT/lib/libllama_ios.a" $(find "$BUILD" -name "libggml*.a")
cp "$SRC"/ggml/include/*.h "$OUT/include/"
# Precompiled Metal kernels, bundled as app resources. Compiling them from
# source on the device takes 20+ s and trips iOS's launch watchdog.
cp $(find "$BUILD" -name "*.metallib") "$OUT/metal/"
echo "Built $OUT/lib/libllama_ios.a ($(du -h "$OUT/lib/libllama_ios.a" | cut -f1))"
