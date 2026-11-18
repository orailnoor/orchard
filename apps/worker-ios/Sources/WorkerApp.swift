import Network
import SwiftUI
import UIKit

@main
struct WorkerApp: App {
    @StateObject private var worker = WorkerModel()
    @StateObject private var api = MacAPIFinder()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(worker)
                .environmentObject(api)
                .onAppear {
                    // The worker must stay in the foreground: iOS suspends
                    // background apps, which would stall every token.
                    UIApplication.shared.isIdleTimerDisabled = true
                    worker.start()
                    api.start(peer: { [weak worker] in worker?.peer })
                }
        }
    }
}

/// The RPC worker plus the small status endpoint the Mac polls.
@MainActor
final class WorkerModel: ObservableObject {
    @Published var running = false
    @Published var error: String?
    @Published var peer: String?
    @Published var gpu = ""
    @Published var bandwidthGBs: Double = 0
    @Published var availableMB = 0
    @Published var footprintMB = 0
    @Published var metalWorkingSetMB = 0
    @Published var wifiIP: String?
    @Published var usbIP: String?

    let id: String = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
    let name = UIDevice.current.name
    let kind = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    let hardware = NetworkInfo.machineModel()

    private var timer: Timer?
    private var statusServer: StatusServer?
    /// Footprint before any layers arrived: app, Metal kernels, buffers.
    private var baseFootprintMB = 0

    var code: WorkerCode {
        WorkerCode(id: id, name: name, kind: kind, wifiIP: wifiIP, usbIP: usbIP)
    }

    /// Memory now holding the Mac's layers (footprint above the idle app).
    var shareMB: Int { peer == nil ? 0 : max(0, footprintMB - baseFootprintMB) }

    var status: WorkerStatus {
        WorkerStatus(id: id, name: name, model: hardware, kind: kind, rpcPort: Orchard.rpcPort,
                     wifiIP: wifiIP, usbIP: usbIP, gpu: gpu, metalWorkingSetMB: metalWorkingSetMB,
                     availableMB: availableMB, footprintMB: footprintMB, bandwidthGBs: bandwidthGBs,
                     peer: peer, running: running, proto: "rpc7")
    }

    func start() {
        guard !running else { return }
        let threads = max(1, ProcessInfo.processInfo.activeProcessorCount - 2)
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("rpc-cache").path
        running = true
        refresh()
        statusServer = StatusServer(id: id, kind: kind, name: name) { [weak self] in
            await MainActor.run { self?.status }
        }
        statusServer?.start()
        // Metal setup can take a moment; keep it off the main thread so
        // iOS's launch watchdog doesn't kill the app.
        Task.detached(priority: .userInitiated) {
            let err = OrchardWorker.start(onPort: Int32(Orchard.rpcPort), threads: Int32(threads), cacheDir: cache)
            let gpu = OrchardWorker.deviceName()
            let ws = OrchardWorker.metalWorkingSetMb()
            await MainActor.run {
                self.error = err
                self.gpu = gpu
                self.metalWorkingSetMB = ws
                self.baseFootprintMB = OrchardWorker.footprintMb()
            }
            guard err == nil else { return }
            let gbs = OrchardWorker.memoryBandwidth(withThreads: Int32(threads))
            await MainActor.run { self.bandwidthGBs = gbs }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func refresh() {
        running = OrchardWorker.isRunning()
        if let err = OrchardWorker.lastError() { error = err }
        peer = OrchardWorker.connectedPeer()
        availableMB = OrchardWorker.availableMemoryMb()
        footprintMB = OrchardWorker.footprintMb()
        let addrs = NetworkInfo.addresses()
        wifiIP = addrs.wifi
        usbIP = addrs.usb
    }
}

/// GET /status → WorkerStatus JSON on port 50053, advertised over Bonjour as
/// _orchard._tcp so the Mac finds this device and its addresses.
final class StatusServer: @unchecked Sendable {
    private var listener: NWListener?
    private let provider: () async -> WorkerStatus?
    private let service: NWListener.Service
    private let queue = DispatchQueue(label: "orchard.status")

    init(id: String, kind: String, name: String, provider: @escaping () async -> WorkerStatus?) {
        self.provider = provider
        let txt = NWTXTRecord(["id": id, "kind": kind, "rpc": String(Orchard.rpcPort), "proto": "rpc7"])
        service = NWListener.Service(name: name, type: Orchard.workerService, domain: nil, txtRecord: txt)
    }

    func start() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: Orchard.statusPort)!) else { return }
        l.service = service
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                // e.g. the network changed under us: start over
                self?.listener?.cancel()
                self?.queue.asyncAfter(deadline: .now() + 1) { self?.start() }
            }
        }
        l.start(queue: queue)
        listener = l
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] _, _, _, _ in
            guard let self else { conn.cancel(); return }
            Task {
                let status = await self.provider()
                let body = (try? JSONEncoder().encode(status)) ?? Data("{}".utf8)
                var head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                var out = Data(head.utf8)
                out.append(body)
                conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }
}

