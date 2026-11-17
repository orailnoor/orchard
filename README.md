# Orchard

Run one LLM across your Mac, iPad and iPhone as a single system, and use it
from any of them.

The Mac is the master. It holds most of the model and serves an
OpenAI-compatible API on your network. iPhones and iPads join as workers and
run some of the model's layers on their own GPUs (Metal). Under the hood it is
llama.cpp's RPC backend on every device. Orchard adds the native apps,
discovery, placement and the speed work around it.

> **Status: proof of concept.** The Mac runs `llama-server --rpc` against an
> iPad running llama.cpp's RPC server on Metal. Numbers are below. The
> menu-bar app, the planner and pairing are designed but not built yet.

## Proof-of-concept results

Hardware:
- **Master:** MacBook Air M2, 8 GB, about 5.3 GB usable by Metal.
- **Worker:** iPad Air 5 (M1, 8 GB). With the `increased-memory-limit`
  entitlement, the app may use about 7.9 GB, and Metal reports a 5.7 GB working
  set.

Test setup:
- llama.cpp b11157 (RPC protocol 7.0.0), Flash Attention on, 4096-token context.
- Greedy decoding, median of 2–3 runs, measured by llama-server's own
  `timings`.
- Two links to the iPad:
  - Wi-Fi: 34 ms average ping, with spikes up to 155 ms, measured idle.
  - USB-C: the iPad's built-in USB network interface (169.254.x.x). The ping
    is 1.1 ms, and no `iproxy` is needed.

### Qwen3-1.7B Q4_K_M (1.1 GB), free-text answer, 256 tokens

| Setup | Generation | ms/token |
|---|---:|---:|
| Mac only | **63.2 tok/s** | 15.8 |
| Mac + RPC server on the same Mac (loopback, no iPad) | 59.8 tok/s | 16.7 |
| Mac 75% + iPad 25%, USB-C | 32.7 tok/s | 30.6 |
| Mac 50% + iPad 50%, USB-C | 29.5 tok/s | 33.9 |
| Mac 25% + iPad 75%, USB-C | 30.4 tok/s | 32.9 |
| iPad 100% (output layer on the iPad too), USB-C | 22.9 tok/s | 43.6 |
| Mac 50% + iPad 50%, Wi-Fi | 19.9 tok/s | 50.4 |
| Mac 25% + iPad 75%, Wi-Fi | 20.1 tok/s | 49.8 |

### Speculative decoding (n-gram lookup), Mac 75% + iPad 25% over Wi-Fi

| Task | No speculation | `ngram-simple` | `ngram-mod` |
|---|---:|---:|---:|
| Code edit: rename a function, return the whole file (526 tokens) | 20.3 tok/s | **63.4 tok/s** (403/624 drafts accepted) | 64–104 tok/s |
| Free-text explanation (256 tokens) | 20.1 tok/s | 20.6 tok/s | – |

### Qwen3-8B Q4_K_M (5.0 GB): doesn't fit on the 8 GB Mac alone

Settings: 128 tokens of free text, median of 2 runs. Every row except the
first loads without mmap (`-lm none`, see below).

| Setup | Generation | vs best Mac-only |
|---|---:|---:|
| Mac only, all layers on the GPU (mmap on, the default) | fails (Metal out of memory) | – |
| Mac only, llama.cpp auto-fit | 1.5 tok/s | 0.2× |
| Mac only, 32/36 layers on the GPU, rest on CPU | 5.8 tok/s | 0.9× |
| Mac only, 28/36 layers on the GPU, rest on CPU | **6.4 tok/s** (best) | 1.0× |
| Mac 50% + iPad 50%, Wi-Fi | 9.4 tok/s | 1.5× |
| Mac 50% + iPad 50%, USB-C | **13.4 tok/s** | **2.1×** |
| Code-edit task, Mac 50% + iPad 50%, Wi-Fi, no speculation | 8.4 tok/s | – |
| Code-edit task, same split, Wi-Fi, `ngram-simple` | **31.6 tok/s** (428/576 drafts accepted) | – |

**mmap must be off on the master.** With mmap on (the default), the 8B model on the 8 GB Mac hit
`kIOGPUCommandBufferCallbackErrorOutOfMemory`, even with only half the layers
on the Mac, or 20/36 on the GPU in the Mac-only runs. With `-lm none`, the
same splits load and run. My guess, not yet verified, is that the Metal
buffers wrap the whole mapped file rather than only the Mac's layers.
`scripts/serve.sh` now passes `-lm none` by default.

### What the numbers say

- **A split costs a fixed amount per token, not per layer.** Over USB-C, moving
  the iPad's share from 25% to 75% of the model changes the time per token by
  only 2 ms. Simply having the iPad in the pipeline adds about 15 ms per token
  over USB-C, and about 34 ms over Wi-Fi.
