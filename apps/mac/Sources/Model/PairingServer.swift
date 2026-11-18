import AppKit
import CoreImage.CIFilterBuiltins
import Network

/// Shows a QR code that iPhones and iPads scan to join, and listens for them
/// on port 50054 (POST /pair). The code carries this Mac's addresses and a
/// one-time token, so only a device that saw the screen can pair.
@MainActor
final class PairingServer: ObservableObject {
    @Published private(set) var code: PairCode?
    @Published private(set) var qrImage: NSImage?

    private weak var cluster: ClusterStore?
    private var listener: NWListener?
    private var token = PairingServer.newToken()
    private let queue = DispatchQueue(label: "orchard.pairing")

    func start(cluster: ClusterStore) {
        self.cluster = cluster
        listen()
        refreshCode()
    }

    /// New token (each time the Add Device sheet opens) and current addresses.
    func rotate() {
        token = Self.newToken()
        refreshCode()
    }

    /// Addresses change with the network (Wi-Fi ↔ hotspot, cable plugged in).
    func refreshCode() {
        let name = Host.current().localizedName ?? "Mac"
        let hosts = Self.ipv4Addresses()
        let c = PairCode(macName: name, hosts: hosts, port: Orchard.pairPort, token: token)
        guard c != code else { return }
        code = c
        qrImage = Self.qr(c.url.absoluteString)
    }

    private func listen() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: Orchard.pairPort)!) else { return }
        l.newConnectionHandler = { [weak self] conn in
            Task { @MainActor in self?.handle(conn) }
        }
        l.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor in
                    self?.listener?.cancel()
                    try? await Task.sleep(for: .seconds(1))
                    self?.listen()
                }
            }
        }
        l.start(queue: queue)
        listener = l
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        Self.readRequest(conn, Data()) { [weak self] body in
            Task { @MainActor in
                guard let self else { conn.cancel(); return }
                let reply = await self.pair(body)
                let json = (try? JSONEncoder().encode(reply)) ?? Data()
                var out = Data("HTTP/1.1 \(reply.ok ? "200 OK" : "403 Forbidden")\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n".utf8)
                out.append(json)
                conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    private func pair(_ body: Data?) async -> PairResponse {
        let name = Host.current().localizedName ?? "Mac"
        guard let body, let req = try? JSONDecoder().decode(PairRequest.self, from: body) else {
            return PairResponse(ok: false, macName: name, message: "Bad request")
        }
        guard req.token == token else {
            return PairResponse(ok: false, macName: name, message: "That code has expired. Scan the code on the Mac again.")
        }
        if let err = await cluster?.add(paired: req.status) {
            return PairResponse(ok: false, macName: name, message: err)
        }
        return PairResponse(ok: true, macName: name, message: nil)
    }

    /// Reads one HTTP request and hands back its body.
    private nonisolated static func readRequest(_ conn: NWConnection, _ acc: Data, done: @escaping (Data?) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var acc = acc
            if let data { acc.append(data) }
            if let split = acc.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: acc[..<split.lowerBound], as: UTF8.self).lowercased()
                let length = head.split(separator: "\r\n")
                    .first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = acc[split.upperBound...]
                if body.count >= length { done(Data(body.prefix(length))); return }
            }
            if isComplete || error != nil || acc.count > 1 << 20 { done(nil); return }
            readRequest(conn, acc, done: done)
        }
    }

    private static func newToken() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<10).map { _ in chars.randomElement()! })
    }

    /// This Mac's IPv4 addresses: Wi-Fi first, then USB-C links (169.254),
    /// then anything else (Ethernet, hotspot bridge).
    static func ipv4Addresses() -> [String] {
        var wifi: [String] = [], usb: [String] = [], other: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            if name == "lo0" || name.hasPrefix("utun") || name.hasPrefix("awdl") || name.hasPrefix("llw") { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") { usb.append(ip) } else if name == "en0" { wifi.append(ip) } else { other.append(ip) }
        }
        return wifi + other + usb
    }

    private static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: out.extent.width / 2, height: out.extent.height / 2))
    }
}
