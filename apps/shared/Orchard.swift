import Foundation
import Network

/// Constants and wire formats shared by the Mac app and the iOS worker.
enum Orchard {
    /// llama.cpp RPC server on each worker.
    static let rpcPort = 50052
    /// Small HTTP status endpoint on each worker (GET /status → WorkerStatus).
    static let statusPort: UInt16 = 50053
    /// The Mac's OpenAI-compatible API (llama-server).
    static let apiPort = 8080
    /// Workers advertise their status port under this Bonjour type.
    static let workerService = "_orchard._tcp"
    /// The Mac advertises its API under this type, so devices can chat.
    static let apiService = "_orchard-api._tcp"
    /// Worker QR codes: orchard://worker?id=…&name=…&wifi=…&usb=…
    static let qrScheme = "orchard"
}

/// What a worker reports about itself at GET /status.
struct WorkerStatus: Codable, Hashable {
    var id: String
    var name: String
    /// Hardware identifier, e.g. "iPad13,16".
    var model: String
    /// "iPhone" or "iPad".
    var kind: String
    var rpcPort: Int
    var wifiIP: String?
    /// The USB-C link (169.254.x.x) when the device is plugged into the Mac.
    var usbIP: String?
    var gpu: String
    /// Metal's recommendedMaxWorkingSetSize.
    var metalWorkingSetMB: Int
    /// os_proc_available_memory(): what the app may still allocate.
    var availableMB: Int
    /// The app's physical footprint ≈ the layers the Mac put here.
    var footprintMB: Int
    var bandwidthGBs: Double
    /// IP of the Mac currently running layers here, if any.
    var peer: String?
    var running: Bool
    var proto: String

    /// Memory the planner may fill with layers on this device.
    var budgetMB: Int {
        let usable = Double(min(metalWorkingSetMB, availableMB + footprintMB))
        return max(0, Int(usable * 0.85) - 250)
    }
}

/// The payload of a worker's QR code.
struct WorkerCode: Hashable {
    var id: String
    var name: String
    var kind: String
    var wifiIP: String?
    var usbIP: String?

    var url: URL {
        var c = URLComponents()
        c.scheme = Orchard.qrScheme
        c.host = "worker"
        c.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "kind", value: kind),
        ]
        if let wifiIP { c.queryItems?.append(URLQueryItem(name: "wifi", value: wifiIP)) }
        if let usbIP { c.queryItems?.append(URLQueryItem(name: "usb", value: usbIP)) }
        return c.url!
    }

    init(id: String, name: String, kind: String, wifiIP: String?, usbIP: String?) {
        self.id = id; self.name = name; self.kind = kind; self.wifiIP = wifiIP; self.usbIP = usbIP
    }

    init?(string: String) {
        guard let c = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme == Orchard.qrScheme, c.host == "worker" else { return nil }
        func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        guard let id = q("id") else { return nil }
        self.id = id
        name = q("name") ?? "Device"
        kind = q("kind") ?? "iPhone"
        wifiIP = q("wifi")
        usbIP = q("usb")
        guard wifiIP != nil || usbIP != nil else { return nil }
    }
}

/// Minimal HTTP GET over Network.framework, so the same code reaches a worker
/// by IP or by its Bonjour service endpoint (no host name needed).
enum TinyHTTP {
    struct Response {
        var body: Data
        var rttMs: Double
        /// The address the connection actually reached (resolves Bonjour).
        var remoteHost: String?
    }

    static func get(_ path: String, from endpoint: NWEndpoint, timeout: TimeInterval = 1.5) async throws -> Response {
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.connectionTimeout = Int(ceil(timeout))
        }
        let conn = NWConnection(to: endpoint, using: params)
        let start = Date()
        return try await withCheckedThrowingContinuation { cont in
            let box = Once(cont)
            let queue = DispatchQueue(label: "orchard.http")
            queue.asyncAfter(deadline: .now() + timeout) {
                box.fail(URLError(.timedOut)); conn.cancel()
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var remote: String?
                    if case .hostPort(let h, _) = conn.currentPath?.remoteEndpoint {
                        remote = Self.hostString(h)
                    }
                    let req = "GET \(path) HTTP/1.1\r\nHost: orchard\r\nConnection: close\r\n\r\n"
                    conn.send(content: req.data(using: .utf8), completion: .contentProcessed { _ in })
                    Self.readAll(conn, into: Data()) { data in
                        let rtt = Date().timeIntervalSince(start) * 1000
                        conn.cancel()
                        guard let data, let split = data.range(of: Data("\r\n\r\n".utf8)) else {
                            box.fail(URLError(.badServerResponse)); return
                        }
                        box.succeed(Response(body: data[split.upperBound...], rttMs: rtt, remoteHost: remote))
                    }
                case .failed(let e), .waiting(let e):
                    box.fail(e); conn.cancel()
                default: break
                }
            }
            conn.start(queue: queue)
        }
    }

    static func hostString(_ h: NWEndpoint.Host) -> String {
        switch h {
        case .ipv4(let a): return "\(a)".components(separatedBy: "%").first ?? "\(a)"
        case .ipv6(let a): return "\(a)"
        case .name(let n, _): return n
        @unknown default: return "\(h)"
        }
    }

    private static func readAll(_ conn: NWConnection, into acc: Data, done: @escaping (Data?) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var acc = acc
            if let data { acc.append(data) }
            if isComplete || error != nil { done(acc.isEmpty ? nil : acc); return }
            readAll(conn, into: acc, done: done)
        }
    }

    /// Resumes a continuation exactly once.
    private final class Once<T>: @unchecked Sendable {
        private var cont: CheckedContinuation<T, Error>?
        private let lock = NSLock()
        init(_ c: CheckedContinuation<T, Error>) { cont = c }
        func succeed(_ v: T) { take()?.resume(returning: v) }
        func fail(_ e: Error) { take()?.resume(throwing: e) }
        private func take() -> CheckedContinuation<T, Error>? {
            lock.lock(); defer { lock.unlock() }
            let c = cont; cont = nil; return c
        }
    }
}

extension WorkerStatus {
    static func fetch(from endpoint: NWEndpoint, timeout: TimeInterval = 1.5) async throws -> (WorkerStatus, TinyHTTP.Response) {
        let res = try await TinyHTTP.get("/status", from: endpoint, timeout: timeout)
        return (try JSONDecoder().decode(WorkerStatus.self, from: res.body), res)
    }

    static func fetch(host: String, timeout: TimeInterval = 1.5) async throws -> (WorkerStatus, TinyHTTP.Response) {
        try await fetch(from: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: Orchard.statusPort)!), timeout: timeout)
    }
}
