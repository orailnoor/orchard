import Foundation
import Network
#if os(macOS)
import FlutterMacOS
#else
import Flutter
#endif

// Shared by iOS and macOS. Network.framework can route Bonjour endpoints over
// Apple peer-to-peer Wi-Fi even when there is no IPv4 LAN. Loopback tunnels
// pass the existing encrypted Dart protocol through without terminating TLS.
final class DirectWifi {
  private static let type = "_orchard-p2p._tcp"
  private var worker: Tunnel?
  private var links = [String: Tunnel]()
  private var endpoints = [String: NWEndpoint]()
  private var browser: NWBrowser?
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "orchard_mesh/direct_wifi", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { return reply(FlutterMethodNotImplemented) }
      switch call.method {
      case "advertise":
        guard let args = call.arguments as? [String: Any],
              let id = args["id"] as? String, let name = args["name"] as? String,
              let number = args["port"] as? Int, let port = UInt16(exactly: number),
              port > 0, let target = NWEndpoint.Port(rawValue: port)
        else { return reply(failure("Invalid worker address.")) }
        // Keep the service instance below Bonjour's 63-byte label limit.
        var alias = String(name.prefix(48))
        while alias.utf8.count > 48 { alias.removeLast() }
        self.worker?.close()
        self.worker = Tunnel(service: id + "-" + alias,
                             destination: .hostPort(host: "127.0.0.1", port: target), reply: reply)
      case "discover":
        self.discover(reply)
      case "connect":
        guard let id = call.arguments as? String, let endpoint = self.endpoints[id]
        else { return reply(failure("Worker unavailable. Try pairing again.")) }
        self.links[id]?.close()
        self.links[id] = Tunnel(service: nil, destination: endpoint, reply: reply)
      case "close":
        if let id = call.arguments as? String { self.links.removeValue(forKey: id)?.close() }
        reply(nil)
      case "stopAdvertising":
        self.worker?.close()
        self.worker = nil
        reply(nil)
      case "dispose":
        self.shutdown()
        reply(nil)
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }

  private func discover(_ reply: @escaping FlutterResult) {
    guard browser == nil else { return reply(failure("Discovery already in progress.")) }
    endpoints.removeAll()
    let scan = NWBrowser(for: .bonjour(type: Self.type, domain: "local."), using: parameters(true))
    browser = scan
    scan.stateUpdateHandler = { [weak self, weak scan] state in
      if case .failed(let error) = state, let self = self, let scan = scan, self.browser === scan {
        self.browser = nil
        scan.cancel()
        reply(failure("Apple peer discovery failed. \(error.localizedDescription)"))
      }
    }
    scan.start(queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak scan] in
      guard let self = self, let scan = scan, self.browser === scan else { return }
      var rows = [[String: String]]()
      for result in scan.browseResults.prefix(32) {
        guard case .service(let name, _, _, _) = result.endpoint,
              name.count >= 13, name.dropFirst(12).first == "-" else { continue }
        let id = String(name.prefix(12))
        guard id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              self.endpoints[id] == nil else { continue }
        self.endpoints[id] = result.endpoint
        rows.append(["id": id, "name": String(name.dropFirst(13))])
      }
      self.browser = nil
      scan.cancel()
      reply(rows)
    }
  }

  private func shutdown() {
    browser?.cancel()
    browser = nil
    worker?.close()
    worker = nil
    links.values.forEach { $0.close() }
    links.removeAll()
    endpoints.removeAll()
  }

  deinit { shutdown() }
}

private func failure(_ message: String) -> FlutterError {
  FlutterError(code: "peer_wifi", message: message, details: nil)
}

private func parameters(_ peerToPeer: Bool) -> NWParameters {
  let tcp = NWProtocolTCP.Options()
  tcp.noDelay = true
  tcp.connectionTimeout = 8
  let params = NWParameters(tls: nil, tcp: tcp)
  params.includePeerToPeer = peerToPeer
  return params
}

private final class Tunnel {
  private var listener: NWListener?
  private var pipes = [UUID: StreamPair]()
  private var pending: FlutterResult?

  init(service: String?, destination: NWEndpoint, reply: @escaping FlutterResult) {
    pending = reply
    let params = parameters(service != nil)
    if service == nil {
      params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    }
    do {
      let server = try NWListener(using: params)
      listener = server
      if let name = service {
        server.service = .init(name: name, type: "_orchard-p2p._tcp")
      }
      server.newConnectionHandler = { [weak self] incoming in
        guard let self = self, self.listener != nil, self.pipes.count < 24
        else { return incoming.cancel() }
        let id = UUID()
        let target = NWConnection(to: destination, using: parameters(service == nil))
        self.pipes[id] = StreamPair(incoming, target) { [weak self] in
          self?.pipes.removeValue(forKey: id)
        }
      }
      server.stateUpdateHandler = { [weak self, weak server] state in
        guard let self = self, let server = server else { return }
        switch state {
        case .ready:
          if let port = server.port {
            self.pending?(["address": "127.0.0.1", "port": Int(port.rawValue)])
            self.pending = nil
          }
        case .failed(let error): self.close(error.localizedDescription)
        default: break
        }
      }
      server.start(queue: .main)
      DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
        if self?.pending != nil { self?.close("Check Wi-Fi and Local Network access.") }
      }
    } catch { close(error.localizedDescription) }
  }

  func close(_ message: String = "Direct Wi-Fi stopped.") {
    listener?.cancel()
    listener = nil
    let active = pipes.values
    pipes.removeAll()
    active.forEach { $0.close() }
    pending?(failure(message))
    pending = nil
  }
}

// One outstanding chunk per direction provides backpressure during GGUF loads.
// All connection I/O runs off the Flutter UI thread.
private final class StreamPair {
  private let queue = DispatchQueue(label: "orchard.direct-stream", qos: .userInitiated)
  private let left: NWConnection
  private let right: NWConnection
  private let onEnd: () -> Void
  private var closed = false

  init(_ left: NWConnection, _ right: NWConnection, onEnd: @escaping () -> Void) {
    self.left = left
    self.right = right
    self.onEnd = onEnd
    for connection in [left, right] {
      connection.stateUpdateHandler = { [weak self] state in
        if case .failed = state { self?.finish() }
      }
      connection.start(queue: queue)
    }
    queue.async { [weak self] in
      self?.pump(left, right)
      self?.pump(right, left)
    }
  }

  private func pump(_ source: NWConnection, _ target: NWConnection) {
    guard !closed else { return }
    source.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) {
      [weak self] data, _, complete, error in
      guard let self = self else { return }
      guard let data = data, !data.isEmpty, error == nil else { return self.finish() }
      target.send(content: data, completion: .contentProcessed { [weak self] sendError in
        if complete || sendError != nil { self?.finish() } else { self?.pump(source, target) }
      })
    }
  }

  private func finish() {
    guard !closed else { return }
    closed = true
    left.cancel()
    right.cancel()
    DispatchQueue.main.async(execute: onEnd)
  }

  func close() { queue.async { self.finish() } }
}