/// Finds the Mac's API: the master connected to this worker, else any Mac
/// advertising _orchard-api._tcp on the network.
@MainActor
final class MacAPIFinder: ObservableObject {
    @Published var baseURL: URL?
    @Published var available = false
    @Published var macName: String?
    @Published var modelName: String?

    private var browser: NWBrowser?
    private var advertised: (url: URL, name: String, model: String?)?
    private var peer: @MainActor () -> String? = { nil }
    private var timer: Timer?

    func start(peer: @escaping @MainActor () -> String?) {
        self.peer = peer
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Orchard.apiService, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let r = results.first else { return }
            var model: String?
            var name: String?
            if case .service(let n, _, _, _) = r.endpoint { name = n }
            if case .bonjour(let txt) = r.metadata { model = txt["model"] }
            Task { [weak self] in
                guard let host = try? await Self.resolve(r.endpoint) else { return }
                await MainActor.run {
                    self?.advertised = (URL(string: "http://\(host):\(Orchard.apiPort)")!, name ?? "Mac", model)
                    self?.check()
                }
            }
        }
        b.start(queue: .main)
        browser = b
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        check()
    }

    private func check() {
        var url = advertised?.url
        if let p = peer() { url = URL(string: "http://\(p):\(Orchard.apiPort)") }
        guard let url else { available = false; return }
        macName = advertised?.name
        modelName = advertised?.model
        Task {
            var req = URLRequest(url: url.appendingPathComponent("health"))
            req.timeoutInterval = 2
            let ok = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode == 200
            await MainActor.run {
                self.baseURL = url
                self.available = ok
            }
        }
    }

    private static func resolve(_ endpoint: NWEndpoint) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let conn = NWConnection(to: endpoint, using: .tcp)
            var done = false
            conn.stateUpdateHandler = { state in
                guard !done else { return }
                switch state {
                case .ready:
                    done = true
                    if case .hostPort(let h, _) = conn.currentPath?.remoteEndpoint {
                        cont.resume(returning: TinyHTTP.hostString(h))
                    } else {
                        cont.resume(throwing: URLError(.cannotFindHost))
                    }
                    conn.cancel()
                case .failed(let e):
                    done = true
                    cont.resume(throwing: e)
                default: break
                }
            }
            conn.start(queue: .main)
        }
    }
}

enum NetworkInfo {
    /// Wi-Fi address (en0) and the USB-C link to a Mac (169.254.x.x).
    static func addresses() -> (wifi: String?, usb: String?) {
        var wifi: String?, usb: String?, other: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (nil, nil) }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            if name == "lo0" || name.hasPrefix("pdp_ip") || name.hasPrefix("utun") { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") {
                if name != "en0", usb == nil { usb = ip }
            } else if name == "en0" {
                wifi = ip
            } else if other == nil {
                other = ip  // e.g. bridge100 when this iPhone is the hotspot
            }
        }
        return (wifi ?? other, usb)
    }

    static func machineModel() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
}