- **The overhead isn't the RPC protocol.** Splitting against an RPC server on
  the Mac itself costs only about 1 ms per token. Per token, the Mac sends 5
  fire-and-forget `set_tensor` calls and a cached `graph_recompute`, then makes
  one blocking `get_tensor` call: a single round trip. A 1 ms link should
  therefore cost about 1 ms, so most of the 15 ms is spent on the iPad side:
  network stack, waking the GPU and submitting the command buffer. Raising the
  worker thread to `QOS_CLASS_USER_INTERACTIVE` didn't change it. **This is
  the first thing to profile next.**
- **The output layer must stay on the Mac.** The "iPad 100%" row is 10 ms
  slower than the 75% row because the logits come back over the link for
  every token: 151,936 × 4 bytes, about 600 KB per token.
- **USB-C beats Wi-Fi by 1.5× on every split we tried.** The iPad's CoreDevice
  USB interface is a normal IP link, so the worker needs no code changes and
  the Mac needs no `iproxy`.
- **Splitting doesn't make a model faster. It makes larger models fit.** A
  model that fits on the Mac runs fastest on the Mac alone. A model that
  doesn't fit is a different story: the 8B model ran 2.1× faster on Mac + iPad
  over USB-C than the Mac's best effort with layers spilling onto its CPU.
- **Speculation helps exactly where output repeats input.** For code edits,
  refactors and "return the whole file" tasks, n-gram lookup tripled the speed
  over Wi-Fi on the 1.7B model, and gave 3.7× on the 8B model: one round
  trip verifies up to 16 tokens. On free text it does
  nothing, and a small draft model on the Mac is the plan there.

## Design (agreed)

### Engine: llama.cpp RPC + Metal on every device

- **One engine everywhere.** macOS and iOS use the same GGUF files and
  k-quants, and the Mac's `llama-server` provides the OpenAI API, speculative
  decoding and multi-slot serving for free.
- **Workers run `ggml_backend_rpc_start_server` on their Metal GPU.**
- **MLX** is about 10–20% faster on a single Mac, and mlx-swift runs on iOS.
  But MLX's distributed backends (ring/JACCL) are Mac-only, so iOS workers
  would need a custom transport and scheduler. That's deferred until
  benchmarks show it's worth it.
- **llama.cpp is pinned to tag b11157** in `vendor/llama.cpp`. That tag speaks
  RPC protocol 7.0.0. PrivateLM's Android workers currently speak 4.0.0, so
  they can't join until PrivateLM updates its llama.cpp.

### How this differs from exo

