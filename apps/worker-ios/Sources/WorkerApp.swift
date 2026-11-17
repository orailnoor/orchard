import SwiftUI
import UIKit

@main
struct WorkerApp: App {
    @StateObject private var model = WorkerModel()

    var body: some Scene {
        WindowGroup {
            WorkerView()
                .environmentObject(model)
                .onAppear {
                    // The worker must stay in the foreground: iOS suspends
                    // background apps, which would stall every token.
                    UIApplication.shared.isIdleTimerDisabled = true
                    model.start()
                }
        }
    }
}

@MainActor
final class WorkerModel: ObservableObject {
    static let port: Int32 = 50052

    @Published var running = false
    @Published var error: String?
    @Published var peer: String?
    @Published var device = ""
    @Published var bandwidthGBs: Double = 0
    @Published var availableMb = 0
    @Published var footprintMb = 0
    @Published var addresses: [String] = []

    private var timer: Timer?
    private var advertiser: BonjourAdvertiser?

    func start() {
        guard !running else { return }
        let threads = max(1, ProcessInfo.processInfo.activeProcessorCount - 2)
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("rpc-cache").path
        running = true
        // Metal setup can take seconds; keep it off the main thread so iOS's
        // launch watchdog doesn't kill the app.
        Task.detached(priority: .userInitiated) {
            let err = OrchardWorker.start(onPort: Self.port, threads: Int32(threads), cacheDir: cache)
            let name = OrchardWorker.deviceName()
            await MainActor.run {
                self.error = err
                self.device = name
                self.advertise()
            }
            guard err == nil else { return }
            let gbs = OrchardWorker.memoryBandwidth(withThreads: Int32(threads))
            await MainActor.run {
                self.bandwidthGBs = gbs
                self.advertise()
            }
        }
        addresses = NetworkInfo.ipv4Addresses()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    private func advertise() {
        let txt: [String: String] = [
            "proto": "rpc4",
            "port": String(Self.port),
            "bw": String(format: "%.1f", bandwidthGBs),
            "free_mb": String(OrchardWorker.availableMemoryMb()),
            "model": NetworkInfo.machineModel(),
        ]
        if advertiser == nil { advertiser = BonjourAdvertiser(port: Self.port) }
        advertiser?.publish(txt: txt)
    }

    private func refresh() {
        running = OrchardWorker.isRunning()
        if let err = OrchardWorker.lastError() { error = err }
        peer = OrchardWorker.connectedPeer()
        availableMb = OrchardWorker.availableMemoryMb()
        footprintMb = OrchardWorker.footprintMb()
        addresses = NetworkInfo.ipv4Addresses()
    }
}

/// Advertises `_orchard._tcp` so the Mac finds this worker without typing IPs.
/// The RPC server owns the socket; this only announces it.
final class BonjourAdvertiser: NSObject, NetServiceDelegate {
    private let service: NetService

    init(port: Int32) {
        service = NetService(domain: "local.", type: "_orchard._tcp.", name: UIDevice.current.name, port: port)
        super.init()
        service.delegate = self
    }

    func publish(txt: [String: String]) {
        service.setTXTRecord(NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) }))
        service.publish()
    }
}

enum NetworkInfo {
    /// This device's IPv4 addresses per interface (en0 = Wi-Fi).
    static func ipv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name != "lo0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            result.append("\(name) \(String(cString: host))")
        }
        return result
    }

    static func machineModel() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
}
