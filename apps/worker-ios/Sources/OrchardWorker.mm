// Adapted from PrivateLM's LlamaClusterWorker.mm (same author).
#import "OrchardWorker.h"
#include <os/log.h>
#include "ggml-backend.h"
#include "ggml-rpc.h"
#include <os/proc.h>
#include <pthread/qos.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <mach/mach.h>
#include <atomic>
#include <chrono>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// %{public}s so the text shows in the device log (NSLog redacts %s).
#define LOGI(fmt, ...) os_log(OS_LOG_DEFAULT, "[Orchard] " fmt, ##__VA_ARGS__)

static std::atomic<bool> g_running{false};
static std::atomic<int> g_port{0};
static std::mutex g_error_mutex;
static std::string g_error;  // why the server stopped, if it did
static std::string g_device;
static std::atomic<long> g_metal_ws_mb{0};

static void workerLog(ggml_log_level level, const char *text, void *) {
    if (text && level >= GGML_LOG_LEVEL_INFO && level != GGML_LOG_LEVEL_CONT) {
        os_log(OS_LOG_DEFAULT, "[ggml] %{public}s", text);
    }
}

// Finds the master's IP without patching llama.cpp: scan this process's file
// descriptors for a TCP socket whose local port is the RPC port and that has a
// peer (the listening socket has none).
static std::string findPeer(int port) {
    for (int fd = 0; fd < 1024; fd++) {
        struct stat st;
        if (fstat(fd, &st) != 0 || !S_ISSOCK(st.st_mode)) continue;
        sockaddr_storage local = {}, peer = {};
        socklen_t llen = sizeof(local), plen = sizeof(peer);
        if (getsockname(fd, (sockaddr *)&local, &llen) != 0) continue;
        if (local.ss_family != AF_INET) continue;
        if (ntohs(((sockaddr_in *)&local)->sin_port) != port) continue;
        if (getpeername(fd, (sockaddr *)&peer, &plen) != 0) continue;
        char ip[INET_ADDRSTRLEN] = {};
        inet_ntop(AF_INET, &((sockaddr_in *)&peer)->sin_addr, ip, sizeof(ip));
        // TCP keepalive on the master's connection: if the Mac's server dies
        // without closing it (crash, sleep, cable pulled), the RPC server would
        // wait forever and refuse every new master. Probes after 5 s idle,
        // every 2 s, give up after 3 → the connection drops in ~11 s.
        // Normal idle gaps are fine: the Mac's TCP stack answers probes.
        int on = 1, idle = 5, intvl = 2, cnt = 3;
        setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, sizeof(on));
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, sizeof(idle));
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &intvl, sizeof(intvl));
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &cnt, sizeof(cnt));
        return ip;
    }
    return "";
}

static std::mutex g_peer_mutex;
static std::string g_peer;

static std::string currentPeer() {
    std::lock_guard<std::mutex> lock(g_peer_mutex);
    return g_peer;
}