[exo](https://github.com/exo-explore/exo) runs heterogeneous clusters mostly
of Macs, with MLX, and uses RDMA over Thunderbolt 5 for tensor parallelism. Its
iOS app was dropped. Orchard aims at the devices people already carry:

| | exo | Orchard |
|---|---|---|
| Devices | Macs (Linux too); no iOS | Mac master + iPhone/iPad workers |
| Engine | MLX (Python) | llama.cpp (C++), native Swift apps |
| Model format | MLX safetensors | GGUF (k-quants) |
| Fast link | Thunderbolt 5 RDMA, Mac to Mac | USB-C to iPhone/iPad (CoreDevice IP link) |
| Placement | memory-weighted ring | measured bandwidth + free memory; fastest devices first; output layer stays on the master |
| Per-token latency | tensor parallelism over RDMA | speculative decoding (n-gram, draft model) so each round trip yields several tokens |

### Topology

```
  iPhone (worker) ─┐                     ┌─ any device: chat UI / OpenAI clients
                   ├─ RPC (Wi-Fi/USB) ── Mac master: llama-server :8080
  iPad (worker)  ──┘                     └─ embeddings + output layer + most layers
```

- **The Mac is the master.** It holds the most layers plus `token_embd` and
  `output`, so the logits never cross the network. It serves
  `/v1/chat/completions` on the LAN.
- **Each worker app also has a chat tab** that talks to the Mac's API, so the
  cluster is usable from every device in it.

### Discovery and pairing

- **Workers advertise themselves over Bonjour** as `_orchard._tcp`, with this
  TXT record: `proto=rpc4 port=50052 bw=<GB/s> free_mb=<MB> model=<iPad13,16>`.
  This works already:
  `dns-sd -B _orchard._tcp` on the Mac lists the iPad.
- **The Mac will browse for workers with `NWBrowser`.** No QR codes are needed.
- **llama.cpp's RPC server has no authentication.** Anyone on the network can
  send it tensors and graphs. Planned fix:
  1. You confirm the pairing on the device.
  2. The worker then accepts connections only from the paired Mac's IP. This
     needs a small patch to the accept loop.
- Until that patch exists, **run workers only on networks you trust.**
- **Links:** Wi-Fi by default. USB-C is used automatically when the device is
  plugged in, because it shows up as a 169.254.x.x interface. Bonjour already
  advertises the worker on both.

### Speed

- **Placement planner:**
  - Each device's share of layers is proportional to its measured bandwidth,
    capped by its free memory, filling the fastest devices first.
  - The Mac keeps the output layer.
  - Prefer USB-C links over Wi-Fi.
  - Add a worker only when the model doesn't fit on the devices already in
    use. Each extra device adds a fixed cost per token.
- **Speculative decoding:**
  - n-gram lookup is on by default for edit and code workloads, using
    `ngram-mod` / `ngram-simple`.
  - Next: a small draft model on the Mac, using a model from the same family
    (for example Qwen3-0.6B for Qwen3-8B).
- **Keep the link hot:**
  - The worker sends the master a 1-byte VO-class UDP packet every 20 ms, so
    iOS keeps the Wi-Fi radio out of power save. This comes from PrivateLM.
  - The idle timer is off, so the screen stays on.
  - The RPC thread runs at user-interactive QoS.
- **Precompiled Metal kernels** (`default.metallib`) ship in the app bundle.
  Compiling them from source on the device took over 20 s, and iOS's launch
  watchdog killed the app.

### Apps

- **macOS menu-bar app (planned):**
  - SwiftUI `MenuBarExtra`.
  - Discovers workers and runs the planner.
  - Supervises a bundled `llama-server`.
  - Shows tok/s, the share on each device and the link type.
- **iOS/iPadOS worker app (`apps/worker-ios`, working):**
  - Runs the RPC server on Metal.
  - Advertises itself over Bonjour.
  - Shows the connected master, its IPs, its share in MB, free memory and
    memory bandwidth.
  - Keeps the screen awake.
  - The chat tab is planned.

### Roadmap

1. **Proof of concept** ✅: build scripts, iOS worker app, Bonjour advert,
   benchmarks.
2. **Find the per-token overhead on the iPad:**
   - Add timestamps to the worker for receive → graph done → send.
   - Check GPU clock ramp-up and command-buffer latency.
   - Compare with `llama-bench` running on the iPad itself.
3. **macOS menu-bar app** with `NWBrowser` discovery that supervises
   `llama-server`.
4. **Placement planner and speculative decoding:**
   - Planner driven by bandwidth and free memory.
   - n-gram lookup on by default.
   - Draft model on the Mac.
5. **Pairing and IP allowlist; several workers** (iPhone 17 Pro and
   iPhone 16 Pro); a chat tab in the worker app.

## Quickstart

Requirements: Xcode, CMake + Ninja (`brew install cmake ninja`), XcodeGen
(`brew install xcodegen`), and an Apple developer team for signing.

```bash
git clone --recurse-submodules https://github.com/orailnoor/orchard && cd orchard
scripts/build-macos.sh        # build/macos/bin/{llama-server,ggml-rpc-server,llama-bench,llama-cli}
scripts/build-ios.sh          # vendor/llama-ios/{lib,include,metal}
```

Worker app (iPhone/iPad):

```bash
cd apps/worker-ios
ORCHARD_TEAM=<your team id> xcodegen generate
open OrchardWorker.xcodeproj   # run on the device, then allow Local Network access
```

Find workers and serve:

```bash
dns-sd -B _orchard._tcp                         # list workers
dns-sd -G v4 iPad.local                         # their IPs (Wi-Fi and USB-C)
scripts/serve.sh models/model.gguf 192.168.1.42:50052 -ts 1,3   # -ts order: workers first, then the Mac
```

Benchmark:

```bash
bench/run.sh "label" models/model.gguf 169.254.x.x:50052 -ts 1,3
PROMPT_KIND=edit TOKENS=600 bench/run.sh "label" models/model.gguf <worker> -ts 1,3 --spec-type ngram-simple --spec-draft-n-max 16
```

Results are appended to `bench/results/results.jsonl`.

## Layout

```
apps/worker-ios/     SwiftUI worker app (XcodeGen project.yml)
scripts/             build-macos.sh, build-ios.sh, serve.sh
bench/               measure.py (OpenAI API timings), run.sh, results/
vendor/llama.cpp     llama.cpp at b11157 (git submodule)
```

## Credits

- Built on [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT).
- The worker code is adapted from the iOS cluster worker in PrivateLM, by the
  same author: Wi-Fi keep-awake, bandwidth probe and iOS build script.

MIT licensed.
