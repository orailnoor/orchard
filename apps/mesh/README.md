# Orchard Mesh

Run a single GGUF across your own devices. Any device can take either role on macOS, Windows, Android and iOS. The **Host** opens the model, distributes its layers, processes prompts and streams output. A **Worker** supplies CPU or GPU compute for the layers assigned to it. One host can choose up to eight workers. With zero workers, inference stays on the host.

## Use it

1. Open Orchard Mesh on each device. Arrange for them to reach one another over Wi-Fi, Ethernet or a USB link that exposes an IP interface. Keep the app in the foreground on phones and tablets.
2. On each helping device, select **Worker → Start worker**. Each start creates a fresh six-digit pairing number.
3. On the host, open **Devices**, select **Add device** and enter the number. Both devices need Orchard Mesh 0.1.1 or later and a local network that permits Bonjour discovery. Adding devices is optional when the model fits on the host.
4. On the host, open **Models**. Use **Open file** to open a GGUF you already have, or download a curated Qwen model and choose **Use model**. The library shows transfer progress, retains partial files for resume, and verifies SHA-256 before making a model available.
5. Open **Chat**, type a message and send it. The app assigns work automatically when it can estimate device memory.
6. Use the stop button to end an answer. When the worker returns to **Ready to connect**, you can stop it or use the same pairing again.

The app opens a local file, so allow time for the mobile file picker to make a cloud-backed file available. Model downloads start from the library when you tap Download. Active transfers need the app process to stay running. First-token time includes connection, model loading and prompt processing. Output is streamed and the decode rate excludes the wait for the first token.

## Host

**Devices** shows a map of the host and paired devices in the order each token passes through them, and whether each one is ready, on standby, paused, or helping. Expand a device to change its participation, check the connection, or remove it.

When a model is shared, the strip above the conversation shows which device holds each layer. You can open the other pages while an answer is being written, but settings that affect it stay locked until it finishes.

**Settings** holds the output and context sizes, **Raw prompt** for base models or unsupported chat templates, and **Automatic placement**. Turn that off to set each device's share yourself. Turn on **Technical details** there to see measured p95 latency, routes and run metrics, and to pick a route or add an IP address under **Devices**.

## Worker

A device is either a host or a worker at any moment. Starting the worker frees a loaded model first. The worker starts with the detected device name. Use **Edit device name** to save an alias for future pairings. The six-digit number appears while waiting for a host. With **Technical details** turned on, connected workers show the run phase, model, layer assignment, bytes received and current receive rate. **Connection details** shows the selected link and measured latency where available. Both devices need version 0.3.0 or later for the full session details.

The progress bar compares measured bytes received during loading with the assigned model weight size. A cached tensor can reduce the amount transferred. Local forwarding appears as **Forwarded link** because the loopback route can be backed by USB or another tunnel.

## Wi-Fi and cable