// Keeps this device's Wi-Fi radio awake while a master is connected. Phones
// and iPads doze the radio between packets (tens to 200+ ms to wake), and
// every token makes a round trip to each worker. A device that is
// transmitting stays out of power save, so send the master one tiny UDP
// datagram (discard port 9) every 20 ms: ~50 bytes/s. Interactive-voice
// service class, which iOS's Wi-Fi driver keeps out of deep power save.
// Over USB (usbmux) the peer is 127.0.0.1-ish and this is harmless.
static void runRadioKeepAwake() {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return;
    int service = NET_SERVICE_TYPE_VO;
    setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &service, sizeof(service));
    const char byte = 0;
    int tick = 0;
    while (g_running) {
        if (tick++ % 25 == 0) {  // re-scan for the peer every 0.5 s
            std::string p = findPeer(g_port);
            std::lock_guard<std::mutex> lock(g_peer_mutex);
            g_peer = p;
        }
        const std::string ip = currentPeer();
        if (!ip.empty() && ip != "127.0.0.1") {
            sockaddr_in to = {};
            to.sin_family = AF_INET;
            to.sin_port = htons(9);
            if (inet_pton(AF_INET, ip.c_str(), &to.sin_addr) == 1) {
                sendto(fd, &byte, 1, 0, (const sockaddr *)&to, sizeof(to));
            }
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    close(fd);
}

@implementation OrchardWorker

+ (nullable NSString *)startOnPort:(int)port threads:(int)threads cacheDir:(NSString *)cacheDir {
    if (g_running) return nil;
    ggml_log_set(workerLog, nullptr);

    // The GPU (Metal) does the work: on Apple silicon it reads memory far
    // faster than the CPU cores do. CPU only if there's no Metal device.
    ggml_backend_dev_t dev = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU);
    if (!dev) dev = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_IGPU);
    if (!dev) dev = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU);
    if (!dev) return @"No compute device found";
    g_device = std::string(ggml_backend_dev_description(dev));
    size_t dev_free = 0, dev_total = 0;
    ggml_backend_dev_memory(dev, &dev_free, &dev_total);
    g_metal_ws_mb = (long)(dev_total / (1024 * 1024));

    [[NSFileManager defaultManager] createDirectoryAtPath:cacheDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    std::string endpoint = "0.0.0.0:" + std::to_string(port);
    std::string cache = cacheDir.UTF8String;
    const size_t n_threads = (size_t)std::max(1, threads);
    LOGI("Worker on %{public}s using %{public}s, cache %{public}s", endpoint.c_str(), g_device.c_str(), cache.c_str());

    g_port = port;
    g_running = true;
    std::thread(runRadioKeepAwake).detach();
    std::thread([endpoint, cache, n_threads, dev]() mutable {
        // Highest QoS: this thread receives each token's request and submits
        // the GPU work, so it must wake on a performance core immediately.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        ggml_backend_dev_t devices[] = {dev};
        ggml_backend_rpc_start_server(endpoint.c_str(), cache.c_str(), n_threads, 1, devices);
        // Only returns if the server couldn't start (e.g. port in use).
        LOGI("Worker server exited");
        {
            std::lock_guard<std::mutex> lock(g_error_mutex);
            g_error = "Worker stopped: couldn't listen on " + endpoint + " (port in use?)";
        }
        g_running = false;
    }).detach();
    return nil;
}

+ (BOOL)isRunning {
    return g_running;
}

+ (nullable NSString *)lastError {
    std::lock_guard<std::mutex> lock(g_error_mutex);
    return g_error.empty() ? nil : [NSString stringWithUTF8String:g_error.c_str()];
}

+ (nullable NSString *)connectedPeer {
    std::string p = currentPeer();
    return p.empty() ? nil : [NSString stringWithUTF8String:p.c_str()];
}

+ (NSString *)deviceName {
    return [NSString stringWithUTF8String:g_device.c_str()];
}

+ (long)metalWorkingSetMb {
    return g_metal_ws_mb;
}

+ (long)availableMemoryMb {
    return (long)(os_proc_available_memory() / (1024 * 1024));
}

+ (long)footprintMb {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) {
        return 0;
    }
    return (long)(info.phys_footprint / (1024 * 1024));
}

+ (double)memoryBandwidthWithThreads:(int)threads {
    const int n = std::max(1, threads);
    const size_t per_thread = (256u << 20) / sizeof(uint64_t) / n;  // 256 MB total, well past SLC
    std::vector<uint64_t> data(per_thread * n, 1);
    std::vector<uint64_t> sums(n, 0);
    const int passes = 4;
    auto run = [&](int t) {
        const uint64_t *p = data.data() + per_thread * t;
        uint64_t a = 0, b = 0, c = 0, d = 0;
        for (int pass = 0; pass < passes; pass++) {
            for (size_t i = 0; i + 4 <= per_thread; i += 4) {
                a += p[i]; b += p[i + 1]; c += p[i + 2]; d += p[i + 3];
            }
        }
        sums[t] = a + b + c + d;
    };
    run(0);  // warm up: page in the buffer
    const auto start = std::chrono::steady_clock::now();
    std::vector<std::thread> pool;
    for (int t = 0; t < n; t++) pool.emplace_back(run, t);
    for (auto &th : pool) th.join();
    const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    const double gbps = secs > 0 ? (double)data.size() * sizeof(uint64_t) * passes / secs / 1e9 : 0;
    LOGI("Memory bandwidth: %.1f GB/s (%d threads, check %llu)", gbps, n, (unsigned long long)sums[0]);
    return gbps;
}

@end