- **Direct network** links Android, Windows and Mac without a router. On one Android or Windows device choose **Create network**, then choose **Join network** on the others and enter the name and password shown. Add devices as usual. macOS can join but not create one, because it has no public Wi-Fi Direct API. iPhone and iPad join from Settings, then choose **Find joined network**. A joined device leaves its usual Wi-Fi, so download models first. On Windows workers, allow Orchard Mesh through Windows Firewall for private and public networks.
- **Wi-Fi** works over a shared reachable IPv4 LAN. Grant Local Network access if prompted on Apple platforms. A guest SSID with client isolation can block peer connections. [Apple Local Network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
- **Ethernet and USB** use the same TCP transport whenever the operating systems expose a reachable IPv4 route. Examples include Ethernet, USB Ethernet adapters and supported USB tethering. A charge-only connection provides no route. Apple supports iPhone USB Personal Hotspot on Mac and Windows. Android's USB tethering documentation excludes macOS. Orchard also documented a Mac-to-iPhone/iPad USB link with a reachable CoreDevice address. Use **Check connection** to confirm the route on your hardware. [Apple USB Personal Hotspot](https://support.apple.com/en-ca/111785) · [Android USB tethering](https://support.google.com/android/answer/9059108) · [Orchard's USB benchmark](https://github.com/orailnoor/orchard#benchmarks)
- To compare latency, turn on **Technical details** and keep the model, prompt, context, output limit and layer weights fixed. Select one route and run the prompt, then repeat on the other route. Compare p95 under **Devices** and tokens/s below the answer. Also run once with the workers disabled if the GGUF fits locally. The app measures small authenticated TCP round trips. Tensor transfers, device wake-up, and compute also affect inference.
- The linked demo uses WiCi One's Wi-Fi 7 radio and a dedicated GPU. WiCi's paper describes caching model weights, batching calls and replaying traces to reduce blocking round trips. Orchard Mesh uses llama.cpp's layer split and worker tensor cache, keeps the output tensors on the host, and measures the available IP routes. Your OS and router control the Wi-Fi band and channel. [NetworkChuck demo](https://www.youtube.com/watch?v=cFdoXn6yvE4) · [WiCi One specifications](https://wici.ai/wici-one) · [WiCi paper](https://arxiv.org/abs/2608.24204)

## Build from source

Use Flutter with Dart 3.12.2 or later, CMake 3.24 or later, and each platform's Flutter toolchain. Install Ninja for Apple and Android builds. Windows builds need Windows SDK 10.0.22000 or later. Swift Package Manager and Gradle fetch the app's platform dependencies. The CMake hook compiles the included llama.cpp source snapshot.

| Platform | Command | Default compute |
| --- | --- | --- |
| macOS 12+ | `flutter run -d macos` or `flutter build macos` | Metal when available, CPU fallback |
| Windows | `flutter run -d windows` or `flutter build windows` on Windows with Visual Studio C++ tools | CPU |
| Android | `flutter run` on an Android device or `flutter build apk --target-platform android-arm64` | CPU |
| iOS/iPadOS 16+ | `flutter run` on a signed device or `flutter build ios --no-codesign` for an unsigned build | Metal on supported devices, CPU in simulator |

For a physical iPhone or iPad, open `ios/Runner.xcworkspace` in Xcode and select your Apple development team in the Runner target’s Signing & Capabilities settings. Then run `flutter run -d <device-id>`.

```sh
flutter pub get
flutter analyze
flutter test
flutter test --dart-define=SMOKE_GGUF=/absolute/path/to/a/small.gguf
```

The last command exercises actual local and two-worker generation. A small dense model with several repeating layers works for this test. The smoke test runs the host and workers as isolates on the same machine over loopback. Use separate devices to verify radio, cabling, device memory limits or model throughput.

## Runtime scope

- This is a foreground app for your own devices. Workers listen on a dynamic TLS port. Bonjour discovers nearby workers. The six-digit number authenticates the first connection using SRP over TLS, and pairing attempts are rate limited. The host then pins the certificate and uses a separate random credential for subsequent connections. The native RPC sockets remain on loopback and require an internal credential. Keep worker codes private and pair with hosts you trust. The original llama.cpp RPC implementation assumes trusted compute peers. [llama.cpp RPC](https://github.com/ggml-org/llama.cpp/tree/master/tools/rpc)
- The host loads the model for each run. Workers can reuse cached large tensors. Automatic placement estimates per-layer tensor and F16 attention-cache sizes. Manual weights are available for older workers, model shards, and architectures without an estimate. The run uses a fixed set of devices. Change routes or devices between runs. An abrupt worker loss during native computation can terminate the host process in the pinned upstream RPC engine.
- The native runtime uses one pinned llama.cpp version across all targets. Pair with another Orchard Mesh build from this source. Network and model settings are in-memory for the current app session.
- Orchard's layer-splitting and network benchmarks and PrivateLM's Flutter cluster work informed the implementation. Orchard Mesh uses a new shared app and native bridge. [Orchard](https://github.com/orailnoor/orchard) · [PrivateLM](https://github.com/orailnoor/cross-platform-llm-client) · [Bundled source details](native/UPSTREAM.md)
